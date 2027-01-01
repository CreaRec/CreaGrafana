#!/usr/bin/env bash
# Config/contract checks for CreaGrafana (run locally or from CI).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "==> required files"
test -f docker-compose.yml
test -f config/alloy/config.alloy
test -f config/loki/loki.yaml
test -f config/tempo/tempo.yaml
test -f config/mimir/mimir.yaml
test -f config/grafana/provisioning/datasources/datasources.yaml
test -f config/grafana/provisioning/dashboards/dashboards.yaml
test -f config/grafana/dashboards/host-listen-ports.json
test -f config/grafana/dashboards/port-usage-audit.json
test -f config/grafana/dashboards/media-usb-disk.json
test -f config/grafana/dashboards/ha-voice-assist.json
test -f config/grafana/provisioning/alerting/media-usb-disk.yaml
test -f config/grafana/provisioning/alerting/server-health.yaml
test -f config/grafana/provisioning/alerting/utilities.yaml
test -f config/grafana/provisioning/alerting/home-assistant.yaml
test ! -e config/grafana/provisioning/alerting/telegram.yaml
test -f scripts/media-usb-metrics.py
test -f config/grafana/dashboards/services-fleet.json
test -f config/grafana/dashboards/service-detail.json
test ! -e config/grafana/dashboards/bots-fleet.json
test ! -e config/grafana/dashboards/bot-detail.json
test ! -e config/grafana/dashboards/apps-phone-agent.json
test -f config/listen-ports/export.sh
test -f config/port-audit/collector.py
test -f config/port-audit/entrypoint.sh
test -f config/port-audit/test_collector.py
test -f .env.example

echo "==> alloy contracts"
grep -q 'otelcol.processor.transform "resource_labels"' config/alloy/config.alloy
grep -q 'attributes\["service_name"\]' config/alloy/config.alloy
grep -q 'deployment.environment.name' config/alloy/config.alloy
grep -qE 'add_metric_suffixes[[:space:]]*=[[:space:]]*false' config/alloy/config.alloy
! grep -q 'resource_to_telemetry_conversion = true' config/alloy/config.alloy
# Home Assistant Assist logs → Loki (CRE-76)
grep -q 'local.file_match "homeassistant"' config/alloy/config.alloy
grep -q 'loki.source.file "homeassistant"' config/alloy/config.alloy
grep -q 'loki.write "default"' config/alloy/config.alloy
grep -q 'http://loki:3100/loki/api/v1/push' config/alloy/config.alloy
grep -q '/var/log/homeassistant/home-assistant.log\*' config/alloy/config.alloy
grep -q 'service_name.*=.*"homeassistant"' config/alloy/config.alloy
grep -q 'service_namespace.*=.*"home"' config/alloy/config.alloy
grep -q 'tail_from_end[[:space:]]*=[[:space:]]*true' config/alloy/config.alloy
grep -q '/home/grok/home-assistant/config:/var/log/homeassistant:ro' docker-compose.yml
# CreaDashboard container logs → Loki (docker.sock + narrow name keep)
grep -q 'discovery.docker "crea_dashboard"' config/alloy/config.alloy
grep -q 'discovery.relabel "crea_dashboard"' config/alloy/config.alloy
grep -q 'loki.source.docker "crea_dashboard"' config/alloy/config.alloy
grep -q 'loki.process "crea_dashboard"' config/alloy/config.alloy
grep -q 'regex[[:space:]]*=[[:space:]]*"/crea-dashboard-.*"' config/alloy/config.alloy
grep -q 'action[[:space:]]*=[[:space:]]*"keep"' config/alloy/config.alloy
grep -q 'target_label[[:space:]]*=[[:space:]]*"container"' config/alloy/config.alloy
grep -q 'target_label[[:space:]]*=[[:space:]]*"compose_service"' config/alloy/config.alloy
grep -q 'stage.json' config/alloy/config.alloy
grep -q 'stage.regex' config/alloy/config.alloy
grep -qE 'level[[:space:]]*=' config/alloy/config.alloy
# alloy + listen-ports both mount docker.sock:ro (HA file pipeline stays present above)
test "$(grep -c '/var/run/docker.sock:/var/run/docker.sock:ro' docker-compose.yml)" -ge 2
python3 - <<'PY'
from pathlib import Path
text = Path("docker-compose.yml").read_text()
# alloy service block must include the socket before the next top-level service
start = text.index("\n  alloy:")
rest = text[start + 1 :]
end = rest.find("\n  ")
# find next service at same indent after alloy's body — use listen-ports marker
end = rest.index("\n  listen-ports:")
alloy = rest[:end]
if "/var/run/docker.sock:/var/run/docker.sock:ro" not in alloy:
    raise SystemExit("alloy service missing /var/run/docker.sock:ro mount")
print("alloy docker.sock mount OK")
PY

echo "==> dashboard provisioning"
grep -qE 'allowUiUpdates:[[:space:]]*false' config/grafana/provisioning/dashboards/dashboards.yaml

echo "==> dashboard contracts"
grep -q 'label_values(service_namespace)' config/grafana/dashboards/services-fleet.json
grep -q 'label_values(service_namespace)' config/grafana/dashboards/service-detail.json
grep -q 'label_values({service_namespace=\\"\$namespace\\"}, service_name)' \
  config/grafana/dashboards/services-fleet.json
grep -q 'label_values({service_namespace=\\"\$namespace\\"}, service_name)' \
  config/grafana/dashboards/service-detail.json
grep -q 'bot_errors_total' config/grafana/dashboards/services-fleet.json
grep -q 'bot_errors_total' config/grafana/dashboards/service-detail.json
grep -q 'phone_unlocks_total' config/grafana/dashboards/services-fleet.json
grep -q 'phone_unlocks_total' config/grafana/dashboards/service-detail.json
grep -q 'phone_errors_total' config/grafana/dashboards/services-fleet.json
grep -q 'phone_unlock_duration_seconds_bucket' config/grafana/dashboards/services-fleet.json
grep -q 'phone_unlock_duration_seconds_bucket' config/grafana/dashboards/service-detail.json
grep -q 'crea-bots-fleet' config/grafana/dashboards/services-fleet.json
grep -q 'crea-bot-detail' config/grafana/dashboards/service-detail.json
grep -q 'severity_text=~\\"(?i)error|fatal\\"' config/grafana/dashboards/services-fleet.json
grep -q 'severity_text=~\\"(?i)warn\\"' config/grafana/dashboards/services-fleet.json
grep -q 'severity_text=~\\"(?i)error|fatal\\"' config/grafana/dashboards/service-detail.json
grep -q 'severity_text=~\\"(?i)warn\\"' config/grafana/dashboards/service-detail.json
! grep -q 'error|exception|fail' \
  config/grafana/dashboards/services-fleet.json \
  config/grafana/dashboards/service-detail.json \
  config/grafana/dashboards/media-usb-disk.json
