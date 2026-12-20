#!/usr/bin/env python3
"""Inbound port traffic audit via conntrack → Prometheus textfile.

Streams conntrack NEW events (with periodic -L reconcile), keeps only inbound
flows to host-local IPs, drops docker-proxy hops, classifies src_zone, and
writes cumulative counters that survive container restarts via state.json.
"""

from __future__ import annotations

import ipaddress
import json
import os
import re
import signal
import subprocess
import sys
import threading
import time
from dataclasses import dataclass
from pathlib import Path

# --- defaults (overridable via env) -----------------------------------------

TEXTFILE_DIR = Path(os.environ.get("TEXTFILE_DIR", "/textfile"))
STATE_DIR = Path(os.environ.get("STATE_DIR", "/state"))
PROM_FILE = TEXTFILE_DIR / "port_audit.prom"
STATE_FILE = STATE_DIR / "state.json"

METRICS_INTERVAL_SEC = float(os.environ.get("METRICS_INTERVAL_SEC", "15"))
STATE_INTERVAL_SEC = float(os.environ.get("STATE_INTERVAL_SEC", "45"))
LOCAL_IP_REFRESH_SEC = float(os.environ.get("LOCAL_IP_REFRESH_SEC", "60"))
RECONCILE_INTERVAL_SEC = float(os.environ.get("RECONCILE_INTERVAL_SEC", "30"))
UDP_LISTEN_REFRESH_SEC = float(os.environ.get("UDP_LISTEN_REFRESH_SEC", "15"))

# Fallback Docker bridge ranges when interface discovery is empty / partial.
FALLBACK_DOCKER_NETS = (
    "172.16.0.0/12",
    "192.168.16.0/20",
    "192.168.48.0/20",
    "192.168.64.0/20",
    "192.168.80.0/20",
)

TAILSCALE_V4 = ipaddress.ip_network("100.64.0.0/10")
TAILSCALE_V6 = ipaddress.ip_network("fd7a:115c:a1e0::/48")
LOOPBACK_V4 = ipaddress.ip_network("127.0.0.0/8")
LINK_LOCAL_V6 = ipaddress.ip_network("fe80::/10")
DEFAULT_LAN_V4 = ipaddress.ip_network("192.168.1.0/24")

CONNTRACK_KV_RE = re.compile(
    r"(?:^|\s)(src|dst|sport|dport|packets|bytes)=(\S+)"
)
EVENT_LOST_RE = re.compile(
    r"(?:(\d+)\s+events?\s+(?:have\s+been\s+)?lost|lost\s+events?[^\d]*(\d+))",
    re.I,
)
PROTO_RE = re.compile(r"\b(tcp|udp|icmp|icmpv6)\b", re.I)


@dataclass(frozen=True)
class Flow:
    proto: str
    src: str
    dst: str
    sport: int
    dport: int


@dataclass
class LocalNetInfo:
    local_ips: set[ipaddress._BaseAddress]
    lan_v4: ipaddress.IPv4Network
    lan_v6: ipaddress.IPv6Network | None
    docker_nets: list[ipaddress._BaseNetwork]
    docker_gateways: set[ipaddress._BaseAddress]


# --- parsing / classification (unit-tested) ---------------------------------


def parse_conntrack_line(line: str) -> Flow | None:
    """Parse a conntrack -E / -L line into the original-direction 5-tuple."""
    text = line.strip()
    if not text or text.startswith("#"):
        return None

    proto_m = PROTO_RE.search(text)
    if not proto_m:
        return None
    proto = proto_m.group(1).lower()
    if proto not in ("tcp", "udp"):
        return None

    # Original direction is the first src/dst/sport/dport group.
    pairs: list[tuple[str, str]] = CONNTRACK_KV_RE.findall(text)
    if not pairs:
        return None

    fields: dict[str, str] = {}
    for key, value in pairs:
        if key in fields:
            break  # reply tuple starts
        fields[key] = value

    if not all(k in fields for k in ("src", "dst", "sport", "dport")):
        return None

    try:
        sport = int(fields["sport"])
        dport = int(fields["dport"])
    except ValueError:
        return None

    return Flow(
        proto=proto,
        src=fields["src"],
        dst=fields["dst"],
        sport=sport,
        dport=dport,
    )


