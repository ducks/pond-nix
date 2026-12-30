# Burrow NixOS

NixOS configuration for personal VPS infrastructure.

## Services

- **Gitea** - Git hosting
- **GoatCounter** - Analytics (including a dedicated HorseAI instance)
- **Woodpecker CI** - CI/CD
- **Scrob** - Music scrobbling server
- **Caddy** - Web server / reverse proxy

### ROI (return-on-inference.dev)

Developer activity research platform. Single Rust binary and SQLite;
templates, CSS and HTMX are compiled in. Port 3011, state in
`/var/lib/roi`, defined in `services/roi.nix`.

Unlike the other services, ROI needs a GitHub API token. GitHub allows
60 unauthenticated requests an hour, which is not enough to collect a
single account. One-time bootstrap after the first activation:

```sh
printf 'ROI_GITHUB_TOKEN=%s\n' "$TOKEN" \
  | sudo install -o roi -g roi -m 0400 /dev/stdin /var/lib/roi/secrets.env
sudo systemctl restart roi
```

The token must be fine-grained with public read access only. ROI
deliberately excludes private repository data, so private scope would be
wrong as well as unnecessary. Without the file the site still serves and
reports collection as unavailable.

Operational commands, with the binary on PATH:

```sh
roi jobs list                 # queue depth and job states
roi research summary          # dataset size and publication threshold
roi jobs exclude <login>      # honour a removal request
```

Collection is quota-bound rather than hardware-bound: roughly 634 GitHub
requests for a 157-repository account across three periods, against a
5,000/hour budget.

## Structure

- `configuration.nix` - Main system configuration
- `services/` - Service-specific configurations
- `secrets/` - Encrypted secrets (git-crypted)

GoatCounter instances are declared once in
`services/goatcounter-instances.nix`. The systemd services, Caddy routes, and
`scripts/update-dns.sh` all consume that metadata.

## Backups

Two layers, both in `services/backups.nix`:

1. `services.postgresqlBackup` dumps each database nightly at 02:30 to
   `/var/backup/postgresql` (gitea, scrob, curbside, beanledger), one
   file per database.
2. `services.restic.backups.offsite` ships those dumps plus every stateful
   `/var/lib` directory (Gitea repos, uploads, SQLite databases, Caddy
   certificates) to an encrypted off-box restic repository at 03:30, keeping
   14 daily, 8 weekly, and 12 monthly snapshots.

The repository and credentials are not in this repo. Create them once on pond:

```bash
sudo install -d -m 0700 /var/lib/restic
# Where the repository lives: any restic backend, e.g. Backblaze B2 or S3.
echo 's3:s3.us-west-004.backblazeb2.com/pond-backups' | sudo tee /var/lib/restic/offsite.repository
# Backend credentials, in environment form.
sudo tee /var/lib/restic/offsite.env <<'EOF'
AWS_ACCESS_KEY_ID=...
AWS_SECRET_ACCESS_KEY=...
EOF
# The encryption password. Lose this and the backups are gone; keep a copy
# somewhere that is not pond.
openssl rand -base64 32 | sudo tee /var/lib/restic/offsite.password
sudo chmod 0600 /var/lib/restic/offsite.*
sudo nixos-rebuild switch
sudo systemctl start restic-backups-offsite   # first run initializes the repo
```

Check on it:

```bash
systemctl list-timers 'postgresqlBackup*' 'restic*'
journalctl -u restic-backups-offsite -n 50
cat /var/lib/restic/failures.log            # written by the on-failure hook
sudo scripts/restore-drill.sh beanledger    # from a repo checkout; restores the latest dump into a scratch db
```

Run the restore drill after the first backup and then monthly. A backup
that has never been restored is not a backup.

## Deployment

```bash
# Build and activate configuration
sudo nixos-rebuild switch

# Test configuration without activating
sudo nixos-rebuild test

# Rollback to previous generation
sudo nixos-rebuild switch --rollback
```

