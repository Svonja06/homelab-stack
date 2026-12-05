#!/usr/bin/env bash
# Start, stop, and update the homelab stacks in a fixed order.
# Optional media and soulseek stacks stay off unless you opt in.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CORE_STACKS=(
  adguard
  vaultwarden
  immich
  mealie
  jellyfin
  navidrome
  homepage
  uptime-kuma
  beszel
  dozzle
  ntfy
  caddy
)

usage() {
  cat <<'EOF'
Usage: homelab.sh <command> [stack]

Commands:
  up [stack]       Create the network and start stacks. One name limits the run.
  down [stack]     Stop stacks. Data directories are kept.
  status           Show the network and each stack.
  update [stack]   Pull images and recreate containers.
  pull [stack]     Pull images only.
  logs [stack]     Follow one stack, or print a short tail of every core stack.
  help             Show this text.

Core stacks, in start order: adguard, vaultwarden, immich, mealie, jellyfin,
navidrome, homepage, uptime-kuma, beszel, dozzle, ntfy, caddy.

Opt-in stacks: media, soulseek.
  ENABLE_MEDIA=true or ENABLE_SOULSEEK=true in .env includes that stack in
  plain "up" and "update". Naming the stack does the same for one command:
  ./homelab.sh up media
  Turning the flag off does not stop a stack that is already running.
  ./homelab.sh down media

Run this as your user (in the docker group), not as root.
EOF
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

info() {
  printf '%s\n' "$*"
}

require_docker() {
  command -v docker >/dev/null 2>&1 || die "docker is not installed"
  docker compose version >/dev/null 2>&1 || die "the docker compose plugin is not installed"
}

load_root_env() {
  if [[ ! -f "$ROOT/.env" ]]; then
    install -m 600 "$ROOT/.env.example" "$ROOT/.env"
    die "Created .env from .env.example. Fill it in, then run this again."
  fi
  chmod 600 "$ROOT/.env" || true
  set -a
  # shellcheck disable=SC1091
  source "$ROOT/.env"
  set +a

  : "${LAN_IP:?Set LAN_IP in .env}"
  : "${TS_IP:?Set TS_IP in .env}"
  : "${TAILNET_FQDN:?Set TAILNET_FQDN in .env}"
  : "${LAN_DOMAIN:?Set LAN_DOMAIN in .env}"
  DOCKER_NETWORK="${DOCKER_NETWORK:-homelab}"
  export DOCKER_NETWORK
  if [[ -z "${MEDIA_ROOT:-}" ]]; then
    export MEDIA_ROOT="$ROOT/media-library"
  fi
  if [[ -z "${CERT_DIR:-}" ]]; then
    export CERT_DIR="$ROOT/caddy/certs"
  fi
}

load_service_env() {
  local stack="$1"
  local dest="$ROOT/$stack/.env"
  if [[ -f "$dest" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "$dest"
    set +a
  fi
}

ensure_service_env() {
  local stack="$1"
  local example="$ROOT/$stack/.env.example"
  local dest="$ROOT/$stack/.env"
  if [[ -f "$example" && ! -f "$dest" ]]; then
    install -m 600 "$example" "$dest"
    info "Created $stack/.env from the example. Fill the empty values."
  fi
  if [[ -f "$dest" ]]; then
    chmod 600 "$dest" || true
  fi
  load_service_env "$stack"
}

reject_placeholders() {
  case "$LAN_IP" in
    192.0.2.* | 198.51.100.* | 203.0.113.*)
      die "LAN_IP is still a documentation address. Put this host's LAN IPv4 in .env."
      ;;
  esac
  case "$TS_IP" in
    192.0.2.* | 198.51.100.* | 203.0.113.*)
      die "TS_IP is still a documentation address. Put this host's Tailscale IPv4 in .env."
      ;;
  esac
  case "$TAILNET_FQDN" in
    *.example.ts.net | *.example.com)
      die "TAILNET_FQDN is still an example name. Set this node's MagicDNS name."
      ;;
  esac
  case "$LAN_DOMAIN" in
    homelab.example | *.example)
      die "LAN_DOMAIN is still an example zone. Set the LAN DNS zone."
      ;;
  esac
}

