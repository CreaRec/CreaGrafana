# Debian / Docker operations

Useful commands for the CreaGrafana stack on the Debian server.

Deploy directory (default): `/home/crearec/crea-grafana`

Releases are deployed by GitHub Actions on `main`. You can also use Portainer for the same containers.

## Container control

```sh
cd /home/crearec/crea-grafana
docker compose ps
docker compose logs -f
docker compose logs --tail=100 alloy
docker compose logs --tail=100 grafana
docker compose logs --tail=50 grafana-image-renderer
docker compose logs --tail=50 listen-ports
docker compose logs --tail=50 port-audit
docker compose restart
docker compose stop
docker compose up -d
```

## Host listen ports

Sidecar `listen-ports` runs `ss -tulpn` every 15s (TCP LISTEN only — for picking free ports) into `data/listen-ports/` (Prometheus textfile). Alloy scrapes that file into Mimir. Dashboard: **CreaGrafana → Host listen ports**.

```sh
docker compose up -d --force-recreate listen-ports
docker compose logs --tail=20 listen-ports
# Expect: listen-ports scrape: ss_lines=N tcp_rows=M samples=M
sudo grep '^host_socket_listen{' data/listen-ports/listen_ports.prom | head -1
# HELP line must say "ss -tulpn" (not tlnp) — otherwise the old process is still running
```

`export.sh` is bind-mounted; a normal `compose up -d` does **not** reload it — use `--force-recreate listen-ports` after script changes.

```sh
docker compose ps listen-ports alloy
docker compose logs --tail=50 listen-ports
ls -la data/listen-ports/
# Explore (Mimir): host_socket_listen
```

Needs `network_mode: host`, `pid: host`, `SYS_PTRACE`, `apparmor:unconfined`, and a read-only `/var/run/docker.sock` mount so `ss -p` can resolve process names and Docker can map published ports / PIDs to `container` + `compose_service` labels.

## Port usage audit

Sidecar `port-audit` streams `conntrack -E -e NEW` (host net + `NET_ADMIN` + `DAC_OVERRIDE`; `cap_drop: ALL`), filters outbound / docker-proxy hops, classifies `src_zone`, and writes `data/listen-ports/port_audit.prom` every ~15s. `DAC_OVERRIDE` is needed because host bind mounts under `data/` are owned by `crearec` (mode `0755`) and `cap_drop: ALL` removes root's normal write bypass. Cumulative counters live in `data/port-audit/state.json` so they survive container restarts and Mimir's 14-day retention. Dashboard: **CreaGrafana → Port usage audit**.

```sh
docker compose up -d --force-recreate port-audit
docker compose logs --tail=20 port-audit
# Expect: port-audit: writing /textfile/port_audit.prom …
sudo grep '^port_audit_connections_total{' data/listen-ports/port_audit.prom | head -3
ls -la data/port-audit/state.json
```

`collector.py` / `entrypoint.sh` are bind-mounted — use `--force-recreate port-audit` after script changes.

## Config changes

Compose and `config/` are owned by git/Actions. Prefer changing them in the repo.

For `.env` only (password, `GRAFANA_BIND`):

```sh
cd /home/crearec/crea-grafana
nano .env
docker compose up -d
```

## Disk / data

```sh
du -sh data/*
docker system df
```

## Troubleshooting

```sh
docker compose ps
docker network inspect lgtm
docker compose logs --tail=100 alloy loki tempo mimir grafana grafana-image-renderer listen-ports port-audit
```

Compose fails with “network lgtm declared as external but could not be found”:

```sh
docker network create lgtm
docker compose up -d
```

Cannot open Grafana from your laptop: confirm you are on Tailscale, `GRAFANA_BIND` is the server’s Tailscale IP (not `0.0.0.0` / public NIC), and ACLs allow TCP 3000.

Missing `.env` causes the Actions deploy step to fail with an explicit error — bootstrap `.env` once (see [docker.md](docker.md)).
