{ pkgs, ... }:
let
  image = "shadow-tower:20261130.0.0";
  archive = pkgs.fetchurl {
    url = "https://github.com/ducks/shadow-tower/releases/download/v20261130.0.0/shadow-tower-20261130.0.0.tar.gz";
    hash = "sha256-CLQfgG8JlnwiEWufgC2JdVhUuI1z7fkoWVOgKataRQU=";
  };
in {
  users.groups.shadow-tower.gid = 10002;
  users.users.shadow-tower = {
    isSystemUser = true;
    uid = 10002;
    group = "shadow-tower";
  };
  systemd.tmpfiles.rules = [
    "d /var/lib/shadow-tower 0750 shadow-tower shadow-tower -"
    "d /var/lib/shadow-tower-secrets 0700 root root -"
    "d /var/backup/shadow-tower 0700 root root -"
  ];
  systemd.services.shadow-tower-image = {
    description = "Load the pinned Shadow Tower image";
    requires = [ "docker.service" ];
    after = [ "docker.service" ];
    serviceConfig.Type = "oneshot";
    serviceConfig.RemainAfterExit = true;
    script = ''
      ${pkgs.docker_29}/bin/docker load -i ${archive}
      test "$(${pkgs.docker_29}/bin/docker image inspect ${image} --format '{{.Id}}')" = sha256:48c5a3dad7c3c3d8b3c88e81d98e58a0adf1ff61ac99668d826751a82aa72d78
    '';
  };
  virtualisation.oci-containers.containers.shadow-tower = {
    inherit image;
    ports = [ "127.0.0.1:3068:8080" ];
    volumes = [ "/var/lib/shadow-tower:/app/data" ];
    environmentFiles = [ "/var/lib/shadow-tower-secrets/environment" ];
    environment = {
      SHADOW_LISTEN = "0.0.0.0:8080";
      SHADOW_ALLOW_REMOTE = "1";
      SHADOW_VIEW_ONLY = "1";
      SHADOW_DATA_DIR = "/app/data";
      SHADOW_TELEMETRY = "departure";
      SHADOW_TAXI_DEMO = "configured";
      SHADOW_CIRCUIT = "1";
      SHADOW_LANDING = "1";
      SHADOW_ARRIVAL_TAXI = "1";
      SHADOW_BROADCAST_INTERVAL_SECONDS = "3600";
      SHADOW_BROADCAST_LIVE_TIMEOUT_SECONDS = "900";
      SHADOW_LLM_ENDPOINT = "https://openrouter.ai/api/v1/chat/completions";
      SHADOW_LLM_MODEL = "particle-ai/particle-1";
      SHADOW_LLM_MAX_TOKENS = "1024";
      SHADOW_DEPARTURE_STEP_SECONDS = "5";
      SHADOW_ASSESS_SECONDS = "5";
      SHADOW_RADIO_INTERVAL_SECONDS = "3";
      SHADOW_TTS_PROVIDER = "none";
      RUST_LOG = "info";
    };
    extraOptions = [
      "--pull=never" "--cap-drop=ALL" "--security-opt=no-new-privileges"
      "--read-only" "--tmpfs=/tmp:rw,noexec,nosuid,size=16m"
      "--memory=384m" "--cpus=0.5" "--pids-limit=128"
      "--log-opt=max-size=10m" "--log-opt=max-file=3"
    ];
  };
  systemd.services.docker-shadow-tower = {
    requires = [ "shadow-tower-image.service" ];
    after = [ "shadow-tower-image.service" ];
  };
  services.caddy.virtualHosts."shadowtower.dev".extraConfig = ''
    @controls path /control /control/*
    respond @controls 403
    @writes not method GET HEAD
    respond @writes 405
    encode zstd gzip
    header {
      X-Content-Type-Options nosniff
      Referrer-Policy no-referrer
      X-Frame-Options DENY
    }
    reverse_proxy 127.0.0.1:3068 {
      flush_interval -1
    }
  '';
  systemd.services.shadow-tower-backup = {
    description = "Consistent Shadow Tower SQLite and recording backup";
    serviceConfig.Type = "oneshot";
    path = [ pkgs.coreutils pkgs.sqlite ];
    script = ''
      set -eu
      umask 077
      backup=$(mktemp -d /var/backup/shadow-tower/.pending-XXXXXXXX)
      trap 'rm -rf "$backup"' EXIT
      sqlite3 /var/lib/shadow-tower/flights.sqlite3 ".backup '$backup/flights.sqlite3'"
      test "$(sqlite3 "$backup/flights.sqlite3" 'PRAGMA integrity_check;')" = ok
      for name in broadcast-bootstrap.json broadcast-session.json session.json derived-session.json audio; do
        if test -e "/var/lib/shadow-tower/$name"; then
          cp -a "/var/lib/shadow-tower/$name" "$backup/$name"
        fi
      done
      mv "$backup" "/var/backup/shadow-tower/$(date -u +%Y%m%dT%H%M%S)-''${backup##*-}"
      trap - EXIT
    '';
  };
  systemd.timers.shadow-tower-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig = { OnCalendar = "*-*-* 03:10:00"; Persistent = true; };
  };
  services.restic.backups.offsite.paths = [ "/var/backup/shadow-tower" ];
}
