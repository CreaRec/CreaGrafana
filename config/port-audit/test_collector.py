#!/usr/bin/env python3
"""Unit tests for port-audit collector helpers."""

from __future__ import annotations

import ipaddress
import json
import tempfile
import unittest
from pathlib import Path

from collector import (
    Flow,
    LocalNetInfo,
    atomic_write_text,
    classify_src_zone,
    dump_state,
    format_prometheus,
    is_docker_proxy_hop,
    is_inbound,
    load_state,
    parse_conntrack_line,
    parse_events_lost,
    parse_proc_udp_listeners,
    should_record,
    _iface_networks_from_ip_json,
)


def _info(
    local: list[str] | None = None,
    lan_v4: str = "192.168.1.0/24",
    lan_v6: str | None = "2a00:1450:4001::/64",
    docker_nets: list[str] | None = None,
    docker_gateways: list[str] | None = None,
) -> LocalNetInfo:
    return LocalNetInfo(
        local_ips={ipaddress.ip_address(x) for x in (local or ["192.168.1.135", "100.118.169.52", "127.0.0.1"])},
        lan_v4=ipaddress.ip_network(lan_v4),
        lan_v6=ipaddress.ip_network(lan_v6) if lan_v6 else None,
        docker_nets=[ipaddress.ip_network(n) for n in (docker_nets or ["172.17.0.0/16"])],
        docker_gateways={ipaddress.ip_address(x) for x in (docker_gateways or ["172.17.0.1"])},
    )


class ParseConntrackTests(unittest.TestCase):
    def test_new_tcp_event(self) -> None:
        line = (
            "    [NEW] tcp      6 120 SYN_SENT src=192.168.1.10 dst=192.168.1.135 "
            "sport=54321 dport=443 [UNREPLIED] src=192.168.1.135 dst=192.168.1.10 "
            "sport=443 dport=54321"
        )
        flow = parse_conntrack_line(line)
        self.assertEqual(
            flow,
            Flow(proto="tcp", src="192.168.1.10", dst="192.168.1.135", sport=54321, dport=443),
        )

    def test_list_udp_line(self) -> None:
        line = (
            "udp      17 30 src=100.1.2.3 dst=100.118.169.52 sport=12345 dport=41641 "
            "[UNREPLIED] src=100.118.169.52 dst=100.1.2.3 sport=41641 dport=12345"
        )
        flow = parse_conntrack_line(line)
        assert flow is not None
        self.assertEqual(flow.proto, "udp")
        self.assertEqual(flow.dport, 41641)
        self.assertEqual(flow.dst, "100.118.169.52")

    def test_ignores_icmp(self) -> None:
        line = "icmp     1 30 src=1.2.3.4 dst=192.168.1.135 type=8 code=0 id=1 [UNREPLIED]"
        self.assertIsNone(parse_conntrack_line(line))

    def test_events_lost(self) -> None:
        self.assertEqual(parse_events_lost("conntrack v1.4.7: 12 events have been lost"), 12)
        self.assertIsNone(parse_events_lost("normal line"))


class FilterAndZoneTests(unittest.TestCase):
    def setUp(self) -> None:
        self.info = _info()

    def test_outbound_filtered(self) -> None:
        flow = Flow("tcp", "192.168.1.135", "8.8.8.8", 55555, 443)
        self.assertFalse(is_inbound(flow, self.info))
        self.assertFalse(should_record(flow, self.info, {443}))

    def test_inbound_lan_kept(self) -> None:
        flow = Flow("tcp", "192.168.1.50", "192.168.1.135", 40000, 22)
        self.assertTrue(is_inbound(flow, self.info))
        self.assertTrue(should_record(flow, self.info, set()))
        self.assertEqual(classify_src_zone(flow.src, self.info), "lan")

    def test_tailscale_zone(self) -> None:
        self.assertEqual(classify_src_zone("100.90.1.2", self.info), "tailscale")
        self.assertEqual(classify_src_zone("fd7a:115c:a1e0::1", self.info), "tailscale")

    def test_loopback_zone(self) -> None:
        self.assertEqual(classify_src_zone("127.0.0.1", self.info), "loopback")
        self.assertEqual(classify_src_zone("::1", self.info), "loopback")

    def test_docker_zone_and_proxy_hop(self) -> None:
        hop = Flow("tcp", "172.17.0.1", "172.17.0.5", 12345, 8080)
        self.assertTrue(is_docker_proxy_hop(hop, self.info))
        self.assertFalse(should_record(hop, self.info, set()))
        self.assertEqual(classify_src_zone("172.17.0.9", self.info), "docker")

    def test_link_local_is_lan(self) -> None:
        self.assertEqual(classify_src_zone("fe80::1", self.info), "lan")

    def test_other_zone(self) -> None:
        self.assertEqual(classify_src_zone("203.0.113.9", self.info), "other")

    def test_udp_requires_listening_port(self) -> None:
        flow = Flow("udp", "192.168.1.50", "192.168.1.135", 1, 5353)
        self.assertFalse(should_record(flow, self.info, set()))
        self.assertTrue(should_record(flow, self.info, {5353}))


