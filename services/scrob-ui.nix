{ config, pkgs, ... }:

let
  # Fetch pre-built scrob-ui from GitHub releases
  scrob-ui = pkgs.stdenv.mkDerivation rec {
    pname = "scrob-ui";
    version = "20261208.0.2";

    src = pkgs.fetchzip {
      url = "https://github.com/ducks/scrob-ui/releases/download/v${version}/scrob-ui.tar.gz";
      hash = "sha256-fnAYXB9jtD9tTFkVNHPz7bZ4AqnkmSeX2sKxtcngh40=";
      stripRoot = false;
    };

    installPhase = ''
      mkdir -p $out
      cp -r * $out/
    '';
  };

in {
  # Create directory for scrob-ui static files
  systemd.tmpfiles.rules = [
    "d /var/www/scrob-ui 0755 caddy caddy -"
  ];

  # Copy scrob-ui files to /var/www/scrob-ui on activation
  system.activationScripts.scrob-ui = ''
    mkdir -p /var/www/scrob-ui
    rm -rf /var/www/scrob-ui/*
    cp -r ${scrob-ui}/* /var/www/scrob-ui/
    chown -R caddy:caddy /var/www/scrob-ui
  '';
}