def _parse_ip(value: str) -> ipaddress._BaseAddress | None:
    try:
        return ipaddress.ip_address(value)
    except ValueError:
        return None


def is_inbound(flow: Flow, info: LocalNetInfo) -> bool:
    """True when destination is a host-local address (not an external peer)."""
    dst = _parse_ip(flow.dst)
    if dst is None:
        return False
    if dst in info.local_ips:
        return True
    # Packets forwarded straight to a container IP on a Docker bridge still
    # count as inbound to this host's services; docker-proxy hops are dropped
    # separately.
    for net in info.docker_nets:
        if dst in net:
            return True
    return False


def is_docker_proxy_hop(flow: Flow, info: LocalNetInfo) -> bool:
    """Drop internal docker-proxy: bridge gateway → container on a bridge net."""
    src = _parse_ip(flow.src)
    dst = _parse_ip(flow.dst)
    if src is None or dst is None:
        return False
    if src not in info.docker_gateways:
        return False
    for net in info.docker_nets:
        if dst in net:
            return True
    return False


def classify_src_zone(src: str, info: LocalNetInfo) -> str:
    ip = _parse_ip(src)
    if ip is None:
        return "other"

    if isinstance(ip, ipaddress.IPv4Address):
        if ip in LOOPBACK_V4:
            return "loopback"
        if ip in TAILSCALE_V4:
            return "tailscale"
        if ip in info.lan_v4:
            return "lan"
        for net in info.docker_nets:
            if isinstance(net, ipaddress.IPv4Network) and ip in net:
                return "docker"
        return "other"

    # IPv6
    if ip == ipaddress.IPv6Address("::1"):
        return "loopback"
    if ip in TAILSCALE_V6:
        return "tailscale"
    if ip in LINK_LOCAL_V6:
        return "lan"
    if info.lan_v6 is not None and ip in info.lan_v6:
        return "lan"
    for net in info.docker_nets:
        if isinstance(net, ipaddress.IPv6Network) and ip in net:
            return "docker"
    return "other"


def should_record(
    flow: Flow,
    info: LocalNetInfo,
    udp_listening: set[int] | None,
) -> bool:
    if not is_inbound(flow, info):
        return False
    if is_docker_proxy_hop(flow, info):
        return False
    if flow.proto == "udp":
        if udp_listening is None:
            return False
        if flow.dport not in udp_listening:
            return False
    return True


def escape_prom_label(value: str) -> str:
    return (
        value.replace("\\", "\\\\")
        .replace("\n", "\\n")
        .replace('"', '\\"')
    )


def format_prometheus(
    counters: dict[tuple[str, str, str], int],
    last_seen: dict[tuple[str, str, str], float],
    collector_start: float,
    events_lost: int,
) -> str:
    lines: list[str] = [
        "# HELP port_audit_connections_total Cumulative inbound NEW connections by proto/port/src_zone",
        "# TYPE port_audit_connections_total counter",
    ]
    for (proto, port, zone), value in sorted(counters.items()):
        lines.append(
            'port_audit_connections_total{proto="%s",port="%s",src_zone="%s"} %d'
            % (escape_prom_label(proto), escape_prom_label(port), escape_prom_label(zone), value)
        )

    lines.append(
        "# HELP port_audit_last_seen_timestamp_seconds Unix time of last inbound NEW for proto/port/src_zone"
    )
    lines.append("# TYPE port_audit_last_seen_timestamp_seconds gauge")
    for (proto, port, zone), ts in sorted(last_seen.items()):
        lines.append(
            'port_audit_last_seen_timestamp_seconds{proto="%s",port="%s",src_zone="%s"} %.3f'
            % (escape_prom_label(proto), escape_prom_label(port), escape_prom_label(zone), ts)
        )

    lines.append(
        "# HELP port_audit_collector_start_timestamp_seconds When inbound auditing first started (persisted)"
    )
    lines.append("# TYPE port_audit_collector_start_timestamp_seconds gauge")
    lines.append("port_audit_collector_start_timestamp_seconds %.3f" % collector_start)

    lines.append(
        "# HELP port_audit_events_lost_total Conntrack event loss counter reported by the collector"
    )
    lines.append("# TYPE port_audit_events_lost_total counter")
    lines.append("port_audit_events_lost_total %d" % events_lost)
    lines.append("")
    return "\n".join(lines)