truthy() {
  local value="${1,,}"
  case "$value" in
    1 | true | yes | on) return 0 ;;
    *) return 1 ;;
  esac
}

is_known() {
  local name="$1"
  local candidate
  for candidate in "${CORE_STACKS[@]}" media soulseek; do
    if [[ "$candidate" == "$name" ]]; then
      return 0
    fi
  done
  return 1
}

# SELECTED is intentionally global. stacks_for fills it.
SELECTED=()

stacks_for() {
  local mode="$1"
  local target="${2:-}"
  local stack
  local -a forward=()
  SELECTED=()

  if [[ -n "$target" ]]; then
    is_known "$target" || die "Unknown stack: $target"
    SELECTED=("$target")
    return
  fi

  forward=("${CORE_STACKS[@]}")
  if truthy "${ENABLE_MEDIA:-false}"; then
    forward+=(media)
  fi
  if truthy "${ENABLE_SOULSEEK:-false}"; then
    forward+=(soulseek)
  fi

  if [[ "$mode" == "down" ]]; then
    for stack in "${forward[@]}"; do
      SELECTED=("$stack" "${SELECTED[@]}")
    done
  else
    SELECTED=("${forward[@]}")
  fi
}

prepare_runtime() {
  mkdir -p \
    "$ROOT/caddy/certs" \
    "$ROOT/caddy/state/data" \
    "$ROOT/caddy/state/config" \
    "$ROOT/adguard/state/work" \
    "$ROOT/adguard/state/conf" \
    "$ROOT/vaultwarden/state" \
    "$ROOT/immich/state/upload" \
    "$ROOT/immich/state/postgres" \
    "$ROOT/mealie/state" \
    "$ROOT/jellyfin/state/config" \
    "$ROOT/jellyfin/state/cache" \
    "$ROOT/navidrome/state" \
    "$ROOT/homepage/config" \
    "$ROOT/uptime-kuma/state" \
    "$ROOT/beszel/state/hub" \
    "$ROOT/beszel/state/agent" \
    "$ROOT/dozzle/state" \
    "$ROOT/ntfy/state/cache" \
    "$ROOT/ntfy/state/data"

  if ! mkdir -p \
    "$MEDIA_ROOT/library/movies" \
    "$MEDIA_ROOT/library/tv" \
    "$MEDIA_ROOT/library/music" \
    "$MEDIA_ROOT/downloads/video" \
    "$MEDIA_ROOT/downloads/music/complete" \
    "$MEDIA_ROOT/downloads/music/incomplete"
  then
    die "Could not create $MEDIA_ROOT. Create it and give your user write access."
  fi
}

prepare_media_dirs() {
  mkdir -p \
    "$ROOT/media/state/gluetun" \
    "$ROOT/media/state/qbittorrent" \
    "$ROOT/media/state/prowlarr" \
    "$ROOT/media/state/sonarr" \
    "$ROOT/media/state/radarr" \
    "$ROOT/media/state/bazarr" \
    "$ROOT/media/state/seerr"
}

prepare_soulseek() {
  local dest="$ROOT/soulseek/state/soularr/config.ini"
  mkdir -p \
    "$ROOT/soulseek/state/slskd" \
    "$ROOT/soulseek/state/lidarr" \
    "$ROOT/soulseek/state/soularr"
  if [[ ! -f "$dest" ]]; then
    install -m 600 "$ROOT/soulseek/config.ini.example" "$dest"
    info "Wrote soulseek/state/soularr/config.ini. Fill its API keys before expecting imports."
  fi
}

compose_cmd() {
  local stack="$1"
  shift
  local -a args=(--env-file "$ROOT/.env")
  if [[ -f "$ROOT/$stack/.env" ]]; then
    args+=(--env-file "$ROOT/$stack/.env")
  fi
  docker compose "${args[@]}" -f "$ROOT/$stack/docker-compose.yml" "$@"
}

