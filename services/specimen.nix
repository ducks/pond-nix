{ pkgs, ... }:

let
  domain = "fontspecimen.design";
  listen = "127.0.0.1:3012";
  state = "/var/lib/specimen";
  storage = "${state}/catalog";
  rev = "913f8842801bf94586710d2b90ae7f72985cb235";
  src = builtins.fetchTarball {
    name = rev;
    url = "https://codeload.github.com/ducks/specimen/tar.gz/${rev}";
    sha256 = "sha256-r1Z5W8+2JzI9cImigYBMOWJCNGH3uRF9BGeZjsbJqtY=";
  };
  specimen = pkgs.rustPlatform.buildRustPackage {
    pname = "specimen";
    version = (builtins.fromTOML (builtins.readFile "${src}/Cargo.toml")).package.version;
    inherit src;
    cargoLock.lockFile = "${src}/Cargo.lock";
    nativeBuildInputs = [ pkgs.cmake ];
    dontUseCmakeConfigure = true;
    # Keep the build within the shared host's memory budget.
    preBuild = "NIX_BUILD_CORES=2";
    postInstall = ''
      test "$("$out/bin/specimen" --version)" = "specimen $version"
    '';
  };
  bin = "${specimen}/bin/specimen";
  # Only the redistributable demo faces belong in the Nix store.
  settings = directory: pkgs.writeText "specimen.toml" ''
    origin = "https://${domain}"
    listen = "${listen}"
    trusted_proxy = "127.0.0.1"
    name = "Specimen Type Library"
    website = "https://github.com/ducks/specimen"
    storage = "${directory}"

    [limits]
    characters = 180
    distinct = 70
    size = 144
    width = 1600
    height = 800
    pixels = 1000000
    features = ["kern", "liga"]
    per_minute = 30
    key_per_minute = 120
    global_per_minute = 240
    reads_per_minute = 180
    jobs = 2
    timeout_ms = 3000
    ttl_seconds = 90
    cache_bytes = 16777216
    warnings = true
    watermark = ""
  '';
  configFile = settings storage;
  staging = "${state}/initial";
in
{
  users.groups.specimen = { };
  users.users.specimen = {
    isSystemUser = true;
    group = "specimen";
    home = state;
  };
  environment.systemPackages = [ specimen ];
  environment.etc."specimen.toml".source = configFile;

  systemd.services.specimen = {
    description = "Specimen Type Library and proof API";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    restartTriggers = [ configFile ];
    preStart = ''
      set -eu
      if [ ! -e "${storage}" ]; then
        # Publish a complete catalog atomically. A failed seed can be resumed.
        (cd ${src} && BIN=${bin} CONFIG=${settings staging} ${pkgs.runtimeShell} examples/seed.sh)
        ${bin} --config ${settings staging} validate
        mv -T "${staging}" "${storage}"
      fi
      test -s "${storage}/catalog.sqlite"
      ${bin} --config ${configFile} validate
    '';
    serviceConfig = {
      User = "specimen";
      Group = "specimen";
      StateDirectory = "specimen";
      StateDirectoryMode = "0700";
      WorkingDirectory = state;
      UMask = "0077";
      ExecStart = "${bin} --config ${configFile} serve";
      Restart = "on-failure";
      RestartSec = "5s";
      MemoryMax = "512M";
      TasksMax = 64;
      LimitCORE = 0;
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      IPAddressDeny = "any";
      IPAddressAllow = "localhost";
    };
  };

  services.caddy.virtualHosts."${domain}" = {
    # Proof URLs are bearer credentials.
    logFormat = null;
    extraConfig = ''
      log_skip
      request_body {
        max_size 16384
      }
      reverse_proxy ${listen} {
        header_up X-Specimen-Client-IP {http.request.remote.host}
      }
    '';
  };

  systemd.tmpfiles.rules = [
    "d /var/backup/specimen 0700 specimen specimen -"
  ];
  systemd.services.specimen-backup = {
    description = "Consistent Specimen catalog and font snapshot";
    path = [ pkgs.coreutils pkgs.sqlite pkgs.findutils ];
    serviceConfig = {
      Type = "oneshot";
      User = "specimen";
      Group = "specimen";
      UMask = "0077";
      ProtectSystem = "strict";
      ReadWritePaths = [ "/var/backup/specimen" ];
      PrivateNetwork = true;
      NoNewPrivileges = true;
    };
    script = ''
      set -eu
      umask 077
      cd /var/backup/specimen
      tmp=$(mktemp -d .pending-XXXXXXXX)
      trap 'rm -rf "$tmp"' EXIT
      sqlite3 -readonly ${storage}/catalog.sqlite ".timeout 10000" ".backup '$tmp/catalog.sqlite'"
      test "$(sqlite3 -readonly "$tmp/catalog.sqlite" 'PRAGMA integrity_check')" = ok
      # Imported blobs are immutable. Copy only those in the SQLite snapshot.
      sqlite3 -readonly "$tmp/catalog.sqlite" \
        'SELECT DISTINCT value FROM families, json_each(families.files)' > "$tmp/files"
      while read -r file; do
        [[ $file =~ ^[0-9a-f]{64}$ ]]
        cp --no-dereference "${storage}/$file" "$tmp/$file"
        test ! -L "$tmp/$file"
        echo "$file  $tmp/$file" | sha256sum --check --status
      done < "$tmp/files"
      rm "$tmp/files"
      mv -T "$tmp" "$(date -u +%Y%m%dT%H%M%S)-''${tmp##*-}"
      trap - EXIT
      find . -mindepth 1 -maxdepth 1 -type d -name '20*' -mtime +14 -exec rm -rf -- {} +
    '';
  };
  systemd.timers.specimen-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig = { OnCalendar = "*-*-* 03:10:00"; Persistent = true; };
  };
  services.restic.backups.offsite = {
    paths = [ "/var/backup/specimen" ];
    exclude = [ "/var/backup/specimen/.pending-*" ];
  };
}