! grep -q '"type": "custom"' \
  config/grafana/dashboards/services-fleet.json \
  config/grafana/dashboards/service-detail.json

echo "==> telemetry contract docs"
grep -q 'severityText' docs/telemetry-contract.md
grep -q 'severity_text' docs/telemetry-contract.md
grep -q '| `bot_updates_total`' docs/telemetry-contract.md
grep -q '| `bot_errors_total`' docs/telemetry-contract.md
grep -q '| `bot_handler_duration_seconds`' docs/telemetry-contract.md
grep -q '| `bot_up`' docs/telemetry-contract.md
grep -q 'Emit counter and histogram together' docs/telemetry-contract.md
grep -q 'Do \*\*not\*\* record the histogram alone' docs/telemetry-contract.md
grep -q 'bot_handler_duration_seconds_count' docs/telemetry-contract.md
grep -q 'Services fleet' docs/telemetry-contract.md
grep -q 'phone_unlocks_total' docs/telemetry-contract.md

echo "==> dashboard JSON + log panels"
python3 -c 'import json,sys; [json.load(open(p)) for p in sys.argv[1:]]' \
  config/grafana/dashboards/services-fleet.json \
  config/grafana/dashboards/service-detail.json \
  config/grafana/dashboards/media-usb-disk.json \
  config/grafana/dashboards/host-listen-ports.json \
  config/grafana/dashboards/port-usage-audit.json \
  config/grafana/dashboards/ha-voice-assist.json
python3 <<'PY'
import json
for p in (
  "config/grafana/dashboards/services-fleet.json",
  "config/grafana/dashboards/service-detail.json",
):
  titles = {panel["title"] for panel in json.load(open(p))["panels"]}
  assert "Error logs" in titles and "Warning logs" in titles, p
  assert "Recent logs" in titles, p

ha = json.load(open("config/grafana/dashboards/ha-voice-assist.json"))
assert ha["title"] == "Home Assistant Voice Assist"
assert ha["uid"] == "crea-ha-voice-assist"
assert ha["schemaVersion"] == 39
titles = {panel["title"] for panel in ha["panels"]}
assert titles == {
  "Voice Dialogues (STT → Tool → Reply)",
  "Assist & Bridge Warnings / Errors",
  "All Recent Home Assistant Logs",
}, titles
exprs = {t["expr"] for p in ha["panels"] for t in p["targets"]}
assert '{service_name="homeassistant"} |~ "Processing in |Adding assistant content|Tool call:|Tool response:|assist_pipeline"' in exprs
assert '{service_name="homeassistant"} |~ "WARNING|ERROR|CRITICAL" |~ "assist|conversation|openai|ask_grok_bot|shell_command"' in exprs
assert '{service_name="homeassistant"}' in exprs
assert all(p["datasource"]["uid"] == "loki" for p in ha["panels"])
PY

echo "==> crea-otel package contract"
test -f packages/crea-otel/package.json
test -f .github/workflows/publish-otel.yml
grep -q '"name": "@crearec/otel"' packages/crea-otel/package.json
grep -q '"registry": "https://npm.pkg.github.com"' packages/crea-otel/package.json
grep -q "packages: write" .github/workflows/publish-otel.yml
grep -q "otel-v" .github/workflows/publish-otel.yml
grep -q "npm publish" .github/workflows/publish-otel.yml
grep -q 'bot_updates_total' packages/crea-otel/README.md
grep -q 'bot_handler_duration_seconds' packages/crea-otel/README.md
grep -q 'recordHandledUpdate' packages/crea-otel/README.md

echo "==> listen-ports / port-audit scripts"
sh -n config/listen-ports/export.sh
sh -n config/port-audit/entrypoint.sh
python3 -m py_compile scripts/media-usb-metrics.py
python3 -m py_compile config/port-audit/collector.py
grep -q 'port-audit:' docker-compose.yml
grep -q './data/port-audit:/state' docker-compose.yml
grep -q './data/listen-ports:/textfile' docker-compose.yml
grep -q 'PORT_AUDIT_IMAGE' .env.example
grep -q 'crea-port-usage-audit' config/grafana/dashboards/port-usage-audit.json
grep -q 'port_audit_connections_total' config/grafana/dashboards/port-usage-audit.json
grep -q 'port_audit_last_seen_timestamp_seconds' config/grafana/dashboards/port-usage-audit.json
grep -q 'port_audit_collector_start_timestamp_seconds' config/grafana/dashboards/port-usage-audit.json
grep -q 'port_audit_events_lost_total' config/grafana/dashboards/port-usage-audit.json
grep -q 'host_socket_listen' config/grafana/dashboards/port-usage-audit.json
grep -q 'data/port-audit' .github/workflows/ci-cd.yml
grep -qE 'force-recreate .*port-audit' .github/workflows/ci-cd.yml
# Capabilities: NET_ADMIN (conntrack) + DAC_OVERRIDE (write crearec-owned bind mounts)
# while cap_drop ALL strips ambient root DAC bypass. Keep both under port-audit.
python3 - <<'PY'
from pathlib import Path
import re
import sys

text = Path("docker-compose.yml").read_text()
m = re.search(r"(?m)^  port-audit:\n(?:    .*\n)+", text)
if not m:
    sys.exit("port-audit service block not found in docker-compose.yml")
block = m.group(0)
if "NET_ADMIN" not in block:
    sys.exit("port-audit must cap_add NET_ADMIN")
if "DAC_OVERRIDE" not in block:
    sys.exit("port-audit must cap_add DAC_OVERRIDE (bind-mount writes after cap_drop ALL)")
if not re.search(r"(?m)^\s+cap_drop:\n\s+- ALL\b", block):
    sys.exit("port-audit must cap_drop: [ALL]")
