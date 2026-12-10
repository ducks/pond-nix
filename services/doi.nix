# Authorized synthetic Discord workspace; runtime credentials/configuration stay outside Nix.
{ pkgs, ... }:
let
  image = "discord-operational-inbox:0.1.1";
  archive = pkgs.fetchurl {
    url = "https://github.com/ducks/discord-operational-inbox/releases/download/v0.1.1/discord-operational-inbox-0.1.1.tar.gz";
    hash = "sha256-hEB+ulRMsXYa89MW5uO6D65yWVwgE85RHKDfof4/TZw=";
  };
in {
  users.groups.doi.gid = 10003;
  users.users.doi = {
    isSystemUser = true;
    uid = 10003;
    group = "doi";
  };
  systemd.tmpfiles.rules = [
    "d /var/lib/doi 0750 doi doi -"
    "d /var/lib/doi-secrets 0700 doi doi -"
    "d /var/backup/doi 0700 root root -"
  ];
  systemd.services.doi-image = {
    description = "Load the pinned Discord Operational Inbox image";
    requires = [ "docker.service" ];
    after = [ "docker.service" ];
    serviceConfig.Type = "oneshot";
    serviceConfig.RemainAfterExit = true;
    script = ''
      ${pkgs.docker_29}/bin/docker load -i ${archive}
      # Pond uses the classic image store: verify the config digest from the checked archive.
      test "$(${pkgs.docker_29}/bin/docker image inspect ${image} --format '{{.Id}}')" = sha256:99f34df26d338d26576cdb0e8b0f892b111dc419d54771f96e39d1b92601a2a8
    '';
  };
  virtualisation.oci-containers.containers.doi = {
    inherit image;
    ports = [ "127.0.0.1:3069:3000" ];
    volumes = [
      "/var/lib/doi:/app/data"
      "/var/lib/doi-secrets:/run/doi-secrets:ro"
      "/var/lib/doi-secrets/config.toml:/app/config/local.toml:ro"
    ];
    environmentFiles = [ "/var/lib/doi-secrets/environment" ];
    environment.RUST_LOG = "discord_operational_inbox=info";
    extraOptions = [
      "--pull=never" "--user=10003:10003" "--init"
      "--cap-drop=ALL" "--security-opt=no-new-privileges"
      "--read-only" "--tmpfs=/tmp:rw,noexec,nosuid,size=32m"
      "--memory=512m" "--cpus=0.5" "--pids-limit=128"
    ];
  };
  systemd.services.docker-doi = {
    requires = [ "doi-image.service" ];
    after = [ "doi-image.service" ];
  };
  services.caddy.virtualHosts."doi.gnarlyvoid.com".extraConfig = ''
    encode zstd gzip
    reverse_proxy 127.0.0.1:3069 {
      flush_interval -1
    }
  '';
  systemd.services.doi-backup = {
    description = "Consistent Discord Operational Inbox SQLite backup";
    serviceConfig.Type = "oneshot";
    path = [ pkgs.coreutils pkgs.findutils pkgs.sqlite ];
    script = ''
      set -eu
      umask 077
      snapshot=$(mktemp -d /var/backup/doi/.pending-XXXXXXXX)
      trap 'rm -rf "$snapshot"' EXIT
      sqlite3 /var/lib/doi/inbox.sqlite ".backup '$snapshot/inbox.sqlite'"
      test "$(sqlite3 "$snapshot/inbox.sqlite" 'PRAGMA integrity_check;')" = ok
      mv "$snapshot" "/var/backup/doi/$(date -u +%Y%m%dT%H%M%S)-''${snapshot##*-}"
      trap - EXIT
      # Keep two weeks of completed local snapshots. Never prune live state.
      find /var/backup/doi -mindepth 1 -maxdepth 1 -type d -name '20*' -mtime +14 -exec rm -rf -- {} +
    '';
  };
  systemd.timers.doi-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig = { OnCalendar = "*-*-* 03:20:00"; Persistent = true; };
  };
  services.restic.backups.offsite.paths = [ "/var/backup/doi" ];
}