### Replaybook analytics

Replaybook has its own GoatCounter instance at `stats.replaybook.dev` (port
8086 and database `/var/lib/goatcounter-rb/goatcounter.db`). After the DNS
record and NixOS configuration are live, create the site row once:

```bash
sudo -u goatcounter goatcounter db create site \
  -db sqlite+/var/lib/goatcounter-rb/goatcounter.db \
  -vhost stats.replaybook.dev \
  -user.email goatcounter-replaybook@pancakes.email
sudo systemctl restart goatcounter-rb
```

The command prompts for the dashboard password. Add the tracking snippet to
the published site with `data-goatcounter="https://stats.replaybook.dev/count"`
and `src="//stats.replaybook.dev/count.js"`.

### Agent Zen Garden analytics

Agent Zen Garden has its own GoatCounter instance at `stats.agentzen.garden`
(port 8087 and database `/var/lib/goatcounter-azg/goatcounter.db`). After the
DNS record and NixOS configuration are live, create the site row once:

```bash
sudo -u goatcounter goatcounter db create site \
  -db sqlite+/var/lib/goatcounter-azg/goatcounter.db \
  -vhost stats.agentzen.garden \
  -user.email goatcounter-azg@pancakes.email
sudo systemctl restart goatcounter-azg
```

### HorseAI analytics

HorseAI has its own GoatCounter instance at `stats.horseai.dev`, listening
on localhost port 8088 with database
`/var/lib/goatcounter-horseai/goatcounter.db`. The instance metadata generates
the systemd service, Caddy HTTPS route, and DNS helper entry. Its state directory
is included in the offsite backup configuration (backup credentials must already
be provisioned on Pond).

To activate:

1. Add an A record for **stats.horseai.dev** pointing to `199.68.196.244`
   (TTL 300). Keep HorseAI's apex and www records pointing to GitHub Pages.
   The repository DNS helper updates all configured domains; use a single-record
   DNS change when deploying just this instance.
2. Deploy this configuration to Pond using the existing deployment process.
3. Create the site once on Pond, choosing a dashboard password when prompted:

   ```bash
   sudo -u goatcounter goatcounter db create site \
     -db sqlite+/var/lib/goatcounter-horseai/goatcounter.db \
     -vhost stats.horseai.dev \
     -user.email goatcounter-horseai@pancakes.email
   sudo systemctl restart goatcounter-horseai
   ```

4. Verify `https://stats.horseai.dev` loads and dashboard login works. Add this
   snippet before `</body>` in HorseAI's `dist/index.html`, then publish the site:

   ```html
   <script data-goatcounter="https://stats.horseai.dev/count"
           async src="https://stats.horseai.dev/count.js"></script>
   ```

5. Visit the public HorseAI site and confirm a page view appears in the dashboard.
   Referrers will appear when the visitor's browser provides them; blocked trackers
   and disabled JavaScript mean counts will not include every visit.

For troubleshooting, check `systemctl status goatcounter-horseai caddy` and
`journalctl -u goatcounter-horseai -n 50` on Pond. Do not commit dashboard passwords.

## Migration from burrow-systemd

This replaces the manual systemd setup with declarative NixOS configuration.

### Crawler discovery experiment

Caddy serves `crawl.jakegoldsborough.com` from `/var/www/crawltrap` and writes
JSON access logs under `/var/log/crawltrap/`. This repository contains only the
host configuration. Keep the generated site, destination names, phrases and
manifest in a private location; do not commit them here. The directory under
`/var/www` is public over HTTP, even if its source is private.

Deploy site files separately, then apply the NixOS configuration. Ensure the
files are readable by Caddy and record the UTC deployment time privately. Add
blog links to the two entry pages only after logging is verified and record
when and where those links appear. The site and manifest currently reside in
`/home/urho/dev/crawltrap-private` on the development machine; back them up
privately. The DNS A record points to pond.