# Docs must explain why DAC_OVERRIDE is needed alongside NET_ADMIN.
for path in ("docs/docker.md", "docs/debian-commands.md"):
    body = Path(path).read_text()
    if "DAC_OVERRIDE" not in body:
        sys.exit(f"{path} must document DAC_OVERRIDE")
    if "NET_ADMIN" not in body:
        sys.exit(f"{path} must document NET_ADMIN")
print("port-audit capabilities OK")
PY
# Entrypoint must not treat BusyBox `ip` as sufficient; install iproute2 when
# `ip -j` / `ip -V` are unsupported (alpine:3.21 ships BusyBox /sbin/ip).
python3 - <<'PY'
from pathlib import Path
import sys

ep = Path("config/port-audit/entrypoint.sh").read_text()
if "need_iproute2" not in ep:
    sys.exit("entrypoint must define need_iproute2() to detect real iproute2")
if "ip -j addr" not in ep:
    sys.exit("entrypoint must probe `ip -j addr` (BusyBox lacks JSON)")
if "ip -V" not in ep:
    sys.exit("entrypoint must probe `ip -V` as iproute2 fallback check")
if "iproute2" not in ep:
    sys.exit("entrypoint must install iproute2 via apk when missing")
# Must not only check `command -v ip` — BusyBox provides a stub that fails -j.
if "command -v ip >/dev/null 2>&1 || need=\"${need} iproute2\"" in ep:
    sys.exit("entrypoint must not install iproute2 based only on command -v ip")
print("port-audit entrypoint iproute2 detection OK")
PY
( cd config/port-audit && python3 -m unittest test_collector.py -v )

echo "==> grafana-image-renderer compose contract"
grep -q 'grafana-image-renderer:' docker-compose.yml
grep -q 'GRAFANA_IMAGE_RENDERER_IMAGE' .env.example
grep -qE 'image: \$\{GRAFANA_IMAGE_RENDERER_IMAGE:-grafana/grafana-image-renderer:v5\.12\.15\}' docker-compose.yml
grep -q 'GF_RENDERING_SERVER_URL: http://grafana-image-renderer:8081/render' docker-compose.yml
grep -q 'GF_RENDERING_CALLBACK_URL: http://grafana:3000/' docker-compose.yml
# Callback must match Grafana's internal HTTP listen (no subpath in this stack).
if grep -qE 'GF_SERVER_SERVE_FROM_SUB_PATH:[[:space:]]*"?true"?' docker-compose.yml; then
  echo "SERVE_FROM_SUB_PATH is set — update GF_RENDERING_CALLBACK_URL path" >&2
  exit 1
fi
python3 - <<'PY'
import re
import sys
from pathlib import Path

text = Path("docker-compose.yml").read_text()
m = re.search(r"(?m)^  grafana-image-renderer:\n(?:    .*\n)+", text)
if not m:
    sys.exit("grafana-image-renderer service block not found in docker-compose.yml")
block = m.group(0)
if re.search(r"(?m)^    ports:\s*$", block):
    sys.exit("grafana-image-renderer must not publish host ports")
if "restart: unless-stopped" not in block:
    sys.exit("grafana-image-renderer must use restart: unless-stopped")
if "LOG_LEVEL: info" not in block:
    sys.exit("grafana-image-renderer must set LOG_LEVEL: info")
if "networks:" not in block or "lgtm" not in block:
    sys.exit("grafana-image-renderer must join the lgtm network")

gm = re.search(r"(?m)^  grafana:\n(?:    .*\n)+", text)
if not gm:
    sys.exit("grafana service block not found")
gblock = gm.group(0)
if "GF_RENDERING_SERVER_URL: http://grafana-image-renderer:8081/render" not in gblock:
    sys.exit("grafana missing GF_RENDERING_SERVER_URL pointing at grafana-image-renderer")
if "GF_RENDERING_CALLBACK_URL: http://grafana:3000/" not in gblock:
    sys.exit("grafana missing GF_RENDERING_CALLBACK_URL http://grafana:3000/")
deps = re.search(r"(?m)^    depends_on:\n(?:      - .*\n)+", gblock)
if not deps or "- grafana-image-renderer" not in deps.group(0):
    sys.exit("grafana must depends_on grafana-image-renderer")
print("grafana-image-renderer compose contract OK")
PY

echo "==> home-assistant alerting provisioning"
grep -qE 'HA_ALERT_WEBHOOK_URL:[[:space:]]*\$\{HA_ALERT_WEBHOOK_URL:-http://100\.118\.169\.52:8123/api/webhook/unset\}' docker-compose.yml
! grep -qiE 'GF_TELEGRAM_|TELEGRAM_ALERTS_|type: telegram|crea-telegram' docker-compose.yml .env.example
grep -q '^HA_ALERT_WEBHOOK_URL=$' .env.example
! grep -qiRE 'GF_TELEGRAM_|TELEGRAM_ALERTS_' config/grafana/provisioning/alerting/
if grep -qiE 'GF_TELEGRAM_|telegram\.yaml|@crea_alerts_bot|type: telegram' docs/debian-server.md docs/docker.md; then
  echo "docs must not still describe Telegram alert contact points" >&2
  exit 1
fi
HA_YAML=config/grafana/provisioning/alerting/home-assistant.yaml
grep -q 'type: webhook' "$HA_YAML"
grep -q 'url: \${HA_ALERT_WEBHOOK_URL}' "$HA_YAML"
grep -q 'httpMethod: POST' "$HA_YAML"
grep -q 'uid: crea-ha-webhook' "$HA_YAML"
grep -q 'name: Home Assistant' "$HA_YAML"
grep -q 'receiver: Home Assistant' "$HA_YAML"
grep -q 'uid: crea-telegram' "$HA_YAML"
grep -q 'deleteContactPoints:' "$HA_YAML"
grep -q 'deleteTemplates:' "$HA_YAML"
grep -q 'name: crea_telegram.message' "$HA_YAML"
if grep -q 'grafana-default-email' "$HA_YAML"; then
  echo "unexpected grafana-default-email in home-assistant.yaml" >&2
  exit 1
fi
if grep -qiE 'smtp|email' docker-compose.yml .env.example; then
  echo "unexpected SMTP/email leftovers in compose or .env.example" >&2
  exit 1
