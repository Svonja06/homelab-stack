# Rebuild and restore

This is the procedure for building this stack on a fresh or replaced host and putting Vaultwarden, Immich, and Mealie data back from restic snapshots made by [homelab-backup](https://github.com/Svonja06/homelab-backup).

The restic commands, the restore drill, and the manual extract live in [docs/restore-drill.md](https://github.com/Svonja06/homelab-backup/blob/main/docs/restore-drill.md). Subcommands used below (`restore`, `restore-dry-run`, `restore-drill`) are the ones in [bin/homelab-backup](https://github.com/Svonja06/homelab-backup/blob/main/bin/homelab-backup). This page is the part that has to match the compose files in this repository.

This runbook is written. It has not been exercised end-to-end on a real rebuild.

## When to use it

Use it when the machine is new, or when you are replacing the host, and you still have the restic repository those snapshots were written to.

`homelab-backup restore-drill` extracts a snapshot into a scratch directory, checks the dumps, and deletes that directory when the checks pass. It does not write into `/opt/homelab`. Run that drill from the other repository before you depend on a snapshot. This page is the follow-up that copies the extracted files onto the bind mounts and starts the containers.

`homelab-backup restore-dry-run` lists a snapshot and writes nothing.

## What the default profile leaves out

The default profile in `backup.example.yml` matches this list:

- Media libraries under `MEDIA_ROOT` (Jellyfin's movies and TV, Navidrome's music, downloads).
- `.env` files, `SECRETS.md`, and `tokens.json`. Secrets are not in the snapshot and are not in this git repository. Recreate them from the password manager.
- TLS certificates. The profile excludes `certs/` and `*.key`, which covers `caddy/certs/tailscale.crt` and `caddy/certs/tailscale.key`.
- The Immich machine-learning container. This stack does not run it. Smart search and faces stay off, same as a normal start.
- `thumbs/`, `encoded-video/`, and Vaultwarden's `icon_cache/`. Immich regenerates thumbnails and encoded video with its jobs. Vaultwarden rebuilds the icon cache.
- The live SQLite files and their `-wal` and `-shm` sidecars. The snapshot has a `VACUUM INTO` copy under `dumps/` instead.
- The Immich Postgres data directory. The snapshot has `dumps/immich.sql` from `pg_dumpall --clean --if-exists`, not a copy of `immich/state/postgres`.

Also outside that profile: AdGuard's `state/`, Uptime Kuma's monitors, Beszel, Dozzle, ntfy users, and Jellyfin or Navidrome state. Homepage's YAML is in git, so the clone already has it.

The published `compose-config` target is the Caddyfile and the compose files, with `certs/` excluded. Copy `caddy/state/data` from the snapshot only when the extracted tree actually contains it. If `caddy/pki/authorities/local/` is absent, the first Caddy start creates a new internal CA, and every LAN client has to trust the new root.

## Prerequisites

On the new host:

- Docker Engine and the Compose plugin.
- Tailscale logged in on this machine. MagicDNS and HTTPS certificates enabled for the tailnet.
- systemd, for the certificate timer and, later, the homelab-backup timers.
- `homelab-backup` installed the way that repository's README describes, with `RESTIC_REPOSITORY` and `RESTIC_PASSWORD` or `RESTIC_PASSWORD_FILE` (mode 600). The repository password comes from the password manager. The integrity checks below use `sqlite3`, which that repository also requires.

Clone and recreate the env files. `./homelab.sh` refuses to start while `LAN_IP`, `TS_IP`, `TAILNET_FQDN`, or `LAN_DOMAIN` are still the examples from `.env.example`.

```bash
git clone https://github.com/Svonja06/homelab-stack.git /opt/homelab
cd /opt/homelab
cp .env.example .env
chmod 600 .env
for dir in vaultwarden immich mealie beszel; do
  cp "$dir/.env.example" "$dir/.env"
  chmod 600 "$dir/.env"
done
```

Fill `.env` from the password manager and from this host (`tailscale ip -4` for `TS_IP`). Fill `DB_PASSWORD` in `immich/.env` with the same value the backed-up database used. Letters and digits only. `pg_dumpall` records role passwords, and `immich-server` logs in with `DB_PASSWORD`. A new password in that file will not match the restored role.

Leave `media/.env` and `soulseek/.env` until you want those profiles. Leave `VW_SIGNUPS_ALLOWED` and `MEALIE_ALLOW_SIGNUP` false. The restored databases already have the accounts.

Create the external network the compose files declare. `.env.example` sets `DOCKER_NETWORK=homelab`. `database` does not join it, but the compose file still marks it external, so it has to exist before Compose will start Immich.

```bash
docker network inspect homelab >/dev/null 2>&1 || docker network create homelab
```

Allow Docker to publish ports on addresses that are not up yet:

```bash
sudo cp host/sysctl/90-homelab-nonlocal-bind.conf /etc/sysctl.d/
sudo sysctl --system
```

`host/firewall/nftables.example.conf` is an example. It is not installed for you. Read it, replace `lan0`, and keep an admin session open while you load it.

Do not run `./homelab.sh up` yet. That command starts Vaultwarden, Immich, and Mealie, and those processes create empty databases on first start.

If port 53 is already taken, AdGuard will not start. The README quick start has the systemd-resolved stub change. Do that before the final `./homelab.sh up`, not before the file restore.

## Where the files go

`backup.example.yml` still points at directories this compose tree does not use: `vaultwarden/data`, `immich/library`, `mealie/data`, and a Postgres container named `immich_postgres`. A snapshot is only aligned with this stack when `backup.yml` was edited to the bind mounts below and `container:` was set to `immich-postgres`. The extract keeps the absolute paths that were configured. Copy from those paths into the directories in this table. Do not add a `data/` or `library/` directory next to `state/` to match the example file.

Dumps are `<staging_dir>/dumps/`. The example staging directory is `/var/lib/homelab-backup/staging`. After `homelab-backup restore`, that absolute path sits under the scratch directory you chose. The dump names in the example config are `vaultwarden.sqlite3`, `immich.sql`, and `mealie.sqlite3`.

| App | Bind mount in this repo | Container | What you copy |
| --- | --- | --- | --- |
| Vaultwarden | `vaultwarden/state` to `/data` | `vaultwarden` | `dumps/vaultwarden.sqlite3` becomes `db.sqlite3`. Plus `attachments/`, `rsa_key.pem`, `config.json`. |
| Immich Postgres | `immich/state/postgres` to `/var/lib/postgresql/data` (`DB_DATA_LOCATION`) | `immich-postgres`, service `database` | Nothing from a data directory. Load `dumps/immich.sql`. |
| Immich files | `immich/state/upload` to `/data` (`UPLOAD_LOCATION`) | `immich-server` | The library tree. `thumbs/` and `encoded-video/` are absent. |
| Mealie | `mealie/state` to `/app/data` | `mealie` | `dumps/mealie.sqlite3` becomes `mealie.db`, plus the rest of the data directory. |
| Caddy certs | `caddy/certs` | `caddy` | Issue again. The snapshot does not have them. |
| Caddy data | `caddy/state/data` to `/data`, `caddy/state/config` to `/config` | `caddy` | Only if the extract contains that tree. |

Paths are relative to `/opt/homelab`. `UPLOAD_LOCATION` and `DB_DATA_LOCATION` in `immich/.env.example` are relative to the `immich/` directory.

The Postgres image line in `immich/docker-compose.yml` is `ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0`. Load the dump into that image. Vanilla Postgres will not load this database.

## Order

1. Prepare the host and the env files. Leave Vaultwarden, `immich-server`, `immich-redis`, and Mealie stopped.
2. Extract a snapshot with `homelab-backup restore` into an empty directory outside `/opt/homelab`. The tool refuses `/`, `homelab_root`, its state directory, and its staging directory. The arguments are in the [restore drill](https://github.com/Svonja06/homelab-backup/blob/main/docs/restore-drill.md).
3. Copy Vaultwarden and Mealie into the bind mounts while those containers are stopped.
4. Start only Immich's `database` service, load `immich.sql`, then copy the library into `immich/state/upload`, then start `immich-server`.
5. Issue the Tailscale certificate and install the timer.
6. `./homelab.sh up` as your user, not as root.
7. Work through the README quick start for AdGuard, split DNS, and the LAN CA. Those are not in the snapshot.
8. Run the checks below, then enable the homelab-backup timers.

If a mistaken `./homelab.sh up` already created empty files, stop the three stacks first:

```bash
./homelab.sh down vaultwarden
./homelab.sh down immich
./homelab.sh down mealie
```

Move aside `vaultwarden/state/db.sqlite3` and any `db.sqlite3-wal` or `db.sqlite3-shm`. Move aside `mealie/state/mealie.db` and any `mealie.db-wal` or `mealie.db-shm`. Stop `immich-postgres` and remove the contents of `immich/state/postgres` before initializing it again. Remove an empty `immich/state/upload` the server created so the restored library is the only tree there.

## Vaultwarden

Stop `vaultwarden` if it is running. `vaultwarden/docker-compose.yml` sets no `user:`. The container process runs as root, so `vaultwarden/state` has to be readable and writable by root.

Copy `attachments/`, `rsa_key.pem`, and `config.json` from the extracted Vaultwarden directory into `vaultwarden/state/`. `rsa_key.pem` is required. Without it, Vaultwarden cannot decrypt attachments. Leave `icon_cache/` out; the container rebuilds it.

Copy `dumps/vaultwarden.sqlite3` to `vaultwarden/state/db.sqlite3`. Do not copy a live `db.sqlite3` from the snapshot (the profile excludes it) and do not copy `-wal` or `-shm` files. A leftover WAL from an empty start hides the restored database.

```bash
sudo chown -R root:root /opt/homelab/vaultwarden/state
sudo chmod -R go-rwx /opt/homelab/vaultwarden/state
sudo sqlite3 /opt/homelab/vaultwarden/state/db.sqlite3 "PRAGMA integrity_check;"
```

`PRAGMA integrity_check` prints `ok` when the dump copy is intact. `sudo` is there because the directory is root-owned and closed to other users after the `chmod`. The published `vaultwarden/server` image has no `USER` in its runtime stage, and this compose file sets no `user:`, so the process is root.

`config.json` can contain the previous site URL. `VW_DOMAIN` in `vaultwarden/.env` is what the container advertises. Set it when this node's MagicDNS name is not the old one. Empty means `https://<TAILNET_FQDN>:8443`.

Leave the container stopped until the final `./homelab.sh up`.

## Immich

`immich-server` and `immich-redis` stay stopped until the SQL load and the library copy are done. The `database` service is the one writer you start early. Its image is the vectorchord tag pinned in `immich/docker-compose.yml`.

Leave `immich/state/postgres` empty. The container initializes it. That directory is not something you restore from the snapshot.

```bash
docker compose --env-file .env --env-file immich/.env \
  -f immich/docker-compose.yml up -d database
docker inspect --format '{{.State.Health.Status}}' immich-postgres
```

Wait until that inspect prints `healthy`. Then load the cluster dump. `immich.sql` is `pg_dumpall` output. The drill looks for the header `PostgreSQL database cluster dump`. Connect to the `postgres` database, which is the maintenance database, so the script can drop and recreate `immich`. `--clean --if-exists` drops objects that are already there. The example `DB_USERNAME` is `postgres`.

```bash
docker exec -i immich-postgres \
  psql --dbname=postgres --username=postgres --set ON_ERROR_STOP=on \
  < /path/to/dumps/immich.sql
```

Replace `/path/to/dumps/immich.sql` with the file under the scratch directory. Leave `DB_PASSWORD` off the command line. The backup runs `pg_dumpall --no-password` inside the container. Load the file the same way, with `psql` inside `immich-postgres`.

Immich's own restore instructions target a single-database `pg_dump`, a container named `immich_postgres`, and `docker compose down -v`. This stack's container is `immich-postgres`, the dump is `pg_dumpall`, and the database is a bind mount, so `down -v` does not reset it. If `psql` stops on `set_config('search_path', '', false)`, the substitution on [Immich's backup-and-restore page](https://docs.immich.app/administration/backup-and-restore/) is the documented workaround. This runbook has not been run against a real dump. After a failed load, stop `immich-postgres`, empty `immich/state/postgres`, start `database` again, and load once.

After the SQL load, copy the restored library into `immich/state/upload` (the default `UPLOAD_LOCATION`, mounted at `/data` on `immich-server`). Keep the directory layout the files had under `/data`. `thumbs/` and `encoded-video/` are not in the snapshot. Immich regenerates them with the missing thumbnail and encoded-video jobs described in [System integrity](https://docs.immich.app/administration/system-integrity/). `immich/docker-compose.yml` sets no `user:` on `immich-server`. If the copy is owned by your login user, `sudo chown -R root:root immich/state/upload` so the server can read it.

Then start the server and Valkey. The service is still named `redis`. The container name is `immich-redis`.

```bash
docker compose --env-file .env --env-file immich/.env \
  -f immich/docker-compose.yml up -d
```

## Mealie

Stop `mealie` if it is running. Copy the extracted data directory into `mealie/state/`, which is mounted at `/app/data`. Put `dumps/mealie.sqlite3` at `mealie/state/mealie.db`. Remove `mealie.db-wal` and `mealie.db-shm` if they exist. The rest of that directory is recipe images and the other files the profile copied. The live `mealie.db` is excluded from the snapshot, same as Vaultwarden's live database.

`mealie/docker-compose.yml` passes `PUID` and `PGID` from the root `.env` (the example values are 1000 and 1000). The files have to be owned by that user and group:

```bash
set -a
source /opt/homelab/.env
set +a
sudo chown -R "${PUID}:${PGID}" /opt/homelab/mealie/state
sudo sqlite3 /opt/homelab/mealie/state/mealie.db "PRAGMA integrity_check;"
```

`PRAGMA integrity_check` prints `ok` when the copy is intact. Leave the container stopped until `./homelab.sh up`. `MEALIE_BASE_URL` empty means `https://<TAILNET_FQDN>:8445`.

## Caddy

`caddy/certs/` is not in the snapshot. Fetch the Tailscale certificate before the first start. Caddy will not start the tailnet sites without `tailscale.crt` and `tailscale.key`.

```bash
sudo ./scripts/tailscale-cert-renew.sh
sudo ./scripts/install-systemd.sh
```

`scripts/tailscale-cert-renew.sh` writes `caddy/certs/tailscale.crt` and `caddy/certs/tailscale.key` (mode 600). `scripts/install-systemd.sh` installs `homelab-tscert.service` and `homelab-tscert.timer` with this clone's path filled in. With Caddy still stopped, the renew script says Caddy was not reloaded. That is expected. `./homelab.sh up` starts it later.

The LAN CA lives under Caddy's data directory. The volume is `caddy/state/data` mounted at `/data`. The root certificate inside the container is `/data/caddy/pki/authorities/local/root.crt`. If you did not restore `caddy/state/data`, the first start creates a new CA. Export it after Caddy is up and trust it on each LAN client. The export is gitignored:

```bash
docker compose --env-file .env -f caddy/docker-compose.yml cp \
  caddy:/data/caddy/pki/authorities/local/root.crt ./caddy/root.crt
```

## Start the rest

From `/opt/homelab`, as your user:

```bash
./homelab.sh up
```

Start order is AdGuard, Vaultwarden, Immich, Mealie, Jellyfin, Navidrome, Homepage, Uptime Kuma, Beszel, Dozzle, ntfy, then Caddy. `up` creates the `homelab` network if it is missing. Immich's database and server may already be running; Compose leaves them in place.

Then the README quick start, from the AdGuard wizard through split DNS. ntfy is deny-all until you add a user. Beszel needs a new admin and new `beszel/.env` values; those secrets were not in the snapshot. Vaultwarden, Immich, and Mealie accounts come from the restored databases. Leave signup closed.

Jellyfin and Navidrome will start with empty state directories and with whatever is currently under `MEDIA_ROOT`. The default profile did not back those libraries up. Put the files back yourself if you still have them, or set `MEDIA_ROOT` to the disk that already holds them.

## Checks

| Check | Pass |
| --- | --- |
| `./homelab.sh status` | The `homelab` network is present and the core containers are up. |
| Vaultwarden | Log in with an account that was in the vault. Open an attachment. An attachment that will not decrypt means `rsa_key.pem` is missing or is the wrong key. |
| Immich | The timeline lists the restored photos. The count comes from the database. Thumbnails and playback of encoded video wait on the missing thumbnail and encoded-video jobs. |
| Mealie | A recipe opens, including one that has a photo in the restored data directory. |
| Uptime Kuma | The container is up. Its `uptime-kuma/state` directory was not in the default profile, so monitors from the old host are gone. Add a check in the UI. Green means that new check passes. |
| Caddy | `https://<TAILNET_FQDN>` opens Homepage. A LAN client that trusted the old CA needs the new `root.crt` if `caddy/state/data` was not restored. |
| `sqlite3` | `PRAGMA integrity_check` was `ok` on `vaultwarden/state/db.sqlite3` and `mealie/state/mealie.db` before those containers started. |

`./homelab.sh status` with a stack whose `.env` is still the untouched example can fail `compose ps` for that stack. Fill `immich/.env` before you read the Immich lines.

## Turn the backup timers back on

Edit `/etc/homelab-backup/backup.yml` on this host so the paths are the bind mounts in the table above and the Immich container name is `immich-postgres`. The example file's `vaultwarden/data`, `immich/library`, `mealie/data`, and `immich_postgres` will not match this tree.

Run `homelab-backup restore-drill` from the other repository and wait until it prints `restore drill passed`. The drill does not write into `/opt/homelab`. Then enable the timers that repository ships:

```bash
sudo systemctl enable --now homelab-backup.timer homelab-backup-check.timer
systemctl list-timers 'homelab-backup*'
```

`homelab-backup-forget.service` is a manual oneshot, not a timer. A successful backup already prunes. Leave that service unenabled.

The timers have not been proven by this runbook. Enabling them on the new host is how the next snapshot gets taken. Confirm `list-timers` shows `homelab-backup.timer` and `homelab-backup-check.timer` before you treat the new machine as backed up.
