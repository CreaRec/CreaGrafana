# Debian server layout

Production runs CreaGrafana in Docker on the same Debian host as other CreaRec stacks. See [docker.md](docker.md) for bootstrap and Actions.

## Layout

Default deploy directory: `/home/crearec/crea-grafana`

| Path | Role |
|------|------|
| `docker-compose.yml` | Synced from git by Actions |
| `config/` | Synced from git by Actions (Alloy, Loki, Tempo, Mimir, Grafana provisioning) |
| `.env` | Bind addresses, admin password, image tags (never overwritten by Actions) |
| `data/` | Persistent volumes for all backends (never overwritten by Actions) |

Host user: `crearec`. External Docker network: `lgtm` (create once).

## Prerequisites

- Docker Engine + Compose plugin
- `crearec` can run `docker compose` without sudo
- Tailscale on the server; Grafana bound to the Tailscale IP via `GRAFANA_BIND`
- GitHub Actions secrets listed in [docker.md](docker.md)

## GitHub Actions

Push/merge to `main` runs:

1. `test` — `./scripts/test.sh` (config contracts + `docker compose config`)
2. `deploy` — Tailscale → SCP compose + config → `docker compose pull && up -d`, then `docker compose restart grafana` and a `/api/health` wait when `docker-compose.yml` or `config/grafana/` changed

There is no image publish step. Actions never overwrites `.env` or `data/`.

## Networking with bots

- Bots on network `lgtm`: `OTEL_EXPORTER_OTLP_ENDPOINT=http://alloy:4318`
- Otherwise on the same host: `http://127.0.0.1:4318`

Grafana UI: `http://<GRAFANA_BIND>:3000` over Tailscale only.

## Media USB disk monitoring

Host SMART and filesystem metrics for `/dev/sdb` (`/mnt/media-usb`) are collected by `scripts/media-usb-metrics.py` as user `grok` (every 4 minutes via cron) and pushed via OTLP HTTP to `http://127.0.0.1:4318/v1/metrics` (with a local Prometheus textfile copy at `/home/grok/media-usb-metrics/media_usb_disk.prom`).

- Sudoers for `grok` (in `/etc/sudoers.d/grok-smart`): `NOPASSWD: /usr/sbin/smartctl -a /dev/sdb` and `NOPASSWD: /usr/sbin/smartctl -n standby -a /dev/sdb`. The collector prefers `-n standby` (checked via `sudo -n -l`) so a sleeping disk is not spun up; it falls back to `smartctl -a` only if the standby rule is missing.
- In standby the collector still emits `media_usb_disk_present`, `media_usb_mount_present`, `media_usb_disk_standby=1`, and `media_usb_metrics_last_success_timestamp_seconds`. It does **not** emit SMART attributes or filesystem size/free metrics (`statvfs` on ntfs-3g can wake the drive). Alert rules stay quiet: SMART and low-free-space rules use `noDataState: OK`; presence and last-success timestamps keep being updated.
- Dashboard: `config/grafana/dashboards/media-usb-disk.json` (`uid: crea-media-usb-disk`)
- Alert rules: `config/grafana/provisioning/alerting/media-usb-disk.yaml` (label `disk=media-usb`); `config/grafana/provisioning/alerting/utilities.yaml` (label `scope=utilities`, WaterSmart water freshness and per-source sync health via CreaDashboard Infinity datasource). The water rule thresholds the Infinity **table** directly (no Reduce) so string column `lastDataDate` becomes an alert label; HA copy prefers the date and falls back to the static line `больше 3 дней`. Infinity's backend parser tries `root_selector` as gjson first — wrap the JSONata in parentheses (`([...])`) or gjson returns `[{}]` and the rule stays NoData. `util-sync-failing` uses gjson `sources` against `/api/utilities/sync-health` with columns `failing` (number) + `source` (string label only).
- Home Assistant notifications: `config/grafana/provisioning/alerting/home-assistant.yaml` — contact point `Home Assistant` (webhook, uid `crea-ha-webhook`) is the only notifier. Grafana posts its default webhook JSON (includes `title`, `message`, `state`, `alerts`) to `${HA_ALERT_WEBHOOK_URL}`; HA automations can use `trigger.json.title` / `trigger.json.message` for iOS push. Title/message use the provisioned `crea_ha.*` templates: short Russian firing/resolved text with the reduced value (query B) and unit, not the default `ValueString` label dump. Numeric values are rounded to one decimal (trailing `.0` dropped). Rules may set `value_format: duration` plus `value_display: '{{ humanizeDuration $values.B.Value }}'` (see `media-usb-metrics-stale`) so age-in-seconds becomes a Russian duration such as `59 мин` or `1 ч 2 мин`. Rules may instead set `ha_message` to a fully expanded Russian sentence (see `util-water-data-stale`); the template prints that line and never emits raw `{{ ... }}` if expansion failed. The provisioned policy tree uses this contact point as the root receiver and as child routes for `disk=media-usb`, `scope=server-health`, and `scope=utilities`. The file also `deleteContactPoints` / `deleteTemplates` the previous receiver (`crea-telegram` / `crea_telegram.message`). Provisioning a policy tree replaces the whole tree. YAML-only alerting and dashboard changes are not picked up by `docker compose up -d` (the container is not recreated). Actions restarts Grafana and waits for `/api/health` when `docker-compose.yml` or `config/grafana/` changes; after a manual copy, run `docker compose restart grafana`. Grafana installs the Infinity plugin via `GF_INSTALL_PLUGINS=yesoreyeram-infinity-datasource 3.7.1` (space-separated version pin for Grafana 11.5.2; `@version` is invalid and crash-loops the container).
- **Required before deploy:** set the following in `/home/crearec/crea-grafana/.env` (Actions never overwrites `.env`). Compose falls back to a placeholder webhook URL if unset; set the real HA webhook before relying on alerts:
  ```
  HA_ALERT_WEBHOOK_URL=http://<ha-host>:8123/api/webhook/<id>
  ```
  Merge to `main` after `.env` is updated so alerts reach Home Assistant.
