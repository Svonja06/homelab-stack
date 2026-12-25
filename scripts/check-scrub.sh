#!/usr/bin/env bash
# Fail if a real address, mail address, key, or tailnet name looks committed.
# Documentation ranges (RFC 5737, RFC 2606) are allowed. This is a pattern
# check, not a full secret scanner.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

fail=0
report() {
  printf 'scrub: %s\n' "$*" >&2
  fail=1
}

if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  while IFS= read -r tracked; do
    [[ -n "$tracked" ]] || continue
    case "$tracked" in
      .env | */.env | *.pem | *.key | *.crt | SECRETS.md | */tokens.json | tokens.json)
        report "tracked sensitive file: $tracked"
        ;;
    esac
  done < <(git ls-files)
fi

grep_tree() {
  grep -RInE \
    --exclude-dir=.git \
    --exclude-dir=state \
    --exclude-dir=media-library \
    --exclude-dir=certs \
    --exclude='*.crt' \
    --exclude='*.key' \
    --exclude='*.pem' \
    "$@" . || true
}

while IFS= read -r hit; do
  [[ -n "$hit" ]] || continue
  line="$hit"
  while [[ "$line" =~ ([0-9]{1,3}\.){3}[0-9]{1,3} ]]; do
    ip="${BASH_REMATCH[0]}"
    case "$ip" in
      127.0.0.1 | 0.0.0.0 | 192.0.2.* | 198.51.100.* | 203.0.113.*) ;;
      *)
        report "non-documentation IPv4: $hit"
        break
        ;;
    esac
    line="${line/"$ip"/}"
  done
done < <(grep_tree '([0-9]{1,3}\.){3}[0-9]{1,3}')

while IFS= read -r hit; do
  [[ -n "$hit" ]] || continue
  report "MAC or similar hardware address: $hit"
done < <(grep_tree '([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}')

while IFS= read -r hit; do
  [[ -n "$hit" ]] || continue
  report "email address: $hit"
done < <(grep_tree '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}')

while IFS= read -r hit; do
  [[ -n "$hit" ]] || continue
  line="$hit"
  while [[ "$line" =~ ([A-Za-z0-9-]+\.ts\.net) ]]; do
    name="${BASH_REMATCH[1]}"
    if [[ "$name" != "example.ts.net" ]]; then
      report "tailnet name: $hit"
      break
    fi
    line="${line/"$name"/}"
  done
done < <(grep_tree '\.ts\.net')

while IFS= read -r hit; do
  [[ -n "$hit" ]] || continue
  report "private key or auth key: $hit"
done < <(grep_tree 'BEGIN (RSA |OPENSSH |EC |PRIVATE KEY)|tskey-[A-Za-z0-9]')

while IFS= read -r hit; do
  [[ -n "$hit" ]] || continue
  report "token or key signature: $hit"
done < <(grep_tree 'gh[pous]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|[$]argon2')

ipv6_pat="$(printf '%s:%s:%s:[0-9A-Fa-f]|[Ff][CcDd][0-9A-Fa-f]{2}:' fd7a 115c a1e0)"
while IFS= read -r hit; do
  [[ -n "$hit" ]] || continue
  report "Tailscale or ULA IPv6: $hit"
done < <(grep_tree "$ipv6_pat")

if [[ "$fail" -ne 0 ]]; then
  exit 1
fi

printf 'scrub: ok\n'