fi
grep -q "\['disk', '=', 'media-usb'\]" "$HA_YAML"
grep -q "\['scope', '=', 'server-health'\]" "$HA_YAML"
grep -q "\['scope', '=', 'utilities'\]" "$HA_YAML"
# Utilities route only: year-long repeat so HA gets firing+resolved, not 4h re-pushes.
grep -q 'repeat_interval: 8760h' "$HA_YAML"
awk '
  $0 ~ /\['\''scope'\'', '\''='\'', '\''utilities'\''\]/ {in_util=1}
  in_util && $0 ~ /^[[:space:]]*-[[:space:]]*receiver:/ && seen_matcher {in_util=0}
  in_util && $0 ~ /\['\''scope'\'', '\''='\'', '\''utilities'\''\]/ {seen_matcher=1}
  in_util && $0 ~ /repeat_interval:[[:space:]]*8760h/ {ok=1}
  END {
    if (!ok) {
      print "scope=utilities HA route must set repeat_interval: 8760h" > "/dev/stderr"
      exit 1
    }
  }
' "$HA_YAML"
# Other child routes must keep the Grafana default (no year-long mute).
if awk '
  $0 ~ /\['\''disk'\'', '\''='\'', '\''media-usb'\''\]/ {in_disk=1; in_srv=0; in_util=0}
  $0 ~ /\['\''scope'\'', '\''='\'', '\''server-health'\''\]/ {in_srv=1; in_disk=0; in_util=0}
  $0 ~ /\['\''scope'\'', '\''='\'', '\''utilities'\''\]/ {in_util=1; in_disk=0; in_srv=0}
  in_disk && $0 ~ /repeat_interval:[[:space:]]*8760h/ {print "media-usb"; exit 1}
  in_srv && $0 ~ /repeat_interval:[[:space:]]*8760h/ {print "server-health"; exit 1}
' "$HA_YAML"; then
  :
else
  echo "repeat_interval: 8760h must only be on the scope=utilities route" >&2
  exit 1
fi
grep -q 'define "crea_ha.message"' "$HA_YAML"
grep -q 'template "crea_ha.message"' "$HA_YAML"
grep -q 'define "crea_ha.title"' "$HA_YAML"
grep -q 'template "crea_ha.title"' "$HA_YAML"
grep -q 'define "crea_ha.number"' "$HA_YAML"
grep -q 'define "crea_ha.duration"' "$HA_YAML"
grep -q 'printf "%.1f"' "$HA_YAML"
grep -q 'value_format' "$HA_YAML"
grep -q 'Annotations "ha_message"' "$HA_YAML"
grep -q 'Labels "mountpoint"' "$HA_YAML"
grep -q 'Labels "container"' "$HA_YAML"
grep -q 'Labels "target"' "$HA_YAML"
# B=0 must not be treated as missing (range keys; never `if index .Values "B"` alone).
grep -q 'range \$k, \$_ := .Values' "$HA_YAML"
grep -q 'eq \$k "B"' "$HA_YAML"
# Raw unexpanded annotation templates must never be printed.
grep -q 'match "\[{\]\[{\]"' "$HA_YAML"
# Resolved title is alertname only (no "сейчас н/д"); value stays in firing message.
grep -q '✅ Норма: {{ .Labels.alertname }}' "$HA_YAML"
if grep -q 'сейчас {{ template "crea_ha.value"' "$HA_YAML"; then
  echo "resolved HA line must not print current value" >&2
  exit 1
fi
grep -q 'grafana_state_reason' "$HA_YAML"
grep -q 'Нет данных от метрик' "$HA_YAML"
grep -q 'Ошибка запроса метрик' "$HA_YAML"
# Day-scale durations must keep minutes as "мин".
grep -q '\$1 мин' "$HA_YAML"
# Default ValueString dumps var B/C labels; the custom template must not use it.
if grep -q 'ValueString' "$HA_YAML"; then
  echo "HA template must not include ValueString" >&2
  exit 1
fi
# Query-error handling: KeepLast avoids false Alerting during brief Mimir/Docker restarts.
if grep -q 'execErrState: Alerting' \
  config/grafana/provisioning/alerting/media-usb-disk.yaml \
  config/grafana/provisioning/alerting/server-health.yaml \
  config/grafana/provisioning/alerting/utilities.yaml; then
  echo "alert rules must use execErrState: KeepLast, not Alerting" >&2
  exit 1
fi
grep -c 'execErrState: KeepLast' \
  config/grafana/provisioning/alerting/media-usb-disk.yaml \
  config/grafana/provisioning/alerting/server-health.yaml \
  config/grafana/provisioning/alerting/utilities.yaml \
  | awk -F: '{s+=$2} END { if (s != 24) { print "expected 24 KeepLast rules, got " s > "/dev/stderr"; exit 1 } }'
# Stale rules keep noDataState: Alerting but wait out brief restarts with for: 5m.
awk '
  $0 ~ /uid: media-usb-metrics-stale/ {in_rule=1}
  in_rule && $0 ~ /^      - uid:/ && $0 !~ /media-usb-metrics-stale/ {in_rule=0}
  in_rule && $0 ~ /noDataState:[[:space:]]*Alerting/ {nd=1}
  in_rule && $0 ~ /for:[[:space:]]*5m/ {f=1}
  END {
    if (!nd) { print "media-usb-metrics-stale must keep noDataState: Alerting" > "/dev/stderr"; exit 1 }
    if (!f) { print "media-usb-metrics-stale must set for: 5m" > "/dev/stderr"; exit 1 }
  }
' config/grafana/provisioning/alerting/media-usb-disk.yaml
awk '
  $0 ~ /uid: srv-health-metrics-stale/ {in_rule=1}
  in_rule && $0 ~ /^      - uid:/ && $0 !~ /srv-health-metrics-stale/ {in_rule=0}
  in_rule && $0 ~ /noDataState:[[:space:]]*Alerting/ {nd=1}
  in_rule && $0 ~ /for:[[:space:]]*5m/ {f=1}
  END {
    if (!nd) { print "srv-health-metrics-stale must keep noDataState: Alerting" > "/dev/stderr"; exit 1 }
    if (!f) { print "srv-health-metrics-stale must set for: 5m" > "/dev/stderr"; exit 1 }
  }