agent_cmd() {
  local -a args=(--env-file "$ROOT/.env")
  if [[ -f "$ROOT/beszel/.env" ]]; then
    args+=(--env-file "$ROOT/beszel/.env")
  fi
  docker compose "${args[@]}" -f "$ROOT/beszel/docker-compose.agent.yml" "$@"
}

ensure_network() {
  if ! docker network inspect "$DOCKER_NETWORK" >/dev/null 2>&1; then
    docker network create "$DOCKER_NETWORK" >/dev/null
    info "Created Docker network $DOCKER_NETWORK."
  fi
}

ensure_certs() {
  if [[ ! -s "$CERT_DIR/tailscale.crt" || ! -s "$CERT_DIR/tailscale.key" ]]; then
    die "Tailscale certificate is missing in $CERT_DIR. Run: sudo ./scripts/tailscale-cert-renew.sh"
  fi
}

preflight_stack() {
  local stack="$1"
  local name
  case "$stack" in
    immich)
      [[ -n "${DB_PASSWORD:-}" ]] || die "Set DB_PASSWORD in immich/.env (letters and digits only)."
      ;;
    media)
      [[ -n "${VPN_SERVICE_PROVIDER:-}" ]] || die "Set VPN_SERVICE_PROVIDER in media/.env. Gluetun's docs list the variables for each provider."
      if [[ "${VPN_TYPE:-wireguard}" == "wireguard" && -z "${WIREGUARD_PRIVATE_KEY:-}" ]]; then
        die "Set WIREGUARD_PRIVATE_KEY in media/.env, or change VPN_TYPE and add the variables your provider needs."
      fi
      ;;
    soulseek)
      for name in SLSK_USERNAME SLSK_PASSWORD SLSKD_WEB_USERNAME SLSKD_WEB_PASSWORD SLSKD_API_KEY; do
        [[ -n "${!name:-}" ]] || die "Set $name in soulseek/.env."
      done
      ;;
  esac
}

stop_agent() {
  if [[ -n "${BESZEL_AGENT_KEY:-}" && -n "${BESZEL_AGENT_TOKEN:-}" ]]; then
    agent_cmd down --remove-orphans
    return
  fi
  local names
  names="$(docker ps -a --format '{{.Names}}')" || return 0
  if grep -qx 'beszel-agent' <<<"$names"; then
    docker rm -f beszel-agent >/dev/null
    info "Removed beszel-agent."
  fi
}

start_agent() {
  if [[ -n "${BESZEL_AGENT_KEY:-}" && -n "${BESZEL_AGENT_TOKEN:-}" ]]; then
    info "Starting beszel-agent"
    agent_cmd up -d --remove-orphans
  else
    info "Beszel hub is up. Agent skipped until BESZEL_AGENT_KEY and BESZEL_AGENT_TOKEN are set."
  fi
}

prepare_one() {
  local stack="$1"
  ensure_service_env "$stack"
  preflight_stack "$stack"
  if [[ "$stack" == "ntfy" ]]; then
    "$ROOT/scripts/render-templates.sh"
  fi
  if [[ "$stack" == "media" ]]; then
    prepare_media_dirs
  fi
  if [[ "$stack" == "soulseek" ]]; then
    prepare_soulseek
  fi
}

