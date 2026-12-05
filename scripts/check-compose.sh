#!/usr/bin/env bash
# Render every compose file with the documentation env. No containers are started.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="$ROOT/ci/lint.env"

if ! command -v docker >/dev/null 2>&1; then
  printf 'error: docker is required for compose config\n' >&2
  exit 1
fi

docker compose version >/dev/null 2>&1 || {
  printf 'error: the docker compose plugin is required\n' >&2
  exit 1
}

shopt -s nullglob
files=("$ROOT"/*/docker-compose*.yml)
if [[ ${#files[@]} -eq 0 ]]; then
  printf 'error: no compose files found\n' >&2
  exit 1
fi

fail=0
for file in "${files[@]}"; do
  printf 'config %s\n' "${file#"$ROOT"/}"
  err="$(mktemp)"
  if ! docker compose --env-file "$ENV_FILE" --profile agent -f "$file" config >/dev/null 2>"$err"; then
    cat "$err" >&2
    fail=1
  elif grep -E -q 'not set|required variable' "$err"; then
    cat "$err" >&2
    fail=1
  elif [[ -s "$err" ]]; then
    cat "$err" >&2
  fi
  rm -f "$err"
done

exit "$fail"