class UdpProcParseTests(unittest.TestCase):
    def test_parse_proc_udp(self) -> None:
        sample = (
            "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode ref pointer drops\n"
            "   7: 00000000:14E9 00000000:0000 07 00000000:00000000 00:00000000 00000000     0        0 123 2 0 0\n"
            "  12: 0100007F:0035 00000000:0000 07 00000000:00000000 00:00000000 00000000   101        0 456 2 0 0\n"
            "  13: 0100007F:0035 0100007F:ABCD 01 00000000:00000000 00:00000000 00000000   101        0 789 2 0 0\n"
        )
        ports = parse_proc_udp_listeners(sample)
        self.assertEqual(ports, {5353, 53})


class StateAndPromTests(unittest.TestCase):
    def test_format_prometheus(self) -> None:
        text = format_prometheus(
            {("tcp", "22", "lan"): 3, ("tcp", "22", "tailscale"): 1},
            {("tcp", "22", "lan"): 1700000000.5},
            collector_start=1690000000.0,
            events_lost=2,
        )
        self.assertIn('port_audit_connections_total{proto="tcp",port="22",src_zone="lan"} 3', text)
        self.assertIn(
            'port_audit_last_seen_timestamp_seconds{proto="tcp",port="22",src_zone="lan"} 1700000000.500',
            text,
        )
        self.assertIn("port_audit_collector_start_timestamp_seconds 1690000000.000", text)
        self.assertIn("port_audit_events_lost_total 2", text)
        self.assertIn("# TYPE port_audit_connections_total counter", text)

    def test_atomic_state_roundtrip(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "state.json"
            counters = {("tcp", "443", "lan"): 9}
            last_seen = {("tcp", "443", "lan"): 1700000001.0}
            dump_state(path, counters, last_seen, 1680000000.0, 4)
            self.assertTrue(path.is_file())
            self.assertFalse((path.parent / "state.json.tmp").exists())
            loaded_c, loaded_l, start, lost = load_state(path)
            self.assertEqual(loaded_c, counters)
            self.assertEqual(loaded_l, last_seen)
            self.assertEqual(start, 1680000000.0)
            self.assertEqual(lost, 4)

    def test_atomic_write_cleans_tmp(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "port_audit.prom"
            atomic_write_text(path, "hello\n")
            self.assertEqual(path.read_text(encoding="utf-8"), "hello\n")
            leftovers = list(Path(tmp).glob("*.tmp"))
            self.assertEqual(leftovers, [])

    def test_iface_discovery_marks_docker(self) -> None:
        payload = [
            {
                "ifname": "enp2s0",
                "addr_info": [
                    {"local": "192.168.1.135", "prefixlen": 24, "family": "inet"},
                    {"local": "2a00:1450:4001::135", "prefixlen": 64, "family": "inet6"},
                ],
            },
            {
                "ifname": "docker0",
                "addr_info": [{"local": "172.17.0.1", "prefixlen": 16, "family": "inet"}],
            },
            {
                "ifname": "tailscale0",
                "addr_info": [{"local": "100.118.169.52", "prefixlen": 32, "family": "inet"}],
            },
        ]
        info = _iface_networks_from_ip_json(payload)
        self.assertIn(ipaddress.ip_address("192.168.1.135"), info.local_ips)
        self.assertIn(ipaddress.ip_address("172.17.0.1"), info.docker_gateways)
        self.assertTrue(any(ipaddress.ip_address("172.17.0.9") in n for n in info.docker_nets))
        self.assertEqual(info.lan_v4, ipaddress.ip_network("192.168.1.0/24"))


if __name__ == "__main__":
    unittest.main()
