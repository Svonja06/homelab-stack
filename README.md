# homelab-stack

[![lint](https://github.com/Svonja06/homelab-stack/actions/workflows/lint.yml/badge.svg)](https://github.com/Svonja06/homelab-stack/actions/workflows/lint.yml)

A Docker Compose homelab for one Linux machine, reached over Tailscale and the LAN. Nothing here is meant to be port-forwarded from the public internet.

Caddy is the HTTP front door. On the tailnet it uses a real Tailscale certificate for the node's MagicDNS name, one site per port. On the LAN it serves names under a zone you choose, with Caddy's internal CA. AdGuard Home answers DNS on both the LAN address and the Tailscale address.

This repository was prepared with Grok Build as a publishable form of a homelab that is already running. It does not call the Grok API.

CI checks YAML, shellcheck, a scrub for addresses and keys, Compose security and privacy lint (`scripts/lint-compose.py`), unit tests, and `docker compose config`.

## What is actually true

The service list matches a stack that is running on one Linux machine: Caddy, Homepage, Vaultwarden, Immich without its machine-learning container, Mealie, Jellyfin, Navidrome, AdGuard Home, Uptime Kuma, Beszel, Dozzle, and ntfy. The files in this repository are a cleaned rewrite of that layout. Names, addresses, and secrets are placeholders. CI checks YAML, shellcheck, a scrub for addresses and keys, Compose lint, unit tests, and `docker compose config`. CI does not start the containers, and this tree has not been booted as a second copy of that machine. The first `./homelab.sh up` on your host is the integration test.

| Piece | Where it stands |
| --- | --- |
| Core apps, Caddy, the cert timer | Running on the author's machine. This tree is the scrubbed, linted rewrite. |
| Immich machine learning | Left out, on purpose, same as that machine. Smart search and faces stay off. |
| Media automation and Soulseek | Optional, off by default. No indexers, accounts, or VPN provider. |
| Backups | The job is [homelab-backup](https://github.com/Svonja06/homelab-backup), a separate repository. [docs/restore.md](docs/restore.md) is the rebuild runbook. It is written and has not been exercised end-to-end on a real rebuild. |
| Moving libraries onto a large disk | Change `MEDIA_ROOT` and move the directory. There is no migration script. |
| ntfy publishers | The server is here. Nothing in this repo sends it a message. |

Image tags float (`latest`, `release`, or a major tag) so `./homelab.sh update` can move them. Read Immich's and Mealie's release notes before you update those two. The Immich Postgres image is pinned to the vectorchord tag from upstream's compose file. Vanilla Postgres will not work.

## Architecture

```mermaid
flowchart TB
  remote[Tailscale client]
  lanclient[LAN browser or TV]
  caddy[Caddy]
  adguard[AdGuard Home]
  homepage[Homepage]
  vault[Vaultwarden]
  immich[Immich]
  mealie[Mealie]
  jellyfin[Jellyfin]
  navidrome[Navidrome]
  kuma[Uptime Kuma]
  beszel[Beszel]
  dozzle[Dozzle]
  ntfy[ntfy]
  media[Media profile]
  soul[Soulseek profile]

  remote -->|HTTPS on the node name| caddy
  lanclient -->|DNS| adguard
  lanclient -->|HTTPS names| caddy
  lanclient -->|port 8096| jellyfin
  caddy --> homepage
  caddy --> vault
  caddy --> immich
  caddy --> mealie
  caddy --> jellyfin
  caddy --> navidrome
  caddy --> kuma
  caddy --> beszel
  caddy --> dozzle
  caddy --> ntfy
  caddy --> adguard
  media -.->|off unless enabled| jellyfin
  soul -.->|off unless enabled| navidrome
```

Every app container joins an external Docker network named `homelab`. Published host ports are bound to `127.0.0.1`, except:

- Caddy, bound to the Tailscale address and the LAN address
- AdGuard DNS, bound to those same two addresses
- Jellyfin `8096`, bound to localhost and the LAN address so a TV can open it directly

UIs are still reachable from other devices through Caddy. Direct host ports are a local escape hatch.

## Quick start

You need Docker Engine with the Compose plugin, Tailscale logged in on this machine, and MagicDNS plus HTTPS certificates enabled for the tailnet. The timer unit needs systemd.

```bash
git clone https://github.com/Svonja06/homelab-stack.git /opt/homelab
cd /opt/homelab
cp .env.example .env
chmod 600 .env
```

Edit `.env`. Replace the documentation addresses and the example names:

| Variable | Replace with |
| --- | --- |
| `LAN_IP` | This host's LAN IPv4 |
| `TS_IP` | The address `tailscale ip -4` prints |
| `TAILNET_FQDN` | This node's MagicDNS name |
| `LAN_DOMAIN` | The zone AdGuard will serve, for example a name you own on the LAN only |
| `MEDIA_ROOT` | Empty uses `<repo>/media-library`. Set an absolute path when the files move to a larger disk. |

`./homelab.sh up` refuses to start while `LAN_IP`, `TS_IP`, `TAILNET_FQDN`, or `LAN_DOMAIN` are still the examples from `.env.example`.

Copy the service env files and set `DB_PASSWORD` in `immich/.env` to letters and digits:

```bash
for dir in vaultwarden immich mealie beszel; do
  cp "$dir/.env.example" "$dir/.env"
  chmod 600 "$dir/.env"
done
```

Leave `media/.env` and `soulseek/.env` until you want those profiles.

Allow Docker to publish ports on addresses that are not up yet:

```bash
sudo cp host/sysctl/90-homelab-nonlocal-bind.conf /etc/sysctl.d/
sudo sysctl --system
```

If something else already holds port 53, AdGuard will not start. On systemd-resolved, turn the stub listener off, then point the host at AdGuard only after AdGuard is up:

```bash
sudo mkdir -p /etc/systemd/resolved.conf.d
printf '[Resolve]\nDNSStubListener=no\n' | sudo tee /etc/systemd/resolved.conf.d/homelab-no-stub.conf
sudo systemctl restart systemd-resolved
```

Fetch the Tailscale certificate once, then install the daily timer. Both need root:

```bash
sudo ./scripts/tailscale-cert-renew.sh
sudo ./scripts/install-systemd.sh
```

Start the core stack as your user, not as root, so the bind mounts match `PUID` and `PGID`:

```bash
./homelab.sh up
```

Then:

1. Open `http://127.0.0.1:3080` and finish the AdGuard wizard. Set an upstream resolver you are willing to query. Add a DNS rewrite from each LAN name in the table below to `LAN_IP`. Current AdGuard builds accept a wildcard for the zone. If yours does not, add one row per name.
2. In the Tailscale admin console, add split DNS for `LAN_DOMAIN` pointing at `TS_IP`, so a phone off the LAN can still resolve `vault.<LAN_DOMAIN>` when it uses this node for that zone.
3. Trust Caddy's LAN CA on each LAN client. The export is gitignored:

   ```bash
   docker compose --env-file .env -f caddy/docker-compose.yml cp \
     caddy:/data/caddy/pki/authorities/local/root.crt ./caddy/root.crt
   ```

4. Vaultwarden and Mealie ship with signup closed. Set `VW_SIGNUPS_ALLOWED=true` or `MEALIE_ALLOW_SIGNUP=true`, run `./homelab.sh up vaultwarden` or `./homelab.sh up mealie`, create the account, set the flag back to `false`, and recreate the container.
5. Immich: open the site and create the admin user. There is no shared password in this repo.
6. Beszel: create the admin in the UI, add this system, put the key and token in `beszel/.env` (quote the key, it contains spaces), then `./homelab.sh up beszel`.
7. ntfy starts deny-all. Add a user before anything can publish:

   ```bash
   docker exec -it ntfy ntfy user add USER
   docker exec -it ntfy ntfy access USER alerts rw
   ```

`host/firewall/nftables.example.conf` is an example filter. It is not installed for you. Read it, replace `lan0`, and keep an admin session open while you load it.

## Services

Tailnet URLs use one certificate, the node's MagicDNS name, and a port. LAN URLs are `https://<name>.<LAN_DOMAIN>` on port 443. Localhost ports are bound to `127.0.0.1` only.

| Service | Tailnet port | LAN name | Localhost | Role |
| --- | --- | --- | --- | --- |
| Homepage | 443 | `home` | 3000 | Dashboard. No Docker socket. |
| Vaultwarden | 8443 | `vault` | 8222 | Password vault. Signups closed. |
| Immich | 8444 | `photos` | 2283 | Photos. No machine-learning container. |
| Mealie | 8445 | `recipes` | 9925 | Recipes, SQLite. |
| Jellyfin | 8446 | `jellyfin` | 8096, also `LAN_IP:8096` | Player for files you already have. |
| Navidrome | 8447 | `music` | 4533 | Music player. Library is read-only. |
| Uptime Kuma | 8448 | `status` | 3001 | HTTP checks you create in the UI. |
| Beszel | 8449 | `metrics` | 8090 | Host and container metrics. |
| Dozzle | 8450 | `logs` | 8888 | Container logs. |
| ntfy | 8451 | `ntfy` | 8081 | Notification server. Deny-all until you add a user. |
| AdGuard Home | 8452 | `dns` | 3080 | DNS on `LAN_IP` and `TS_IP`, port 53. |

Homepage links point at the tailnet ports. The LAN names work once AdGuard is rewriting them and the client trusts the internal CA.

Postgres for Immich is on an internal Compose network and has no published port. Valkey is the same. The service is still named `redis` because that is the hostname Immich looks up.

## Management script

`./homelab.sh` and `./scripts/homelab.sh` are the same script.

```text
./homelab.sh up [stack]
./homelab.sh down [stack]
./homelab.sh status
./homelab.sh update [stack]
./homelab.sh pull [stack]
./homelab.sh logs [stack]
```

`up` creates the `homelab` network, renders `ntfy/server.yml` from the template, and starts the core stacks with AdGuard first and Caddy last. `down` reverses that order and does not delete volumes or `state/` directories. `update` pulls images and recreates containers. `logs` with no name prints a short tail of each core stack. `logs <stack>` follows that stack.

Each directory is its own Compose project. Stopping one stack does not stop the others. You can also call Compose yourself:

```bash
docker compose --env-file .env --env-file immich/.env -f immich/docker-compose.yml up -d
```

## Certificates

`scripts/tailscale-cert-renew.sh` runs `tailscale cert` for `TAILNET_FQDN`, writes `caddy/certs/tailscale.crt` and `tailscale.key` (mode 600, gitignored), and reloads Caddy when the container is up. Tailscale certificates last 90 days. The daily timer is persistent, so a machine that slept through the slot renews after it wakes, and it also runs a couple of minutes after boot.

`scripts/install-systemd.sh` installs `homelab-tscert.service` and `homelab-tscert.timer` with the path of this clone filled in. Run the renew script once by hand before the first `./homelab.sh up`, because Caddy will not start the tailnet sites without the files.

HTTP/3 is off, so Caddy does not need UDP 443.

## Restore

A fresh or replaced host, and putting Vaultwarden, Immich, and Mealie back from a [homelab-backup](https://github.com/Svonja06/homelab-backup) snapshot, is [docs/restore.md](docs/restore.md). The restic commands and the drill stay in that repository's [restore-drill.md](https://github.com/Svonja06/homelab-backup/blob/main/docs/restore-drill.md). The runbook is written. It has not been exercised end-to-end on a real rebuild.

## Optional profiles

The default `./homelab.sh up` does not start these. They exist because the same machine runs them, and they are not part of the default profile.

Set `ENABLE_MEDIA=true` or `ENABLE_SOULSEEK=true` to include a profile in every plain `up`. Or start one by name: `./homelab.sh up media`. Turning the flag back to `false` does not stop a profile that is already running. Use `./homelab.sh down media`.

Jellyfin and Navidrome in the core stack play files that are already on disk. Enabling a profile does not add a source, an account, or a list of indexers.

### Media

`media/docker-compose.yml` runs Gluetun, qBittorrent, Prowlarr, Sonarr, Radarr, Bazarr, Seerr, and FlareSolverr.

qBittorrent uses Gluetun's network namespace, so its traffic follows the tunnel rather than the host's normal route. Fill `media/.env` from Gluetun's documentation for a provider you already use. This repo does not pick a provider and does not walk through an account. The WebUI is on `127.0.0.1:8085`. The LinuxServer image prints a password in the log on first start. It is not stored here.

Library layout under `MEDIA_ROOT`:

```text
library/movies
library/tv
library/music
downloads/video
downloads/music/complete
downloads/music/incomplete
```

Inside the media containers the same tree is `/data/...`. Put the library and the downloads on one filesystem if you want the organizers to move files instead of copying them. In qBittorrent, set the save path to `/data/downloads/video`. In Radarr and Sonarr, the download client host is `gluetun` port `8080`, and the root folders are `/data/library/movies` and `/data/library/tv`.

Prowlarr has no indexers configured. FlareSolverr is on `127.0.0.1:8191` if an indexer you are allowed to use needs a browser check. Seerr is a request UI on `127.0.0.1:5055` and runs as uid 1000.

qBittorrent and FlareSolverr are not in the Caddy snippets. `caddy/snippets/media.caddy` can publish Prowlarr, Sonarr, Radarr, Bazarr, and Seerr. It is not imported. Uncomment the import in the Caddyfile and the matching ports in `caddy/docker-compose.yml` if you want them on the tailnet.

Gluetun will not reach the other containers until `FIREWALL_OUTBOUND_SUBNETS` includes the Docker bridge. That value depends on your Docker install. See Gluetun's firewall documentation.

### Soulseek

`soulseek/docker-compose.yml` runs slskd, Lidarr, and Soularr. Copy `soulseek/.env.example` and set a Soulseek login you create yourself, a web username and password, and an API key (`openssl rand -hex 24`). The compose file does not set a share directory. Add one later only for files you have the right to distribute.

slskd's listen port is not published. Outbound transfers can still work. Incoming connections will not, and this repo does not open that port or describe a port forward. The web UI is on `127.0.0.1:5030`.

On first start the script copies `soulseek/config.ini.example` to `soulseek/state/soularr/config.ini`. Lidarr's API key appears in the Lidarr UI after it has booted. Paste that key, and the same slskd API key, into the copy. The copy is gitignored.

Lidarr's music folder inside the container is `/data/library/music`. Soularr looks for finished downloads in `/downloads`, which is `MEDIA_ROOT/downloads/music/complete` on the host.

## Security

- Do not publish these ports on a router. Remote access is Tailscale. Use Tailscale ACLs so only your own devices can reach this node.
- App ports bind to localhost. Caddy binds to the LAN and Tailscale addresses. Jellyfin's extra LAN port is the exception for TVs.
- `.env` files, `caddy/certs/`, `state/`, and `ntfy/server.yml` are gitignored. `./homelab.sh` creates env files as mode 600. CI runs `scripts/check-scrub.sh`, which rejects private addresses, hardware addresses, mail addresses, token signatures, Tailscale or ULA IPv6, and tailnet names other than `example.ts.net`. It is a pattern check. Before you publish a fork, also search for your own hostnames.
- `scripts/lint-compose.py` scans every `*/docker-compose*.yml` (or paths you pass) for hardcoded secrets in `environment:`, token or key signatures, private or tailnet identifiers, host ports that are not bound to `127.0.0.1`, `${LAN_IP...}`, or `${TS_IP...}`, `privileged: true`, unexpected `network_mode: host`, and services without a `restart:` policy. The Beszel agent is the only host-network allowlist entry, because it needs interface counters. `python3 -m unittest discover -s tests -v` covers the linter.
- Vaultwarden keeps signup and invitations off. Leave `VW_ADMIN_TOKEN` empty unless you want `/admin`. Generate an Argon2 hash with `docker exec vaultwarden vaultwarden hash` rather than a raw password. In a Compose env file, escape each `$` as `$$`.
- Dozzle and the Beszel agent mount the Docker socket read-only. A read-only socket can still reveal environment variables from other containers. Homepage does not mount the socket.
- The Beszel agent uses host networking so it can see interface counters. It stays off until both secrets are set.
- ntfy is deny-all until you create a user.
- The optional download client is locked to the VPN namespace. That is a leak control for that container. It is not a reason to expose it.

If you open an issue, leave out `.env`, certificates, and logs. Those files pick up hostnames and tokens quickly.

## Roadmap

These are gaps, including on the machine this was generalized from:

- Backups of Vaultwarden, Immich, and Mealie live in [homelab-backup](https://github.com/Svonja06/homelab-backup), a separate repository. [docs/restore.md](docs/restore.md) is the runbook for a fresh host. It is written and has not been exercised end-to-end on a real rebuild. The default profile leaves out media libraries, `.env` files, TLS certificates, and the Immich machine-learning container. The LAN CA still lives in Caddy's data directory.
- A scripted move from `media-library/` onto a larger disk. Today that is stop, move the directory, set `MEDIA_ROOT`, start.
- A publisher that sends host alerts to ntfy. The server is deployed. Nothing in this repo calls it.
- The Immich machine-learning container, for hosts that have the RAM. The upstream compose file is the source for that service.
- A password gate on Homepage.
- HTTP/3, which would mean UDP 443 and a wider firewall rule.

## Layout

```text
homelab.sh                          wrapper
scripts/homelab.sh                  up, down, status, update, pull, logs
scripts/tailscale-cert-renew.sh     fetch the Tailscale certificate
scripts/install-systemd.sh          install the timer
scripts/render-templates.sh         write ntfy/server.yml
scripts/check-scrub.sh              address and key check
scripts/lint-compose.py             compose security and privacy lint
scripts/check-compose.sh            docker compose config
tests/test_lint_compose.py          compose lint unit tests
docs/restore.md                     rebuild from a homelab-backup snapshot
caddy/                              Caddyfile, snippets, cert directory
<service>/docker-compose.yml        one project per directory
<service>/.env.example              secrets named and empty
host/sysctl/                        ip_nonlocal_bind
host/firewall/                      example nftables table
systemd/                            timer unit, service template
ci/lint.env                         documentation values for CI
```

Runtime data lives in each stack's `state/` directory, which is gitignored. `media-library/` is gitignored too.

## License

[MIT](LICENSE).