The log keeps the direct peer IP, request method, path, status, User-Agent and
Referer. Headers, request query strings, response headers and client port are
excluded. Referer and User-Agent are untrusted and may themselves contain
personal or sensitive information; restrict log access, review before sharing,
and avoid cookies and authorization data. The log directory is accessible only
to Caddy and privileged users. Rotation keeps up to 14 files for up to 14 days
once rolled; an active low-volume log may persist longer, so delete it on your
chosen retention schedule. A proxy would change the meaning of the direct peer
IP; forwarded headers are not trusted. Requests from local checks must be
excluded from observations. Logs and reports must remain private.

### High Inference

`services/highinference.nix` serves `https://highinference.dev` through Caddy.
The pinned image archive must exist at
`/var/lib/highinference-images/20261130.0.0.tar` before activation. It is loaded
and checked against its image ID by `highinference-image.service`; no registry
credentials are required. The OCI service binds only `127.0.0.1:3067`.

Persistent SQLite lives at `/var/lib/highinference/highinference.sqlite` (UID
10001). Import snapshots once before the first start. Do not reimport old
snapshots during subsequent deployments. The `highinference-backup` timer creates
and integrity-checks a consistent SQLite copy at 03:00 in
`/var/backup/highinference/registry.sqlite`; that path is included in restic.
Offsite delivery requires the existing restic credentials to be provisioned.

Application source and deployment details live in `~/dev/highinference`.

### High Inference analytics

The `highinference` entry in `services/goatcounter-instances.nix` provides
`stats.highinference.dev` on loopback port 8089. It has its own database at
`/var/lib/goatcounter-highinference/goatcounter.db` and is included in backup paths.
The application loads the counter only on its production origin; successful searches and filter/sort
updates count as page views with their query parameters. Search input waits
400 ms after typing stops, and unchanged results URLs are deduplicated. The login identity is
`goatcounter-highinference@pancakes.email`. Initial credentials are stored privately
on the operator's machine, outside this repository.

The current application image is `highinference:20261130.0.2` (search analytics update; Rust
binary and static assets both versioned 20261130.0.2). Its full image ID and archive
location are pinned in `services/highinference.nix`. The original archive is kept
for rollback. Import only new snapshots on this update to preserve existing data.

### Repeatable deployment

From clean, merged `main`, run `make deploy`. This pushes main, pulls the exact
commit in Pond's existing checkout, backs up its configuration, builds, activates,
and verifies the High Inference health endpoint and backup job. No local source
files are transferred over SCP. The application image is fetched by Nix from its
versioned GitHub release, verified by SHA-256. See AGENTS.md for the full workflow.

### Shadow Tower

`services/shadow-tower.nix` serves `https://shadowtower.dev` through Caddy on
loopback port 3068. Its GitHub release archive and image ID are pinned. The
container runs as UID/GID 10002 with a read-only root filesystem and persistent
SQLite/recordings under `/var/lib/shadow-tower`. It generates one shared
Particle-1 flight hourly and replays the last completed flight between runs.
Public controls are disabled; the initial launch has transcripts without speech.

Before first activation, provision the root-owned mode-0600 file
`/var/lib/shadow-tower-secrets/environment` containing `SHADOW_LLM_KEY=...`.
Keep that key out of Git, image archives, Nix expressions and command output.
Point only the `shadowtower.dev` apex A record at Pond. Deploy through
`make deploy` after merging the reviewed service configuration into main.

`shadow-tower-backup.service` makes a consistent SQLite copy, checks its integrity
and copies the recording/checkpoint/audio artifacts to a timestamped directory
under `/var/backup/shadow-tower`. It runs at 03:10 daily and during activation.
Those snapshots are included in the existing restic path list; offsite delivery
still depends on the host credentials. Do not copy a live SQLite database file
as a substitute for this backup job.

