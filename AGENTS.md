# Working on Pond

Pond is the NixOS VPS at SSH alias `pond` (199.68.196.244), serving several live
sites. Read README.md and the relevant service modules before changing anything.
The repository is the source of truth for services, Caddy routes and backup paths.
Do not leave a deployment represented only by hand-written files on the server.

## Git and worktrees

- Primary checkout: `~/dev/pond-nix`; worktrees: `~/dev/pond-nix-wt/<name>`.
- Start a feature branch from current main. Preserve unrelated work and branches.
- When deploying, commit the reviewed configuration, merge it into main and push
  main as part of completing the deployment. Verify the remote commit. Clearly
  report any remaining difference between the repository and the live server.
- Code preparation does not require deployment. Deploy when the user requests it;
  that request covers the necessary service activation and focused DNS changes.

## Adding or updating a service

1. Inspect live `/etc/nixos` and the existing module conventions. Check listeners
   and available disk/RAM. Do not assume the local checkout includes live changes.
2. Add `services/<name>.nix` and its import in `configuration.nix`. Declare users,
   persistent state, startup/restart behavior and loopback binding. Route public
   traffic through Caddy. Keep credentials outside Git and command output.
3. Pin the deployable package or container version and hash. Provision any required
   artifact before activation. Record one-time bootstrap commands in README.md or
   application deployment docs; do not repeat initial database imports on upgrades.
4. Include state in the backup plan. Use a consistent SQLite backup before copying
   WAL databases. Adding a restic path does not mean offsite backups work: check
   credentials exist without reading them, and verify a restore independently.
5. Push the committed configuration, then fetch/pull that exact revision into
   Pond's Git checkout. Deploy from that checkout; do not SCP source files from
   the development machine. Back up the live configuration/database and preserve
   hardware-configuration.nix and unrelated edits. Obtain application artifacts
   from a pinned release or build them from the corresponding Git revision.
6. Run `sudo nixos-rebuild build` on Pond before `sudo nixos-rebuild switch`.
   Resolve evaluation errors rather than permitting insecure packages. Pond already
   selects Docker 29 in woodpecker.nix; use the configured package or docker_29
   rather than the older pkgs.docker default, and avoid duplicate package settings.
7. Verify systemd, loopback HTTP, public DNS/TLS, key pages/API, persistent state
   and the backup job. Record rollback details. Complete the Git merge/push.

`ssh pond` is the normal entry point. If the local system SSH configuration has
bad permissions, `ssh -F ~/.ssh/config pond` uses the existing user configuration
without changing system files or disabling host-key checks.

## Adding GoatCounter analytics

- Add one entry to `services/goatcounter-instances.nix`: unique name, unused port,
  workDir, dbPath, vhosts and dnsRecords. This feeds systemd services, Caddy routes
  and the DNS helper automatically; do not duplicate those definitions.
- Add the state directory to `services/backups.nix`.
- Inspect existing DNS with `~/dev/namecom-cli/namecom list DOMAIN`, then add only
  the requested stats record. Do not run the all-domains DNS helper for one site.
- After activation, provision the GoatCounter site/user once with
  `goatcounter db create site`; inspect its help for the installed version. Keep
  the dashboard private, use a unique password stored securely, and give the user
  its location without printing it. Never commit passwords or tokens.
- Add the site's `data-goatcounter="https://stats.DOMAIN/count"` and async
  `src="https://stats.DOMAIN/count.js"` script to the application. Prefer enabling
  tracking only for the production origin. Do not count HTMX filter fragments as
  fresh page views unless explicitly intended.
- Verify HTTPS, script delivery, a real browser count and the saved hit. Document
  the dashboard URL, login identity and backup status. Do not claim login verified
  unless it was actually tested.

## Scope and cleanup

Keep OS release upgrades separate from application deployments unless requested.
Do not change system.stateVersion as a routine upgrade step. Explain temporary
restore directories before cleanup; delete only artifacts created for that check,
never live state or retained backups. Avoid printing secrets from environment,
service configurations, logs or credential files.

## Deployment command

After merging into a clean local main, run `make deploy`. It pushes main, pulls
that exact revision into `/home/ducks/pond-nix`, then runs the checked-in
`scripts/activate.sh`. Activation backs up `/etc/nixos`, installs tracked Nix
configuration from the server checkout, builds, switches and checks High Inference.
The host-specific hardware configuration is retained. A dirty checkout or revision
mismatch stops deployment. Review live drift before invoking the command.

### Manual equivalent and application releases

`make copy` copies this checkout into `/etc/nixos`; `make switch` activates it.
Run them on Pond from `/home/ducks/pond-nix`, after pulling the exact committed
revision, comparing tracked Nix files with `/etc/nixos`, and running `make backup`.
Run `sudo nixos-rebuild build` between copy and switch. Preserve the untracked
host-specific hardware configuration. `make deploy` automates this sequence and
adds service checks; prefer it for repeatability. A comparison is a read-only
sanity check, not evidence that live drift exists.

For application updates, merge feature branches locally with `--no-ff` and push
main; feature-branch pushes are unnecessary. Use the application's `make release`
flow to publish versioned artifacts, then pin their version and hash here. If a
version bump/tag already completed, resume the remaining release steps without
recreating or moving a published tag. Keep unrelated, not-yet-deployed main
changes visible in the deployment summary.