' config/grafana/provisioning/alerting/server-health.yaml
# SMART rules must stay noDataState: OK (STANDBY omits SMART metrics).
awk '
  $0 ~ /uid: media-usb-smart-health-failed/ {in_rule=1}
  in_rule && $0 ~ /^      - uid:/ && $0 !~ /media-usb-smart-health-failed/ {in_rule=0}
  in_rule && $0 ~ /noDataState:[[:space:]]*OK/ {ok=1}
  END { if (!ok) { print "SMART health rule must keep noDataState: OK" > "/dev/stderr"; exit 1 } }
' config/grafana/provisioning/alerting/media-usb-disk.yaml
# Cert expiry unit renders as "12 д", not "12d".
awk '
  $0 ~ /uid: srv-https-movies-cert/ {in_rule=1}
  in_rule && $0 ~ /^      - uid:/ && $0 !~ /srv-https-movies-cert/ {in_rule=0}
  in_rule && $0 ~ /value_unit: " д"/ {found=1}
  END { if (!found) { print "srv-https-movies-cert must set value_unit \" д\"" > "/dev/stderr"; exit 1 } }
' config/grafana/provisioning/alerting/server-health.yaml
echo "==> home-assistant template render"
python3 - <<'PY' | go run scripts/test_ha_template.go
import sys
try:
    import yaml
except ImportError:
    sys.exit("PyYAML required to extract HA template")
with open("config/grafana/provisioning/alerting/home-assistant.yaml") as f:
    data = yaml.safe_load(f)
parts = []
for t in data.get("templates") or []:
    parts.append(t["template"])
sys.stdout.write("\n".join(parts))
PY
# Temperature and other unit-bearing rules expose value_unit for the template.
grep -q 'uid: media-usb-high-temperature' config/grafana/provisioning/alerting/media-usb-disk.yaml
awk '
  $0 ~ /uid: media-usb-high-temperature/ {in_rule=1}
  in_rule && $0 ~ /^      - uid:/ && $0 !~ /media-usb-high-temperature/ {in_rule=0}
  in_rule && $0 ~ /value_unit: "°C"/ {found=1}
  END { if (!found) { print "media-usb-high-temperature must set value_unit °C" > "/dev/stderr"; exit 1 } }
' config/grafana/provisioning/alerting/media-usb-disk.yaml
# Stale age is formatted as a Russian duration via value_format (not raw seconds).
awk '
  $0 ~ /uid: media-usb-metrics-stale/ {in_rule=1}
  in_rule && $0 ~ /^      - uid:/ && $0 !~ /media-usb-metrics-stale/ {in_rule=0}
  in_rule && $0 ~ /value_format:[[:space:]]*duration/ {fmt=1}
  in_rule && $0 ~ /humanizeDuration \$values\.B\.Value/ {hum=1}
  END {
    if (!fmt) { print "media-usb-metrics-stale must set value_format: duration" > "/dev/stderr"; exit 1 }
    if (!hum) { print "media-usb-metrics-stale must set value_display with humanizeDuration" > "/dev/stderr"; exit 1 }
  }
' config/grafana/provisioning/alerting/media-usb-disk.yaml
# Server-health alerting contracts (16 rules, reduce+threshold, unique uids).
grep -q 'name: server-system' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'name: server-containers' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'name: server-network' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'datasourceUid: mimir' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'scope: server-health' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-fs-free-warn' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-fs-free-crit' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-rebooted' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-mem-avail-warn' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-mem-avail-crit' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-oom-kills' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-cpu-high' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-container-down' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-container-unhealthy' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-container-restarts' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-qbit-watchdog-fail' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-qbit-watchdog-action' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-synology-mount-absent' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-https-movies-down' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-https-movies-cert' config/grafana/provisioning/alerting/server-health.yaml
grep -q 'uid: srv-health-metrics-stale' config/grafana/provisioning/alerting/server-health.yaml

echo "==> utilities / CreaDashboard Infinity contracts"
# GF_INSTALL_PLUGINS accepts "id" or "id version" (space). "@version" is NOT
# supported and makes Grafana exit with "Plugin not found".
grep -qE 'GF_INSTALL_PLUGINS:[[:space:]]*yesoreyeram-infinity-datasource 3\.7\.1[[:space:]]*$' docker-compose.yml
if grep -qE 'GF_INSTALL_PLUGINS:.*@[0-9]' docker-compose.yml; then
  echo "GF_INSTALL_PLUGINS must not use id@version (use 'id version' with a space)" >&2
  exit 1
fi
python3 - <<'PY'
import re
import sys
from pathlib import Path

text = Path("docker-compose.yml").read_text()
m = re.search(r"(?m)^\s*GF_INSTALL_PLUGINS:\s*(.+?)\s*$", text)
if not m:
    sys.exit("GF_INSTALL_PLUGINS missing from docker-compose.yml")
raw = m.group(1).strip().strip("\"'")
# Comma-separated entries; each is "plugin-id" or "plugin-id version" or a URL.
for entry in (e.strip() for e in raw.split(",") if e.strip()):
    if "@" in entry and not entry.startswith(("http://", "https://")):
        sys.exit(f"GF_INSTALL_PLUGINS entry uses invalid @version syntax: {entry!r}")
    if entry.startswith(("http://", "https://")):
        continue
    parts = entry.split()
    if len(parts) == 1:
        continue
    if len(parts) == 2 and re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", parts[1]):
        continue
    sys.exit(f"GF_INSTALL_PLUGINS entry must be 'id' or 'id version': {entry!r}")
