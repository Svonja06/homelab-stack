#!/usr/bin/env bash
# Thin entry point. The implementation lives in scripts/homelab.sh.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$ROOT/scripts/homelab.sh" "$@"
