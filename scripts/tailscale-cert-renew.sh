#!/usr/bin/env bash
# Fetch this node's Tailscale certificate and reload Caddy if it is running.
# Tailscale certificates last 90 days. A daily run is enough; `tailscale cert`
# keeps a still-valid certificate instead of requesting a new one every time.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ ! -f "$ROOT/.env" ]]; then
  printf 'error: %s is missing. Copy .env.example to .env first.\n' "$ROOT/.env" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1091
source "$ROOT/.env"
set +a

: "${TAILNET_FQDN:?Set TAILNET_FQDN in .env}"

case "$TAILNET_FQDN" in
  *.example.ts.net|*.example.com)
    printf 'error: TAILNET_FQDN is still an example name.\n' >&2
    exit 1
    ;;
esac

if [[ -z "${CERT_DIR:-}" ]]; then
  CERT_DIR="$ROOT/caddy/certs"
fi

if ! command -v tailscale >/dev/null 2>&1; then
  printf 'error: tailscale is not installed, or not on PATH.\n' >&2
  exit 1
fi

mkdir -p "$CERT_DIR"
chmod 700 "$CERT_DIR"

work="$(mktemp -d)"
cleanup() {
  rm -rf "$work"
}
trap cleanup EXIT

if ! tailscale cert \
  --cert-file "$work/tailscale.crt" \
  --key-file "$work/tailscale.key" \
  "$TAILNET_FQDN"
then
  printf 'error: tailscale cert failed. Enable HTTPS certificates for the tailnet, and run this on a node that is logged in.\n' >&2
  exit 1
fi

install -m 644 "$work/tailscale.crt" "$CERT_DIR/tailscale.crt"
install -m 600 "$work/tailscale.key" "$CERT_DIR/tailscale.key"
printf 'Installed certificate for %s in %s\n' "$TAILNET_FQDN" "$CERT_DIR"

if ! command -v docker >/dev/null 2>&1; then
  printf 'docker is not installed; Caddy was not reloaded.\n'
  exit 0
fi

names="$(docker ps --format '{{.Names}}')" || {
  printf 'error: docker ps failed; certificate is installed but Caddy was not reloaded.\n' >&2
  exit 1
}

if grep -qx 'caddy' <<<"$names"; then
  docker exec caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
  printf 'Reloaded Caddy.\n'
else
  printf 'Caddy is not running. Start it with ./homelab.sh up caddy after this.\n'
fi