Check `systemctl status docker-shadow-tower shadow-tower-backup.timer` and
`curl -fsS http://127.0.0.1:3068/state`. A successful first flight creates
`broadcast-session.json`; restarting should replay it without creating another
flight before the next slot. Preserve `broadcast-bootstrap.json` as well: it
prevents an interrupted first attempt from repeating immediately on restart.
The application deployment guide documents packaging, smoke checks and rollback.

### Discord Operational Inbox (DOI)

`services/doi.nix` serves `https://doi.gnarlyvoid.com` via Caddy, forwarding to
loopback port 3069. The pinned `discord-operational-inbox:0.1.1` image runs as
UID/GID 10003 with a read-only root, 512 MiB memory limit and half a CPU. Its state
lives under `/var/lib/doi`. The sole DNS addition is `doi.gnarlyvoid.com` A →
`199.68.196.244`; the main domain and other records are unchanged.

One-time bootstrap (never repeat on upgrades): import an online SQLite backup of
the synthetic test workspace as `/var/lib/doi/inbox.sqlite`, owned by 10003:10003,
mode 0600, and clear its sessions. Provision mode-0600 configuration and token files
under `/var/lib/doi-secrets` (directory mode 0700, owner 10003:10003):

- `config.toml`: bind `0.0.0.0:3000`, origin `https://doi.gnarlyvoid.com`, secure
  cookies enabled, database `sqlite:///app/data/inbox.sqlite`, explicit test-only
  Discord server/channel allowlists, and provider/model settings.
- `discord-token` and `openrouter-key`: owner 10003:10003; referenced in the config
  as `/run/doi-secrets/discord-token` and `/run/doi-secrets/openrouter-key`.
- `environment`: root-owned, containing a separately generated `INBOX_MASTER_KEY`;
  retain a private recovery copy. No secret values belong in Git or the Nix store.

Existing user access tokens survive the import. Give each visitor a separate user
and explicit channel grants; do not share the administrator token. The app's current
non-admin users can correct work in granted channels (they are not read-only).
Use the demo with fictional information; the workspace banner explains external
processing by Particle-1 through OpenRouter. Stop the previous local bot instance
before enabling the hosted one.

`doi-backup.service` makes a consistent SQLite snapshot with an integrity check;
the timer runs at 03:20 daily and retains completed local snapshots for 14 days.
The snapshot directory is included in restic, but offsite delivery requires the
host's separately provisioned restic credentials. At initial DOI deployment those
credentials were missing: local backups and a one-time private off-host copy must
not be described as scheduled offsite protection.

Deploy through `make deploy` from clean, merged main. Check `docker-doi`, `/healthz`,
unauthenticated `/inbox` rejection, real login over HTTPS, ingestion timestamps and
`doi-backup.service`. Restore a snapshot into a scratch database with networking
and both integrations disabled, verify rows and `PRAGMA integrity_check`, then
remove only that scratch directory.

Rollback: stop `docker-doi`, preserve current state, restore the matching pre-upgrade
SQLite snapshot and prior image/config revision, then rebuild from the corresponding
committed Pond revision. The initial activation also records a full `/etc/nixos`
backup. Do not run an older image against a newer schema without compatibility checks.

## Automatic Gitea / Woodpecker setup

Public CI settings live in `services/ci-settings.nix`: Gitea at
`https://code.jakegoldsborough.com`, Woodpecker at
`https://ci.jakegoldsborough.com`, and existing Gitea administrator `ducks`.
Gitea, Caddy, Woodpecker and OAuth bootstrap share these settings.

The original setup had placeholder URLs and neither required environment file;
Woodpecker failed before it could contact Gitea. This configuration fixes those
URLs, grants the agent Docker access, and provisions credentials automatically.

After review, merge to main and run the existing `make deploy` flow. Activation
installs the tracked bootstrap script alongside the Nix modules, builds before
switching, and starts `pond-ci-bootstrap.service` before the CI services.
No OAuth client ID, secret or shared agent secret needs to be copied manually.
The existing Gitea account must already exist; bootstrap does not create users.