def atomic_write_text(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    try:
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(content)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)
    finally:
        # Never leave a stale .tmp next to the published file.
        if tmp.exists():
            try:
                tmp.unlink()
            except OSError:
                pass


def load_state(path: Path) -> tuple[dict[tuple[str, str, str], int], dict[tuple[str, str, str], float], float, int]:
    counters: dict[tuple[str, str, str], int] = {}
    last_seen: dict[tuple[str, str, str], float] = {}
    collector_start = time.time()
    events_lost = 0

    if not path.is_file():
        return counters, last_seen, collector_start, events_lost

    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        print(f"port-audit: ignoring bad state file: {exc}", file=sys.stderr)
        return counters, last_seen, collector_start, events_lost

    if isinstance(data.get("collector_start"), (int, float)):
        collector_start = float(data["collector_start"])
    if isinstance(data.get("events_lost"), int):
        events_lost = int(data["events_lost"])

    for item in data.get("series") or []:
        try:
            key = (str(item["proto"]), str(item["port"]), str(item["src_zone"]))
            counters[key] = int(item.get("count", 0))
            if "last_seen" in item:
                last_seen[key] = float(item["last_seen"])
        except (KeyError, TypeError, ValueError):
            continue

    return counters, last_seen, collector_start, events_lost


def dump_state(
    path: Path,
    counters: dict[tuple[str, str, str], int],
    last_seen: dict[tuple[str, str, str], float],
    collector_start: float,
    events_lost: int,
) -> None:
    series = []
    for key, count in sorted(counters.items()):
        proto, port, zone = key
        entry = {
            "proto": proto,
            "port": port,
            "src_zone": zone,
            "count": count,
        }
        if key in last_seen:
            entry["last_seen"] = last_seen[key]
        series.append(entry)

    payload = {
        "version": 1,
        "collector_start": collector_start,
        "events_lost": events_lost,
        "series": series,
    }
    atomic_write_text(path, json.dumps(payload, indent=2, sort_keys=True) + "\n")


# --- host discovery ---------------------------------------------------------


def _iface_networks_from_ip_json(payload: object) -> LocalNetInfo:
    local_ips: set[ipaddress._BaseAddress] = set()
    docker_nets: list[ipaddress._BaseNetwork] = []
    docker_gateways: set[ipaddress._BaseAddress] = set()
    lan_v4 = DEFAULT_LAN_V4
    lan_v6: ipaddress.IPv6Network | None = None

    if not isinstance(payload, list):
        payload = []

    for iface in payload:
        if not isinstance(iface, dict):
            continue
        name = str(iface.get("ifname") or "")
        is_docker = name == "docker0" or name.startswith("br-")
        for addr_info in iface.get("addr_info") or []:
            if not isinstance(addr_info, dict):
                continue
            local = addr_info.get("local")
            prefix = addr_info.get("prefixlen")
            if not local or prefix is None:
                continue
            try:
                ip = ipaddress.ip_address(str(local))
                net = ipaddress.ip_network(f"{local}/{int(prefix)}", strict=False)
            except ValueError:
                continue
            local_ips.add(ip)
            if is_docker:
                docker_nets.append(net)
                docker_gateways.add(ip)
            # Prefer primary LAN IPv4/IPv6 from a non-docker, non-lo, non-tailscale NIC.
            if name not in ("lo", "tailscale0") and not is_docker:
                if isinstance(net, ipaddress.IPv4Network) and not ip.is_loopback:
                    # Keep first /24-ish LAN we see; prefer 192.168.1.0/24 if present.
                    if net.prefixlen <= 24:
                        if lan_v4 == DEFAULT_LAN_V4 or str(net) == "192.168.1.0/24":
                            lan_v4 = ipaddress.IPv4Network(f"{ip}/{net.prefixlen}", strict=False)
                if isinstance(net, ipaddress.IPv6Network) and not ip.is_loopback and not ip.is_link_local:
                    if lan_v6 is None or net.prefixlen == 64:
                        lan_v6 = ipaddress.IPv6Network(f"{ip}/64", strict=False)

    # Always include loopback addresses as local.
    local_ips.add(ipaddress.ip_address("127.0.0.1"))
    local_ips.add(ipaddress.ip_address("::1"))

    if not docker_nets:
        for cidr in FALLBACK_DOCKER_NETS:
            docker_nets.append(ipaddress.ip_network(cidr))

    return LocalNetInfo(
        local_ips=local_ips,
        lan_v4=lan_v4,
        lan_v6=lan_v6,
        docker_nets=docker_nets,
        docker_gateways=docker_gateways,
    )


