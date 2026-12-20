#!/bin/sh
# Install runtime deps once, then run the port-audit collector.
set -eu

ensure_pkgs() {
  need=
  command -v conntrack >/dev/null 2>&1 || need="${need} conntrack-tools"
  command -v python3 >/dev/null 2>&1 || need="${need} python3"
  command -v ip >/dev/null 2>&1 || need="${need} iproute2"
  if [ -n "${need}" ]; then
    # shellcheck disable=SC2086
    apk add --no-cache ${need} >/dev/null
  fi
}

ensure_pkgs
exec python3 /collector.py