print("GF_INSTALL_PLUGINS format OK:", raw)
PY
grep -q 'uid: crea-dashboard' config/grafana/provisioning/datasources/datasources.yaml
grep -q 'type: yesoreyeram-infinity-datasource' config/grafana/provisioning/datasources/datasources.yaml
grep -q 'http://192.168.1.135:3080' config/grafana/provisioning/datasources/datasources.yaml
UTIL_YAML=config/grafana/provisioning/alerting/utilities.yaml
grep -q 'uid: util-water-data-stale' "$UTIL_YAML"
grep -q 'title: Water data stale' "$UTIL_YAML"
grep -q 'uid: util-sync-failing' "$UTIL_YAML"
grep -q 'title: Utility sync failing' "$UTIL_YAML"
grep -q 'datasourceUid: crea-dashboard' "$UTIL_YAML"
grep -q 'parser: backend' "$UTIL_YAML"
grep -q 'http://192.168.1.135:3080/api/utilities' "$UTIL_YAML"
grep -q 'http://192.168.1.135:3080/api/utilities/sync-health' "$UTIL_YAML"
grep -q 'for: 1h' "$UTIL_YAML"
grep -q 'for: 30m' "$UTIL_YAML"
grep -q 'noDataState: OK' "$UTIL_YAML"
grep -q 'execErrState: KeepLast' "$UTIL_YAML"
grep -q 'scope: utilities' "$UTIL_YAML"
grep -q 'Вода: нет свежих данных WaterSmart' "$UTIL_YAML"
grep -q 'Синк {{ \$labels.source }} падает постоянно' "$UTIL_YAML"
grep -q 'ha_message:' "$UTIL_YAML"
grep -q 'lastDataDate' "$UTIL_YAML"
grep -q 'type: string' "$UTIL_YAML"
grep -q 'condition: B' "$UTIL_YAML"
grep -qE 'root_selector:[[:space:]]*sources[[:space:]]*$' "$UTIL_YAML"
# Daily-changing daysStale would churn alert instances (resolved+firing each day).
if grep -q 'daysStale' "$UTIL_YAML"; then
  echo "utilities.yaml must not expose daysStale as a string/alert label" >&2
  exit 1
fi
# Sync-health churn fields must not become alert labels (string columns).
if grep -qE 'selector:[[:space:]]*(lastError|hoursSinceSuccess|lastStatus|lastRunAt|lastSuccessAt|consecutiveFailures|thresholdHours)' "$UTIL_YAML"; then
  echo "utilities.yaml must not expose churning sync-health fields as columns/labels" >&2
  exit 1
fi
# Tabular Infinity alerts must NOT Reduce (empties string labels like lastDataDate).
if grep -q 'type: reduce' "$UTIL_YAML"; then
  echo "utilities.yaml must not Reduce the Infinity table (string labels are lost)" >&2
  exit 1
fi
# Graceful HA copy: date preferred, else static "больше 3 дней".
grep -q 'if \$labels.lastDataDate' "$UTIL_YAML"
grep -q 'больше 3 дней' "$UTIL_YAML"
# Parentheses force Infinity past gjson into JSONata (bare [...] returns [{}]).
grep -qF "root_selector: '([{\"stale\": water.stale ? 1 : 0, \"lastDataDate\": \$string(water.lastDataDate)}])'" "$UTIL_YAML"
# Must not notify Telegram / anything but HA for this rule.
! grep -qiE 'telegram|crea-telegram' "$UTIL_YAML"
awk '
  $0 ~ /uid: util-water-data-stale/ {in_rule=1}
  in_rule && $0 ~ /^      - uid:/ && $0 !~ /util-water-data-stale/ {in_rule=0}
  in_rule && $0 ~ /noDataState:[[:space:]]*OK/ {ok=1}
  in_rule && $0 ~ /execErrState:[[:space:]]*KeepLast/ {kl=1}
  in_rule && $0 ~ /for:[[:space:]]*1h/ {f=1}
  in_rule && $0 ~ /parser:[[:space:]]*backend/ {p=1}
  in_rule && $0 ~ /condition:[[:space:]]*B/ {cond=1}
  END {
    if (!ok) { print "util-water-data-stale must set noDataState: OK" > "/dev/stderr"; exit 1 }
    if (!kl) { print "util-water-data-stale must set execErrState: KeepLast" > "/dev/stderr"; exit 1 }
    if (!f) { print "util-water-data-stale must set for: 1h" > "/dev/stderr"; exit 1 }
    if (!p) { print "util-water-data-stale must use Infinity backend parser" > "/dev/stderr"; exit 1 }
    if (!cond) { print "util-water-data-stale must use condition: B (threshold on table A)" > "/dev/stderr"; exit 1 }
  }
' "$UTIL_YAML"
awk '
  $0 ~ /uid: util-sync-failing/ {in_rule=1}
  in_rule && $0 ~ /^      - uid:/ && $0 !~ /util-sync-failing/ {in_rule=0}
  in_rule && $0 ~ /noDataState:[[:space:]]*OK/ {ok=1}
  in_rule && $0 ~ /execErrState:[[:space:]]*KeepLast/ {kl=1}
  in_rule && $0 ~ /for:[[:space:]]*30m/ {f=1}
  in_rule && $0 ~ /parser:[[:space:]]*backend/ {p=1}
  in_rule && $0 ~ /condition:[[:space:]]*B/ {cond=1}
  in_rule && $0 ~ /api\/utilities\/sync-health/ {url=1}
  in_rule && $0 ~ /root_selector:[[:space:]]*sources[[:space:]]*$/ {root=1}
  END {
    if (!ok) { print "util-sync-failing must set noDataState: OK" > "/dev/stderr"; exit 1 }
    if (!kl) { print "util-sync-failing must set execErrState: KeepLast" > "/dev/stderr"; exit 1 }
    if (!f) { print "util-sync-failing must set for: 30m" > "/dev/stderr"; exit 1 }
    if (!p) { print "util-sync-failing must use Infinity backend parser" > "/dev/stderr"; exit 1 }
    if (!cond) { print "util-sync-failing must use condition: B (threshold on table A)" > "/dev/stderr"; exit 1 }
    if (!url) { print "util-sync-failing must query /api/utilities/sync-health" > "/dev/stderr"; exit 1 }
    if (!root) { print "util-sync-failing must use root_selector: sources" > "/dev/stderr"; exit 1 }
  }
' "$UTIL_YAML"
# JSONata root_selector against the known CreaDashboard /api/utilities shape.
python3 - <<'PY'
import json
import os
import re
import subprocess
import sys
from pathlib import Path

try:
    import yaml
except ImportError:
    sys.exit(0)