def discover_local_net_info() -> LocalNetInfo:
    try:
        out = subprocess.check_output(
            ["ip", "-j", "addr"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=10,
        )
        payload = json.loads(out)
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError) as exc:
        print(f"port-audit: ip -j addr failed ({exc}); using fallbacks", file=sys.stderr)
        payload = []
    return _iface_networks_from_ip_json(payload)


def parse_proc_udp_listeners(content: str) -> set[int]:
    """Parse /proc/net/udp{,6} and return local ports in LISTEN-ish use (state 07)."""
    ports: set[int] = set()
    for line in content.splitlines()[1:]:
        parts = line.split()
        if len(parts) < 4:
            continue
        local = parts[1]
        state = parts[3].lower()
        # 07 = TCP_CLOSE which for UDP means a bound socket.
        if state != "07":
            continue
        if ":" not in local:
            continue
        port_hex = local.rsplit(":", 1)[-1]
        try:
            ports.add(int(port_hex, 16))
        except ValueError:
            continue
    return ports


def load_udp_listening_ports() -> set[int]:
    ports: set[int] = set()
    for path in ("/proc/net/udp", "/proc/net/udp6"):
        try:
            with open(path, "r", encoding="utf-8") as f:
                ports |= parse_proc_udp_listeners(f.read())
        except OSError:
            continue
    return ports


def parse_events_lost(line: str) -> int | None:
    m = EVENT_LOST_RE.search(line)
    if not m:
        return None
    raw = m.group(1) or m.group(2)
    if raw is None:
        return None
    try:
        return int(raw)
    except ValueError:
        return None


# --- runtime ----------------------------------------------------------------


class Auditor:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.counters, self.last_seen, self.collector_start, self.events_lost = load_state(STATE_FILE)
        self.info = discover_local_net_info()
        self.udp_listening = load_udp_listening_ports()
        self._seen_reconcile: set[tuple[str, str, int, str, int]] = set()
        self._stop = threading.Event()
        self._dirty = False

    def record_flow(self, flow: Flow, now: float | None = None) -> bool:
        if now is None:
            now = time.time()
        with self._lock:
            info = self.info
            udp_ports = self.udp_listening
        if not should_record(flow, info, udp_ports):
            return False
        zone = classify_src_zone(flow.src, info)
        key = (flow.proto, str(flow.dport), zone)
        with self._lock:
            self.counters[key] = self.counters.get(key, 0) + 1
            self.last_seen[key] = now
            self._dirty = True
        return True

    def note_events_lost(self, n: int) -> None:
        if n <= 0:
            return
        with self._lock:
            # Conntrack may reprint a cumulative lost count; keep the max.
            if n > self.events_lost:
                self.events_lost = n
                self._dirty = True

    def refresh_local_info(self) -> None:
        info = discover_local_net_info()
        with self._lock:
            self.info = info

    def refresh_udp_listening(self) -> None:
        ports = load_udp_listening_ports()
        with self._lock:
            self.udp_listening = ports

    def write_metrics(self) -> None:
        with self._lock:
            content = format_prometheus(
                dict(self.counters),
                dict(self.last_seen),
                self.collector_start,
                self.events_lost,
            )
        atomic_write_text(PROM_FILE, content)

    def persist_state(self, force: bool = False) -> None:
        with self._lock:
            if not force and not self._dirty:
                return
            counters = dict(self.counters)
            last_seen = dict(self.last_seen)
            start = self.collector_start
            lost = self.events_lost
            self._dirty = False
        dump_state(STATE_FILE, counters, last_seen, start, lost)

    def stop(self) -> None:
        self._stop.set()

    def stopped(self) -> bool:
        return self._stop.is_set()