require_one_target() {
  if [[ $# -gt 1 ]]; then
    die "Too many arguments."
  fi
}

cmd_up() {
  local target="${1:-}"
  require_one_target "$@"
  stacks_for up "$target"
  local stack
  for stack in "${SELECTED[@]}"; do
    if [[ "$stack" == "caddy" ]]; then
      ensure_certs
    fi
  done
  ensure_network
  prepare_runtime
  for stack in "${SELECTED[@]}"; do
    prepare_one "$stack"
    info "Starting $stack"
    compose_cmd "$stack" up -d --remove-orphans
    if [[ "$stack" == "beszel" ]]; then
      start_agent
    fi
  done
  if [[ -z "$target" ]]; then
    info "Homepage on the tailnet: https://${TAILNET_FQDN}"
    info "Homepage on the LAN:     https://home.${LAN_DOMAIN}"
  fi
}

cmd_down() {
  local target="${1:-}"
  require_one_target "$@"
  stacks_for down "$target"
  local stack
  for stack in "${SELECTED[@]}"; do
    load_service_env "$stack"
    info "Stopping $stack"
    if [[ "$stack" == "beszel" ]]; then
      stop_agent
    fi
    if ! compose_cmd "$stack" down --remove-orphans; then
      die "Could not stop $stack. Fill the .env files enough for Compose to parse, then retry."
    fi
  done
}

cmd_status() {
  if docker network inspect "$DOCKER_NETWORK" >/dev/null 2>&1; then
    info "network $DOCKER_NETWORK: present"
  else
    info "network $DOCKER_NETWORK: absent"
  fi
  local stack
  for stack in "${CORE_STACKS[@]}" media soulseek; do
    info "== $stack"
    load_service_env "$stack"
    compose_cmd "$stack" ps -a || info "$stack: compose ps failed (env not filled, or the stack was never started)."
  done
  if [[ -n "${BESZEL_AGENT_KEY:-}" && -n "${BESZEL_AGENT_TOKEN:-}" ]]; then
    info "== beszel-agent"
    agent_cmd ps -a || true
  fi
}

cmd_pull() {
  local target="${1:-}"
  require_one_target "$@"
  stacks_for up "$target"
  local stack
  for stack in "${SELECTED[@]}"; do
    prepare_one "$stack"
    info "Pulling $stack"
    compose_cmd "$stack" pull
    if [[ "$stack" == "beszel" && -n "${BESZEL_AGENT_KEY:-}" && -n "${BESZEL_AGENT_TOKEN:-}" ]]; then
      agent_cmd pull
    fi
  done
}

cmd_update() {
  local target="${1:-}"
  require_one_target "$@"
  stacks_for up "$target"
  local stack
  for stack in "${SELECTED[@]}"; do
    if [[ "$stack" == "caddy" ]]; then
      ensure_certs
    fi
  done
  ensure_network
  prepare_runtime
  for stack in "${SELECTED[@]}"; do
    prepare_one "$stack"
    info "Updating $stack"
    compose_cmd "$stack" pull
    compose_cmd "$stack" up -d --remove-orphans
    if [[ "$stack" == "beszel" ]]; then
      if [[ -n "${BESZEL_AGENT_KEY:-}" && -n "${BESZEL_AGENT_TOKEN:-}" ]]; then
        agent_cmd pull
      fi
      start_agent
    fi
  done
}

cmd_logs() {
  local target="${1:-}"
  require_one_target "$@"
  local stack
  if [[ -n "$target" ]]; then
    is_known "$target" || die "Unknown stack: $target"
    load_service_env "$target"
    compose_cmd "$target" logs -f --tail=200
    return
  fi
  for stack in "${CORE_STACKS[@]}"; do
    info "== $stack"
    load_service_env "$stack"
    compose_cmd "$stack" logs --tail=40 || true
  done
}

main() {
  local cmd="${1:-help}"
  if [[ $# -gt 0 ]]; then
    shift
  fi

  case "$cmd" in
    help | -h | --help)
      usage
      ;;
    up | down | status | update | pull | logs)
      require_docker
      if [[ "$(id -u)" -eq 0 ]]; then
        info "warning: run homelab.sh as your user, not root, so bind-mounted files match PUID and PGID."
      fi
      load_root_env
      if [[ "$cmd" == "up" || "$cmd" == "update" ]]; then
        reject_placeholders
      fi
      "cmd_$cmd" "$@"
      ;;
    *)
      usage >&2
      die "Unknown command: $cmd"
      ;;
  esac
}

main "$@"
