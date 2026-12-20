#!/bin/sh
# Install runtime deps once, then run the port-audit collector.
set -eu

# Alpine ships BusyBox /sbin/ip, which does not support `ip -j` / `ip -V`.
# Detect a real iproute2 binary; install the package when BusyBox (or nothing) is present.
need_iproute2() {
  if ! command -v ip >/dev/null 2>&1; then
    return 0
  fi
  # Prefer JSON (-j) since collector.py uses `ip -j addr`; fall back to -V.
  if ip -j addr >/dev/null 2>&1; then
    return 1
  fi
  if ip -V >/dev/null 2>&1; then
    return 1
  fi
  return 0
}

ensure_pkgs() {
  need=
  command -v conntrack >/dev/null 2>&1 || need="${need} conntrack-tools"
  command -v python3 >/dev/null 2>&1 || need="${need} python3"
  if need_iproute2; then
    need="${need} iproute2"
  fi
  if [ -n "${need}" ]; then
    # shellcheck disable=SC2086
    apk add --no-cache ${need} >/dev/null
  fi
}

ensure_pkgs
exec python3 /collector.py