def _run_conntrack_event_reader(auditor: Auditor) -> None:
    """Long-running conntrack -E -e NEW reader."""
    cmd = ["conntrack", "-E", "-e", "NEW"]
    while not auditor.stopped():
        try:
            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                bufsize=1,
            )
        except OSError as exc:
            print(f"port-audit: cannot start conntrack -E: {exc}", file=sys.stderr)
            time.sleep(5)
            continue

        assert proc.stdout is not None
        try:
            for line in proc.stdout:
                if auditor.stopped():
                    break
                lost = parse_events_lost(line)
                if lost is not None:
                    auditor.note_events_lost(lost)
                flow = parse_conntrack_line(line)
                if flow is not None:
                    auditor.record_flow(flow)
        finally:
            try:
                proc.terminate()
                proc.wait(timeout=3)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass

        if auditor.stopped():
            break
        print("port-audit: conntrack -E exited; restarting in 2s", file=sys.stderr)
        time.sleep(2)


def _reconcile_snapshot(auditor: Auditor) -> None:
    """Backup path: scan conntrack -L for flows we may have missed."""
    try:
        out = subprocess.check_output(
            ["conntrack", "-L"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=20,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        print(f"port-audit: conntrack -L failed: {exc}", file=sys.stderr)
        return

    now = time.time()
    for line in out.splitlines():
        flow = parse_conntrack_line(line)
        if flow is None:
            continue
        identity = (flow.proto, flow.src, flow.sport, flow.dst, flow.dport)
        if identity in auditor._seen_reconcile:
            continue
        if auditor.record_flow(flow, now=now):
            auditor._seen_reconcile.add(identity)

    # Bound memory: keep only recent identities by clearing periodically.
    if len(auditor._seen_reconcile) > 50000:
        auditor._seen_reconcile.clear()


def main() -> int:
    TEXTFILE_DIR.mkdir(parents=True, exist_ok=True)
    STATE_DIR.mkdir(parents=True, exist_ok=True)

    auditor = Auditor()
    print(
        f"port-audit: writing {PROM_FILE} every {METRICS_INTERVAL_SEC}s; "
        f"state {STATE_FILE}; local_ips={len(auditor.info.local_ips)} "
        f"docker_nets={len(auditor.info.docker_nets)}",
        flush=True,
    )
    auditor.write_metrics()
    auditor.persist_state(force=True)

    def _handle_signal(signum: int, _frame: object) -> None:
        print(f"port-audit: got signal {signum}; flushing state", flush=True)
        auditor.stop()

    signal.signal(signal.SIGTERM, _handle_signal)
    signal.signal(signal.SIGINT, _handle_signal)

    event_thread = threading.Thread(
        target=_run_conntrack_event_reader,
        args=(auditor,),
        name="conntrack-E",
        daemon=True,
    )
    event_thread.start()

    next_metrics = time.monotonic()
    next_state = time.monotonic() + STATE_INTERVAL_SEC
    next_local = time.monotonic() + LOCAL_IP_REFRESH_SEC
    next_udp = time.monotonic() + UDP_LISTEN_REFRESH_SEC
    next_reconcile = time.monotonic() + RECONCILE_INTERVAL_SEC

    try:
        while not auditor.stopped():
            now = time.monotonic()
            if now >= next_metrics:
                auditor.write_metrics()
                next_metrics = now + METRICS_INTERVAL_SEC
            if now >= next_state:
                auditor.persist_state()
                next_state = now + STATE_INTERVAL_SEC
            if now >= next_local:
                auditor.refresh_local_info()
                next_local = now + LOCAL_IP_REFRESH_SEC
            if now >= next_udp:
                auditor.refresh_udp_listening()
                next_udp = now + UDP_LISTEN_REFRESH_SEC
            if now >= next_reconcile:
                _reconcile_snapshot(auditor)
                next_reconcile = now + RECONCILE_INTERVAL_SEC
            time.sleep(0.5)
    finally:
        auditor.write_metrics()
        auditor.persist_state(force=True)
        print("port-audit: stopped", flush=True)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
