{ pkgs, lib, ... }:
let
  host = "cutting-floor.theshowrunner.dev";
  bind = "127.0.0.1:3070";
  storage = "/var/lib/cutting-floor";
  backup = "/var/backup/cutting-floor";
  settings = (pkgs.formats.toml {}).generate "cutting-floor.toml" {
    public_url = "https://${host}";
    base_path = "";
    featured_studio = "moist";
    inherit bind storage;
    theme = "light";
    execution = false;
    max_jobs = 2;
    timeout_seconds = 30;
  };
  # Unpublished local build. Import the verified archive before building on Pond.
  date = "20261226";
  sequence = 0;
  version = date + lib.optionalString (sequence > 0) ".${toString sequence}";
  cargoVersion = "${date}.${toString sequence}.0";
  archive = pkgs.requireFile {
    name = "cutting-floor-${version}-x86_64-unknown-linux-gnu.tar.gz";
    sha256 = "sha256-6agTHplVWlp2Nb70JVlQps37fauG52Xn45wj7lQv8d8=";
    message = "Provision the pinned Cutting Floor archive as documented in README.md.";
  };
  app = pkgs.stdenv.mkDerivation {
    pname = "cutting-floor";
    inherit version;
    src = archive;
    nativeBuildInputs = [ pkgs.autoPatchelfHook ];
    buildInputs = [ pkgs.stdenv.cc.cc.lib pkgs.zlib ];
    installPhase = ''
      install -Dm755 cutting-floor "$out/bin/cutting-floor"
    '';
    doInstallCheck = true;
    installCheckPhase = ''
      test "$("$out/bin/cutting-floor" --version)" = "cutting-floor ${cargoVersion}"
    '';
    meta.platforms = [ "x86_64-linux" ];
  };
in {
  # requireFile classifies unpublished archives as unfree. Scope this to our pin.
  nixpkgs.config.allowUnfreePredicate = pkg: pkg.name == "cutting-floor-${version}-x86_64-unknown-linux-gnu.tar.gz";
  # Keep the private input available for rebuilds after garbage collection.
  system.extraDependencies = [ archive ];
  environment.systemPackages = [ app ];
  environment.etc."cutting-floor.toml".source = settings;
  users.groups.cutting-floor = {};
  users.users.cutting-floor = {
    isSystemUser = true;
    group = "cutting-floor";
    home = storage;
  };
  systemd.services.cutting-floor = {
    description = "The Cutting Floor production forge";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = "${app}/bin/cutting-floor -c ${settings} serve";
      User = "cutting-floor";
      Group = "cutting-floor";
      StateDirectory = "cutting-floor";
      StateDirectoryMode = "0700";
      WorkingDirectory = storage;
      UMask = "0077";
      Restart = "on-failure";
      RestartSec = 5;
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" ];
      IPAddressDeny = "any";
      IPAddressAllow = "localhost";
      MemoryMax = "768M";
    };
  };
  services.caddy.virtualHosts."${host}".extraConfig = ''
    encode zstd gzip
    reverse_proxy ${bind}
  '';

  systemd.tmpfiles.rules = [ "d ${backup} 0700 root root -" ];
  systemd.services.cutting-floor-backup = {
    description = "Snapshot and check The Cutting Floor SQLite database";
    after = [ "cutting-floor.service" ];
    serviceConfig.Type = "oneshot";
    script = ''
      set -eu
      umask 077
      tmp=$(mktemp ${backup}/floor.sqlite.XXXXXX)
      trap 'rm -f "$tmp"' EXIT
      ${pkgs.sqlite}/bin/sqlite3 -readonly ${storage}/floor.sqlite ".timeout 10000" ".backup '$tmp'"
      test "$(${pkgs.sqlite}/bin/sqlite3 -readonly "$tmp" 'PRAGMA integrity_check')" = ok
      mv "$tmp" ${backup}/floor.sqlite
    '';
  };
  systemd.timers.cutting-floor-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig = { OnCalendar = "*-*-* 03:05:00"; Persistent = true; };
  };
  services.restic.backups.offsite.paths = [
    backup
    "${storage}/repos"
    "${storage}/archives"
    "${storage}/drafts"
  ];
}
