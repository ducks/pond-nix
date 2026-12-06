{ config, pkgs, ... }:

let
  ci = import ./ci-settings.nix;
  bootstrapConfig = pkgs.writeText "pond-ci-bootstrap.json" (builtins.toJSON {
    api_url = "http://127.0.0.1:${toString ci.giteaPort}/api/v1";
    gitea_url = "https://${ci.giteaHost}";
    callback_url = "https://${ci.ciHost}/authorize";
    owner = ci.owner;
    application_name = ci.applicationName;
    gitea_command = [ "${pkgs.util-linux}/bin/runuser" "-u" config.services.gitea.user "--"
      "${config.services.gitea.package}/bin/gitea"
      "--work-path" config.services.gitea.stateDir
      "--config" "${config.services.gitea.stateDir}/custom/conf/app.ini" ];
    state_dir = "/var/lib/pond-ci-bootstrap";
    server_env = "/var/lib/woodpecker-server/env";
    agent_env = "/var/lib/woodpecker-agent/env";
  });
  bootstrap = pkgs.writeShellScriptBin "pond-bootstrap-ci" ''
    exec ${pkgs.python3}/bin/python3 ${../scripts/bootstrap-ci.py} --config ${bootstrapConfig} "$@"
  '';
  check = pkgs.writeShellScriptBin "pond-check-ci" ''
    set -eu
    ${pkgs.systemd}/bin/systemctl is-active --quiet gitea woodpecker-server woodpecker-agent-docker
    for url in \
      http://127.0.0.1:${toString ci.giteaPort}/api/v1/version \
      http://127.0.0.1:${toString ci.httpPort}/ \
      https://${ci.giteaHost}/api/v1/version \
      https://${ci.ciHost}/; do
      ${pkgs.curl}/bin/curl --retry 10 --retry-connrefused --retry-delay 1 \
        --connect-timeout 5 --max-time 10 --fail --silent --show-error --output /dev/null "$url"
    done
    echo "CI services and HTTP endpoints ready; verify login and a pipeline separately."
  '';
in
{
  # Note: Woodpecker has official NixOS modules in nixpkgs
  services.woodpecker-server = {
    enable = true;

    environment = {
      WOODPECKER_HOST = "https://${ci.ciHost}";
      WOODPECKER_SERVER_ADDR = "127.0.0.1:${toString ci.httpPort}";
      WOODPECKER_GRPC_ADDR = "127.0.0.1:${toString ci.grpcPort}";
      WOODPECKER_DATABASE_DATASOURCE = "/var/lib/woodpecker-server/woodpecker.sqlite";
      WOODPECKER_OPEN = "false";
      WOODPECKER_ADMIN = ci.owner;

      # Gitea integration
      WOODPECKER_GITEA = "true";
      WOODPECKER_GITEA_URL = "https://${ci.giteaHost}";
      # OAuth and agent credentials are provisioned by pond-ci-bootstrap.
    };

    environmentFile = "/var/lib/woodpecker-server/env";
  };

  services.woodpecker-agents.agents = {
    docker = {
      enable = true;
      extraGroups = [ "docker" ];
      environment = {
        WOODPECKER_SERVER = "127.0.0.1:${toString ci.grpcPort}";
        WOODPECKER_MAX_WORKFLOWS = "4";
        WOODPECKER_BACKEND = "docker";
      };
      environmentFile = [ "/var/lib/woodpecker-agent/env" ];
    };
  };

  environment.systemPackages = [ bootstrap check ];
  systemd.services.pond-ci-bootstrap = {
    description = "Provision CI credentials without rotating existing state";
    requires = [ "gitea.service" ];
    after = [ "gitea.service" ];
    before = [ "woodpecker-server.service" "woodpecker-agent-docker.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${bootstrap}/bin/pond-bootstrap-ci";
      UMask = "0077";
      TimeoutStartSec = 120;
    };
  };
  systemd.services.woodpecker-server = {
    requires = [ "pond-ci-bootstrap.service" ];
    after = [ "pond-ci-bootstrap.service" ];
  };
  systemd.services.woodpecker-agent-docker = {
    requires = [ "pond-ci-bootstrap.service" "docker.service" "woodpecker-server.service" ];
    after = [ "pond-ci-bootstrap.service" "docker.service" "woodpecker-server.service" ];
  };

  systemd.tmpfiles.rules = [ "d /var/backup/woodpecker 0700 root root -" ];
  systemd.services.woodpecker-backup = {
    description = "Consistent Woodpecker SQLite backup";
    serviceConfig.Type = "oneshot";
    script = ''
      set -eu
      umask 077
      test -f /var/lib/woodpecker-server/woodpecker.sqlite
      ${pkgs.sqlite}/bin/sqlite3 /var/lib/woodpecker-server/woodpecker.sqlite ".timeout 30000" ".backup '/var/backup/woodpecker/woodpecker.sqlite.tmp'"
      test "$(${pkgs.sqlite}/bin/sqlite3 /var/backup/woodpecker/woodpecker.sqlite.tmp 'PRAGMA integrity_check;')" = ok
      ${pkgs.coreutils}/bin/mv /var/backup/woodpecker/woodpecker.sqlite.tmp /var/backup/woodpecker/woodpecker.sqlite
    '';
  };
  services.restic.backups.offsite = {
    paths = [ "/var/backup/woodpecker" "/var/lib/pond-ci-bootstrap"
      "/var/lib/woodpecker-server/env" "/var/lib/woodpecker-agent/env" ];
    backupPrepareCommand = "${pkgs.systemd}/bin/systemctl start woodpecker-backup.service";
  };

  # Docker for Woodpecker agent. Pin to docker_29: the default (docker_28)
  # is EOL since Nov 2025 and nixpkgs marks it insecure, which fails the
  # build.
  virtualisation.docker.enable = true;
  virtualisation.docker.package = pkgs.docker_29;
}