`scripts/bootstrap-ci.py` runs as root on Pond. It waits for loopback Gitea,
uses Gitea's local CLI to generate a `write:user` maintenance token, and creates
one confidential OAuth application with the `/authorize` callback. It saves
credentials with mode 0600 outside the Nix store and repository:

- `/var/lib/pond-ci-bootstrap/credentials.json`: canonical recovery record.
- `/var/lib/pond-ci-bootstrap/bootstrap-token`: scoped maintenance token.
- `/var/lib/woodpecker-server/env`: OAuth pair and shared agent secret.
- `/var/lib/woodpecker-agent/env`: matching shared agent secret.

Reruns reuse these credentials and repair missing environment files. Conflicting
secrets, changed OAuth metadata, an incomplete existing OAuth pair, or an existing
application without its local secret stop bootstrap. It does not update OAuth
applications (Gitea would rotate their secrets). Restore the credential record
rather than deleting it to force a rerun. A crash between remote application
creation and saving its secret requires deliberate manual recovery. Adopting
existing complete environment files preserves them; it does not verify that
those credentials are still valid in Gitea.

The maintenance token persists; it is not automatically revoked. Gitea's token
deletion API requires separate account authentication. After successful setup,
you can revoke `pond-ci-bootstrap` in Gitea's account settings. Normal reruns with
the saved OAuth credentials do not use that token. Keep credential files private;
do not paste them into logs or issues.

For a retry after deployment, `make bootstrap-ci` runs the deployed bootstrap
and restarts the server and agent only if provisioning succeeds. `make check-ci`
checks deployed systemd services and loopback/public HTTP endpoints; activation
also runs this check. For individual checks:

```sh
ssh -F ~/.ssh/config pond 'systemctl is-active gitea woodpecker-server woodpecker-agent-docker'
curl --fail https://code.jakegoldsborough.com/api/v1/version
curl --fail --output /dev/null https://ci.jakegoldsborough.com/
```

Sign in to Woodpecker using Gitea and enable the intended repositories. Repository
authorization and a successful test pipeline are still required to verify CI end
to end; bootstrap alone does not prove OAuth login or pipeline execution.

Before each offsite backup, `woodpecker-backup.service` creates and integrity-checks
a consistent SQLite snapshot in `/var/backup/woodpecker`. Restic includes that
snapshot and the credential files, rather than copying the live SQLite database.
Offsite credentials and a restore drill still need verification on Pond. For
recovery, stop both CI services, restore the canonical credentials and database
snapshot (retaining the server state directory ownership), then start the services;
bootstrap reconstructs missing environment files. Gitea's database must be
restored consistently with its OAuth application and tokens.

Run `make test-ci` locally for deterministic provisioning tests without accessing
Pond or creating credentials. The bootstrap uses Python's standard library only.

Protocol references:
https://woodpecker-ci.org/docs/administration/configuration/forges/gitea
https://woodpecker-ci.org/docs/administration/configuration/server
https://docs.gitea.com/administration/command-line/

### Scrobservations deployment (2026-12-08)

Scrob is pinned to `v20261208.0.0` and Scrob UI to `v20261208.0.2`. Their release workflows build
from the tagged Git revisions. Scrob listens on loopback port 3002; Caddy serves
`scrob.jakegoldsborough.com` and the SPA at `ui.scrob.jakegoldsborough.com`.
The SPA fallback supports the signed-in `/scrobservations/` page and public
`/scrobservations/<token>` snapshot links. The old `/rewind/` UI route is removed.

Startup applies additive SQLx migrations 003 (player) and 004 (shared snapshots).
Sharing defaults off; public reads retrieve stored snapshots only. Refresh is an
explicit owner action. Do not override API `Cache-Control: no-store` headers.

Before activation a custom-format database dump was saved at
`/var/backup/postgresql/scrob-before-scrobservations.dump` and restored successfully
into a temporary database (then removed). Nightly PostgreSQL backups include
Scrob. Offsite credentials were absent at inspection; scheduled restic delivery
must not be described as working.

