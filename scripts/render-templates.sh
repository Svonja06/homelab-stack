#!/usr/bin/env bash
# Render generated config from the root .env. Safe to run more than once.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ -f "$ROOT/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$ROOT/.env"
  set +a
fi

: "${TAILNET_FQDN:?Set TAILNET_FQDN in .env or the environment}"

if [[ -z "${NTFY_BASE_URL:-}" ]]; then
  NTFY_BASE_URL="https://${TAILNET_FQDN}:8451"
fi

case "$NTFY_BASE_URL" in
  *\|*)
    printf 'error: NTFY_BASE_URL must not contain |\n' >&2
    exit 1
    ;;
esac

sed "s|__NTFY_BASE_URL__|${NTFY_BASE_URL}|g" \
  "$ROOT/ntfy/server.yml.template" > "$ROOT/ntfy/server.yml"
chmod 644 "$ROOT/ntfy/server.yml"
printf 'Wrote ntfy/server.yml\n'
