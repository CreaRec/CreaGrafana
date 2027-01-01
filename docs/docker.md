# Docker + Tailscale deployment

CreaGrafana runs as Docker Compose on the same Debian host as your bots. Releases sync **compose + config** from git via GitHub Actions on `main` when those paths change (library-only commits under `packages/crea-otel/` skip deploy). There is no custom GHCR image and no local deploy script.

Upstream images: `grafana/alloy`, `grafana/loki`, `grafana/tempo`, `grafana/mimir`, `grafana/grafana`, `grafana/grafana-image-renderer` (tags pinned in `.env`). Host listen-ports uses `alpine` (see `LISTEN_PORTS_IMAGE`) with `network_mode: host`, `pid: host`, `SYS_PTRACE`, `apparmor:unconfined`, and `/var/run/docker.sock` (ro) so `ss -tulpn` lists TCP LISTEN ports (for free-port picking) with process names and Docker `container` + Compose `compose_service`. Port-audit uses the same Alpine tag (`PORT_AUDIT_IMAGE`) with `network_mode: host`, `cap_add: [NET_ADMIN, DAC_OVERRIDE]`, and `cap_drop: ALL` to stream inbound `conntrack` NEW events into the shared Alloy textfile directory (persisted counters in `data/port-audit/`). `NET_ADMIN` is required for `conntrack`; `DAC_OVERRIDE` is required so root can still write into `crearec`-owned bind mounts after `cap_drop: ALL` strips the usual DAC bypass. The container stays root because Docker does not grant ambient capabilities to non-root UIDs. Alloy itself also mounts `/var/run/docker.sock` (ro) so `discovery.docker` / `loki.source.docker` can ship logs from containers named `crea-dashboard-*` into Loki (HA file tailing is unchanged). `grafana-image-renderer` stays on the Compose `lgtm` network only (no published host ports); Grafana reaches it at `http://grafana-image-renderer:8081/render` and the renderer callbacks to `http://grafana:3000/` (no subpath — `GF_SERVER_SERVE_FROM_SUB_PATH` is unset).

## How a release works

1. Merge or push to `main`.
2. Actions runs `./scripts/test.sh` (config contracts + `docker compose config`).
3. Actions joins Tailscale (`tag:ci`), SCPs `docker-compose.yml` and `config/` to the server, then runs `docker compose pull && docker compose up -d`. If `docker-compose.yml` or `config/grafana/` changed, it also restarts the Grafana container and waits for `/api/health` — Grafana does not reload bind-mounted alert rules or dashboards on `up -d` alone. The deploy job fails if Grafana does not become healthy.

Secrets and bind addresses stay on the server in `.env`. Data under `data/` is never overwritten by Actions.

## One-time server bootstrap

Use the same Linux user that runs Docker/Portainer (`crearec`).

### 1. Deploy directory

Default path: `/home/crearec/crea-grafana`

```sh
mkdir -p /home/crearec/crea-grafana/data/{alloy,loki,tempo,mimir,grafana,listen-ports,port-audit}
cd /home/crearec/crea-grafana
docker network create lgtm 2>/dev/null || true
```

Copy `docker-compose.yml` and `config/` from the repo once (Actions will refresh them on later deploys).

### 2. Create `.env`

```sh
cp /path/to/checkout/.env.example .env
```

Set at least:

```sh
# Your Tailscale IP (ip addr show tailscale0) — do not use 0.0.0.0
GRAFANA_BIND=100.x.x.x
ALLOY_UI_BIND=100.x.x.x

GF_SECURITY_ADMIN_USER=admin
GF_SECURITY_ADMIN_PASSWORD='pick-a-strong-password'

GF_SERVER_ROOT_URL=http://100.x.x.x:3000

# Home Assistant webhook for Grafana alerts (compose has a placeholder default if unset):
HA_ALERT_WEBHOOK_URL='http://<ha-host>:8123/api/webhook/<id>'
```

OTLP ports `4317`/`4318` are published on all interfaces so other containers on the host can use `127.0.0.1:4318`. Prefer attaching bots to the external Docker network `lgtm` and using `http://alloy:4318` (see [examples/README.md](../examples/README.md)).

### 3. First start

```sh
cd /home/crearec/crea-grafana
docker compose pull
docker compose up -d
docker compose ps
```

Or merge to `main` and let Actions deploy after `.env` and `data/` exist.

Open Grafana at `http://<GRAFANA_BIND>:3000` from a device on your Tailscale network. Restrict Tailscale ACLs so only you (or your admin group) can reach TCP 3000 on that host.

### 4. Portainer

You can manage the same stack in Portainer. Prefer not editing compose by hand in Portainer if Actions owns the files — change configs in git.

## GitHub Actions secrets

| Secret | Purpose |
|--------|---------|
| `DEPLOY_SSH_KEY` | Private key for SSH deploy |
| `DEPLOY_HOST` | Tailscale IP or MagicDNS hostname of the server |
| `DEPLOY_USER` | SSH user (for example `crearec`) |
| `TS_OAUTH_CLIENT_ID` | Tailscale OAuth client ID (Trust credentials) for ephemeral CI nodes |
| `TS_OAUTH_SECRET` | Tailscale OAuth client secret |

Deploy joins the tailnet with `tag:ci` via [`tailscale/github-action`](https://github.com/tailscale/github-action), then SSHs to `DEPLOY_HOST`. Create the OAuth client under Tailscale **Settings → Trust credentials**.

## Day-to-day

Deploy: merge to `main`.

On the server:

```sh
cd /home/crearec/crea-grafana
docker compose ps
docker compose logs -f
docker compose restart
```

After editing `.env` (password, bind IP), recreate:

```sh
docker compose up -d
```