Rollback: revert the two service pins to their previous committed versions and
rebuild/switch. Preserve the upgraded database: these migrations only add schema.
SQLx may reject newer migration records in an older binary; verify compatibility
before an application downgrade. For a full database rollback, stop Scrob, take a
fresh dump, and restore the matching pre-upgrade dump, accepting that post-backup
writes would be lost. Never restore a snapshot automatically during deployment.

### Scrob social-preview routing

The Scrob UI metadata change emits separate root, Scrobservations landing,
shared-snapshot, and generic-profile HTML shells. Caddy selects those shells
before JavaScript runs, while continuing to serve normal static assets.
Shared URL responses carry no-store, noindex, and no-referrer headers. Metadata
is generic branding; it never fetches listening history or embeds share tokens.

UI release `20261208.0.2` includes these metadata shells and is pinned alongside
the routing change. Keep the shells and route configuration in sync on upgrades.
The hero panel and shared-page home link also use the existing theme tokens.

### DOI daily digest preview (0.1.1)

Release 0.1.1 is built from application commit
`2791e60fa1a56721b8e30b279d5c46a6ff28c392`. Authenticated users can review eligible
work at https://doi.gnarlyvoid.com/digest. The existing private config omits
`[digest]`, so delivery remains disabled and there are no SMTP recipients.
Do not enable SMTP or opt anyone in as part of this preview rollout.

The release's `IMAGE_ID` is an OCI index digest. Pond uses the classic Docker
store, so `doi-image` verifies the amd64 image configuration digest extracted
from the checksum-verified archive; those two IDs are intentionally different.

Migration 0005 adds digest tables. A consistent pre-upgrade backup was taken at
`/var/backup/doi/20261210T024021-C7Id18wS/inbox.sqlite` and restored into an isolated
temporary database with a successful integrity check (115 items). For rollback,
stop DOI, preserve newer state, and restore a compatible backup along with image
0.1.0 and its prior configuration. Do not automatically discard newer writes.

### Hot Brown analytics

https://stats.hotbrown.coffee serves the private dashboard for hotbrown.coffee.
Caddy proxies to loopback port 8090. After initial activation, run once on Pond
and enter a unique password at the prompt.

```sh
sudo -u goatcounter goatcounter db create site \
  -db sqlite+/var/lib/goatcounter-hotbrown/goatcounter.db \
  -vhost stats.hotbrown.coffee -user.email goatcounter-hotbrown@pancakes.email
sudo systemctl restart goatcounter-hotbrown
```

The offsite job prepares a consistent snapshot.sqlite in the state directory
and excludes the live SQLite files. Offsite credentials were absent at setup.
Verify a successful restic run and restore before relying on offsite recovery.
To recover, stop goatcounter-hotbrown, preserve the database and its sidecars
elsewhere, restore the checked snapshot as goatcounter.db owned by goatcounter,
then start the service. To roll back deployment, remove the public tracking
script, revert the Pond merge and redeploy, then remove only the stats A record.
Keep the database for recovery.

### General Purpose Design analytics

The gpd entry provides goatcounter-gpd on localhost port 8091. Only
stats.generalpurpose.design points to Pond (A record 199.68.196.244).
Leave the apex on GitHub Pages. After activation, create the private site
once and store the prompted password in a password manager.

```sh
sudo -u goatcounter goatcounter db create site \
  -db sqlite+/var/lib/goatcounter-gpd/goatcounter.db \
  -vhost stats.generalpurpose.design -user.email goatcounter-gpd@pancakes.email
sudo systemctl restart goatcounter-gpd
curl -fsS https://stats.generalpurpose.design/count.js >/dev/null
```

Check that anonymous visitors cannot read statistics at https://stats.generalpurpose.design
before enabling production tracking. Use /count.js and /count on that host.
Verify a browser hit in the dashboard. Disable the site integration before
rolling back the service revision. Keep the database for recovery.