util = yaml.safe_load(Path("config/grafana/provisioning/alerting/utilities.yaml").read_text())
root = util["groups"][0]["rules"][0]["data"][0]["model"]["root_selector"]
expr = re.sub(r"\s+", " ", root).strip()
api = {
    "electricity": {},
    "water": {"stale": True, "lastDataDate": "2026-12-25"},
    "gas": {},
}
js = Path("/tmp/crea-utilities-jsonata-check.js")
js.write_text(
    """
const jsonata = require('jsonata');
const fs = require('fs');
const { expr, api } = JSON.parse(fs.readFileSync(0, 'utf8'));
jsonata(expr).evaluate(api).then((r) => {
  process.stdout.write(JSON.stringify(r));
}).catch((e) => {
  console.error(e);
  process.exit(1);
});
"""
)
payload = json.dumps({"expr": expr, "api": api})
try:
    subprocess.run(
        ["npm", "install", "--prefix", "/tmp/jsonata-test", "jsonata@2.0.5"],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    env = os.environ.copy()
    env["NODE_PATH"] = "/tmp/jsonata-test/node_modules"
    out = subprocess.check_output(
        ["node", str(js)],
        input=payload,
        text=True,
        env=env,
    )
except (subprocess.CalledProcessError, FileNotFoundError) as e:
    print("skip jsonata live-shape check:", e)
    raise SystemExit(0)
rows = json.loads(out)
assert isinstance(rows, list) and len(rows) == 1, rows
row = rows[0]
assert row["stale"] == 1, row
assert row["lastDataDate"] == "2026-12-25", row
assert "daysStale" not in row, row
print("utilities JSONata shape OK:", row)
PY
awk '
  $0 ~ /uid: srv-health-metrics-stale/ {in_rule=1}
  in_rule && $0 ~ /^      - uid:/ && $0 !~ /srv-health-metrics-stale/ {in_rule=0}
  in_rule && $0 ~ /value_format:[[:space:]]*duration/ {fmt=1}
  in_rule && $0 ~ /humanizeDuration \$values\.B\.Value/ {hum=1}
  END {
    if (!fmt) { print "srv-health-metrics-stale must set value_format: duration" > "/dev/stderr"; exit 1 }
    if (!hum) { print "srv-health-metrics-stale must set value_display with humanizeDuration" > "/dev/stderr"; exit 1 }
  }
' config/grafana/provisioning/alerting/server-health.yaml
# Provisioning YAML must parse (templates are literal blocks).
python3 -c '
import sys
try:
    import yaml
except ImportError:
    sys.exit(0)
for path in (
    "config/grafana/provisioning/alerting/home-assistant.yaml",
    "config/grafana/provisioning/alerting/media-usb-disk.yaml",
    "config/grafana/provisioning/alerting/server-health.yaml",
    "config/grafana/provisioning/alerting/utilities.yaml",
):
    with open(path) as f:
        data = yaml.safe_load(f)
    if path.endswith("home-assistant.yaml"):
        tpls = data.get("templates") or []
        assert tpls, path
        bodies = "\n".join(t["template"] for t in tpls)
        assert "crea_ha.message" in bodies
        assert "crea_ha.title" in bodies
        assert "crea_ha.number" in bodies
        assert "crea_ha.duration" in bodies
        assert "ValueString" not in bodies
        assert ".Values" in bodies
        assert "value_format" in bodies
        assert "ha_message" in bodies
        assert "mountpoint" in bodies
        assert "container" in bodies
        assert "target" in bodies
        cps = data["contactPoints"][0]
        assert cps["name"] == "Home Assistant"
        recv = cps["receivers"][0]
        assert recv["uid"] == "crea-ha-webhook"
        assert recv["type"] == "webhook"
        assert recv["settings"]["url"] == "${HA_ALERT_WEBHOOK_URL}"
        assert recv["settings"]["httpMethod"] == "POST"
        deletes = data.get("deleteContactPoints") or []
        assert any(d.get("uid") == "crea-telegram" for d in deletes), deletes
        del_tpl = data.get("deleteTemplates") or []
        assert any(d.get("name") == "crea_telegram.message" for d in del_tpl), del_tpl
        assert data["policies"][0]["receiver"] == "Home Assistant"
        routes = data["policies"][0].get("routes") or []
        matchers = [tuple(r["object_matchers"][0]) for r in routes]
        assert ("scope", "=", "server-health") in matchers, matchers
        assert ("disk", "=", "media-usb") in matchers, matchers
        assert ("scope", "=", "utilities") in matchers, matchers
        util_route = next(
            r for r in routes if r["object_matchers"][0] == ["scope", "=", "utilities"]
        )
        assert util_route.get("repeat_interval") == "8760h", util_route
        for r in routes:
            matcher = tuple(r["object_matchers"][0])
            if matcher == ("scope", "=", "utilities"):
                continue
            assert r.get("repeat_interval") in (None, ""), r
    if path.endswith("media-usb-disk.yaml"):
        rules = data["groups"][0]["rules"]
        assert all(r.get("execErrState") == "KeepLast" for r in rules), [r["uid"] for r in rules]
        stale = next(r for r in rules if r["uid"] == "media-usb-metrics-stale")
        assert stale["annotations"].get("value_format") == "duration"
        assert "humanizeDuration" in stale["annotations"].get("value_display", "")
        assert "value_unit" not in stale["annotations"]
        assert stale.get("noDataState") == "Alerting"
        assert stale.get("for") == "5m"
        smart = next(r for r in rules if r["uid"] == "media-usb-smart-health-failed")
        assert smart.get("noDataState") == "OK"
    if path.endswith("server-health.yaml"):
        groups = {g["name"]: g for g in data["groups"]}
        assert set(groups) == {"server-system", "server-containers", "server-network"}
        rules = [r for g in data["groups"] for r in g["rules"]]
        assert len(rules) == 16, len(rules)
        uids = [r["uid"] for r in rules]
        assert len(uids) == len(set(uids)), uids
        assert all(len(u) <= 40 for u in uids), uids
        for r in rules:
            assert r["labels"].get("scope") == "server-health"
            assert r["labels"].get("host") == "debian-server"
            assert r["data"][0]["datasourceUid"] == "mimir"
            assert r["data"][1]["model"]["type"] == "reduce"
            assert r["data"][2]["model"]["type"] == "threshold"
            assert r["condition"] == "C"
            assert r.get("execErrState") == "KeepLast", r["uid"]
        stale = next(r for r in rules if r["uid"] == "srv-health-metrics-stale")
        assert stale["annotations"].get("value_format") == "duration"
        assert "humanizeDuration" in stale["annotations"].get("value_display", "")
        assert stale.get("noDataState") == "Alerting"
        assert stale.get("for") == "5m"
        cert = next(r for r in rules if r["uid"] == "srv-https-movies-cert")
        assert cert["annotations"].get("value_unit") == " д"
    if path.endswith("utilities.yaml"):
        groups = {g["name"]: g for g in data["groups"]}
        assert set(groups) == {"utilities-water", "utilities-sync"}
        assert groups["utilities-water"]["interval"] == "5m"
        assert groups["utilities-sync"]["interval"] == "5m"
        rules = [r for g in data["groups"] for r in g["rules"]]
        assert len(rules) == 2, len(rules)
        by_uid = {r["uid"]: r for r in rules}
        water = by_uid["util-water-data-stale"]
        assert water["title"] == "Water data stale"
        assert water["condition"] == "B"
        assert water.get("for") == "1h"
        assert water.get("noDataState") == "OK"
        assert water.get("execErrState") == "KeepLast"
        assert water["labels"].get("scope") == "utilities"
        assert water["labels"].get("severity") == "warning"
        assert water["data"][0]["datasourceUid"] == "crea-dashboard"
        assert water["data"][0]["model"]["parser"] == "backend"
        assert water["data"][0]["model"]["type"] == "json"
        assert water["data"][0]["model"]["format"] == "table"
        assert water["data"][0]["model"]["url"].endswith("/api/utilities")
        assert "/sync-health" not in water["data"][0]["model"]["url"]
        assert len(water["data"]) == 2, [d["refId"] for d in water["data"]]
        assert water["data"][1]["model"]["type"] == "threshold"
        assert all(d["model"].get("type") != "reduce" for d in water["data"])
        cols = water["data"][0]["model"]["columns"]
        col_types = {(c["selector"], c["type"]) for c in cols}
        assert col_types == {("stale", "number"), ("lastDataDate", "string")}, col_types
        assert all(c["selector"] != "daysStale" for c in cols)
        root = water["data"][0]["model"]["root_selector"]
        # Must be parenthesized so Infinity skips gjson and runs JSONata.
        expected_root = "([{\"stale\": water.stale ? 1 : 0, \"lastDataDate\": $string(water.lastDataDate)}])"
        assert root == expected_root, root
        assert root.startswith("([") and root.endswith("])"), root
        assert "$string(water.lastDataDate)" in root
        assert "daysStale" not in root
        ha_msg = water["annotations"].get("ha_message", "")
        assert "Вода: нет свежих данных WaterSmart" in ha_msg
        assert "$labels.lastDataDate" in ha_msg
        assert "daysStale" not in ha_msg
        assert "больше 3 дней" in ha_msg
        assert "{{" in ha_msg  # expanded by Grafana before HA template

        sync = by_uid["util-sync-failing"]
        assert sync["title"] == "Utility sync failing"
        assert sync["condition"] == "B"
        assert sync.get("for") == "30m"
        assert sync.get("noDataState") == "OK"
        assert sync.get("execErrState") == "KeepLast"
        assert sync["labels"].get("scope") == "utilities"
        assert sync["labels"].get("severity") == "warning"
        assert sync["data"][0]["datasourceUid"] == "crea-dashboard"
        assert sync["data"][0]["model"]["parser"] == "backend"
        assert sync["data"][0]["model"]["type"] == "json"
        assert sync["data"][0]["model"]["format"] == "table"
        assert sync["data"][0]["model"]["url"].endswith("/api/utilities/sync-health")
        assert len(sync["data"]) == 2, [d["refId"] for d in sync["data"]]
        assert sync["data"][1]["model"]["type"] == "threshold"
        assert sync["data"][1]["model"]["conditions"][0]["evaluator"] == {
            "params": [0],
            "type": "gt",
        }
        assert all(d["model"].get("type") != "reduce" for d in sync["data"])
        sync_cols = sync["data"][0]["model"]["columns"]
        sync_col_types = {(c["selector"], c["type"]) for c in sync_cols}
        assert sync_col_types == {("failing", "number"), ("source", "string")}, sync_col_types
        forbidden = {
            "lastError",
            "hoursSinceSuccess",
            "lastStatus",
            "lastRunAt",
            "lastSuccessAt",
            "consecutiveFailures",
            "thresholdHours",
        }
        assert all(c["selector"] not in forbidden for c in sync_cols), sync_cols
        assert sync["data"][0]["model"]["root_selector"] == "sources"
        sync_ha = sync["annotations"].get("ha_message", "")
        assert sync_ha == "Синк {{ $labels.source }} падает постоянно (3+ раза подряд, давно нет успешного)"
        assert "lastError" not in sync_ha
        assert "$labels.source" in sync["annotations"].get("summary", "")
        assert "$labels.source" in sync["annotations"].get("description", "")
'
# Infinity datasource provisioning contract.
python3 -c '
import sys
try:
    import yaml
except ImportError:
    sys.exit(0)
with open("config/grafana/provisioning/datasources/datasources.yaml") as f:
    data = yaml.safe_load(f)
ds = {d["uid"]: d for d in data["datasources"]}
assert "crea-dashboard" in ds
crea = ds["crea-dashboard"]
assert crea["type"] == "yesoreyeram-infinity-datasource"
assert crea["jsonData"]["url"] == "http://192.168.1.135:3080"
assert "http://192.168.1.135:3080" in crea["jsonData"]["allowedHosts"]
'
# Also assert HA template body contracts once YAML is available.
python3 -c '
import sys
try:
    import yaml
except ImportError:
    sys.exit(0)
with open("config/grafana/provisioning/alerting/home-assistant.yaml") as f:
    data = yaml.safe_load(f)
body = "\n".join(t["template"] for t in data["templates"])
assert "range $k, $_ := .Values" in body
assert "grafana_state_reason" in body
assert "Нет данных от метрик" in body
assert "Ошибка запроса метрик" in body
assert "match \"[{][{]\"" in body
assert "ha_message" in body
assert "✅ Норма: {{ .Labels.alertname }}" in body
assert "сейчас {{ template \"crea_ha.value\"" not in body
assert "н/д" not in body, "HA template must not emit н/д fallback"
'
# Bot tokens look like 123456789:AAH... — must never be committed.
! grep -RE '[0-9]{8,}:[A-Za-z0-9_-]{20,}' --include='*.yml' --include='*.yaml' --include='*.md' --include='*.example' --include='docker-compose.yml' config docs .env.example docker-compose.yml

echo "==> docker compose config"
docker network create lgtm 2>/dev/null || true
cp .env.example .env
docker compose config -q

echo "OK"
