#!/usr/bin/env bash
# Install the Tailscale certificate timer. Requires root and systemd.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ "$(id -u)" -ne 0 ]]; then
  printf 'error: re-run with sudo so units can be written to /etc/systemd/system\n' >&2
  exit 1
fi

if ! command -v systemctl >/dev/null 2>&1; then
  printf 'error: systemctl is not available on this host\n' >&2
  exit 1
fi

case "$ROOT" in
  *\|*|*\&*)
    printf 'error: repo path must not contain | or &\n' >&2
    exit 1
    ;;
esac

sed "s|@REPO_ROOT@|${ROOT}|g" "$ROOT/systemd/homelab-tscert.service.in" \
  > /etc/systemd/system/homelab-tscert.service
install -m 644 "$ROOT/systemd/homelab-tscert.timer" /etc/systemd/system/homelab-tscert.timer
systemctl daemon-reload
systemctl enable homelab-tscert.timer
systemctl start homelab-tscert.timer

if systemctl start homelab-tscert.service; then
  printf 'Installed homelab-tscert.timer and renewed the certificate.\n'
else
  printf 'Timer is enabled. The first renewal failed. Check Tailscale and .env, then run scripts/tailscale-cert-renew.sh.\n' >&2
  exit 1
fi