Restic preparation creates a checked snapshot.sqlite in /var/lib/goatcounter-gpd.
Confirm the offsite credentials, job and restore before relying on this backup.
For recovery stop goatcounter-gpd, preserve the current database and sidecars
elsewhere, and install the restored snapshot as goatcounter.db with owner
goatcounter and mode 0600. Restart and verify the dashboard.

### The Cutting Floor

services/cutting-floor.nix runs the native x86-64 forge on 127.0.0.1:3070 as
cutting-floor. Caddy serves https://cutting-floor.theshowrunner.dev at the
root of its own host. The apex is reserved for the static site on GitHub
Pages. Server state lives under /var/lib/cutting-floor. Execution is disabled.
The installation starts empty. Existing projects, including later user edits,
survive upgrades. The featured studio is used only when visible to the reader.

#### Before deployment

The 20261226 archive is an unpublished local build. Use DateVer UTC dates
for archive names. Cargo maps the first build to 20261226.0.0, then maps
20261226.1 to 20261226.1.0 for another build that day. Keep the exact file and
its checksum in private release storage. Repackaging can change the digest.
After authorization, provision just that archive from the app build machine.
The Nix module requires the pinned SHA-256 and uses autoPatchelf for NixOS.

```sh
set -eu
cd ~/dev/the-cutting-floor/dist
file=cutting-floor-20261226-x86_64-unknown-linux-gnu.tar.gz
sha256sum -c "$file.sha256"
test "$(nix --extra-experimental-features nix-command hash file "$file")" = 'sha256-6agTHplVWlp2Nb70JVlQps37fauG52Xn45wj7lQv8d8='
ssh pond 'set -eu
  dir=$(mktemp -d)
  file="$dir/cutting-floor-20261226-x86_64-unknown-linux-gnu.tar.gz"
  cat > "$file"
  nix-store --add-fixed sha256 "$file"
  rm "$file"
  rmdir "$dir"' < "$file"
```

The installed generation retains the archive. For the first published release
replace requireFile with a pinned fetchurl and remove the archive-specific
unfree predicate and extra dependency.

Point only the cutting-floor A record under theshowrunner.dev at Pond.
Follow the reviewed main branch make deploy procedure above.
Activation builds before switching and checks the loopback health endpoint
and database snapshot. An ordinary deployment never creates a demo or user.

#### Bootstrap on Pond

Use an empty installation for the optional public Moist fixture. The demo
command explicitly creates four projects and captures four productions. Omit
that command on a clean non-fictional installation. Do not import a developer
database. Choose a private administrator password at the prompt.

```sh
sudo systemctl stop cutting-floor
floor() {
  sudo -u cutting-floor /run/current-system/sw/bin/cutting-floor -c /etc/cutting-floor.toml "$@"
}
floor demo
floor user editor --admin
floor doctor
sudo systemctl start cutting-floor
sudo systemctl start cutting-floor-backup
curl -fsS http://127.0.0.1:3070/health
curl -fsS https://cutting-floor.theshowrunner.dev/health
curl -fsS https://cutting-floor.theshowrunner.dev/api/v1/projects
```

#### Recovery

The 03:05 timer atomically replaces /var/backup/cutting-floor/floor.sqlite
after a SQLite online backup and integrity check. The restic path list includes
that snapshot, repos, archives and drafts. The three offsite credential files
were absent or empty at assessment. Offsite protection requires separate
provisioning and a successful restore drill. A local snapshot alone cannot
recover from disk loss. Live filesystem copies may differ in time from SQLite.

For a coherent pre-upgrade copy stop the service and other writers. Use the
floor function above to run floor backup /PRIVATE/NEW-DIRECTORY on a private
volume writable by cutting-floor outside the state root. Preserve the generated
TOML and matching archive separately. Restart after copying. To test recovery
restore into a separate service-owned directory with floor.sqlite, repos,
archives and drafts, adjust storage and bind in a temporary config, run doctor
and verify each archive key, then inspect a known issue on loopback. For a
rollback stop writes, restore the matching pre-upgrade state and activate the
previous reviewed configuration. Retain the failed state until verified.

## Specimen

services/specimen.nix builds the public Specimen demo for fontspecimen.design
from a fixed GitHub commit, an unpacked SHA-256 hash and that commit's Cargo.lock.
No release upload or private font download is required. To update the pin, change
rev and run the following with the new full commit ID.

```sh
nix-prefetch-url --unpack "https://codeload.github.com/ducks/specimen/tar.gz/$rev"
```

Use the resulting hash for sha256. The first source build needs space for the
Rust toolchain and build directory. Use Pond's NixOS 25.11 package set to test
the package independently with the following command.

```sh
nix-build --no-out-link -E 'let pkgs = import <nixpkgs> {}; in builtins.head (import ./services/specimen.nix { inherit pkgs; }).environment.systemPackages'
```

### Activation

Before going live, point the fontspecimen.design apex A record at Pond and
check for conflicting AAAA records. Use the repository deployment workflow.
Caddy terminates TLS and proxies to 127.0.0.1:3012 with access logging disabled.
Caddy overwrites X-Specimen-Client-IP with the connecting peer's address.
Specimen trusts only the local proxy. Keep the backend on loopback and
revisit this setting before adding a CDN. Each minute the demo permits 30
anonymous renders per IP, 120 per valid key, 240 total renders and 180 reads
per IP. Preview attempts, including unsuccessful requests, are capped at
150 per IP per minute. The app runs as specimen with two render slots and a 512 MiB service memory limit.

On first start the unit imports all 11 bundled families into a staging
directory and moves it to /var/lib/specimen/catalog only after validation.
Upgrades preserve the existing catalog and do not import new demo families. A missing database in an existing catalog
causes startup to fail. Investigate and restore it before starting again.
Keep private fonts and secrets out of Nix expressions and the Nix store.

```sh
systemctl is-active specimen.service specimen-backup.timer
sudo -u specimen specimen --config /etc/specimen.toml validate
curl -fsS http://127.0.0.1:3012/readyz
curl -fsS https://fontspecimen.design/.well-known/specimen.json
curl -fsS https://fontspecimen.design/docs -o /dev/null
sudo systemctl start specimen-backup.service
```

Check a proof on /compare and confirm the discovery origin is HTTPS. The
activation script checks local readiness and takes a snapshot. The public
domain and TLS still require verification after DNS propagation.

### Recovery

At 03:10 server time the backup unit takes an online SQLite snapshot, checks
integrity and copies each referenced font by its verified content hash. It
retains about two weeks of local snapshots under /var/backup/specimen. The
offsite Restic job includes completed snapshots. Its credentials were absent
during preparation. Verify an actual offsite restore before relying on it.

For recovery stop specimen and its backup timer, wait for active backups to
finish and move the existing catalog aside. Copy one complete snapshot to
/var/lib/specimen/catalog with owner specimen:specimen, directory mode 0700
and file mode 0600. Run validate as above, then start the service and timer
and verify a proof. Restoring can reactivate revoked keys, so review access
before exposing the site again. For a code rollback revert the application
pin and redeploy with a compatible catalog. Keep newer state until verified.

### Moist

stats.getmoist.dev shares the GPD process and SQLite snapshot, with its own
unlinked private site and administrator. Keep the /count browser allowlist in
services/caddy.nix synchronized with the registry in ducks/getmoist.dev.
Never use -link for this site. The site uses collect=18 (referrer and country)
on GoatCounter 2.6.0. Run sudo systemctl start goatcounter-gpd-snapshot before
maintenance and check snapshot.sqlite with SQLite integrity_check. The 02:50
local job is independent of Restic credentials. Restoring the entire live file
would rewind both brands. Always restore to staging first.
