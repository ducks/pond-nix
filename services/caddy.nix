{ config, lib, pkgs, ... }:

let
  ci = import ./ci-settings.nix;
  instances = import ./goatcounter-instances.nix;
  goatcounterVirtualHosts = lib.listToAttrs (lib.concatMap (instance:
    map (vhost: {
      name = vhost;
      value = {
        extraConfig = lib.optionalString (vhost == "stats.getmoist.dev") ''
          log_skip
          @foreign {
            path /count /count/
            not header_regexp Origin ^https://((research|dryrun|scrapyard|berth|tributary|everyware|bpm|majakka|yhteys|freenet)[.])?getmoist[.]dev$
            not header_regexp Referer ^https://((research|dryrun|scrapyard|berth|tributary|everyware|bpm|majakka|yhteys|freenet)[.])?getmoist[.]dev/
          }
          respond @foreign 403
        '' + ''
          reverse_proxy localhost:${toString instance.port}
        '';
      };
    }) instance.vhosts
  ) instances);
in

{
  systemd.tmpfiles.rules = [
    "d /var/log/crawltrap 0700 caddy caddy -"
    "d /var/www/crawltrap 0755 caddy caddy -"
  ];

  services.caddy = {
    enable = true;

    virtualHosts = {
      # Public experiment site; private access logs, with request data minimized.
      "crawl.jakegoldsborough.com" = {
        extraConfig = ''
          root * /var/www/crawltrap
          log_append experiment_path {http.request.uri.path}
          log_append experiment_user_agent {http.request.header.User-Agent}
          log_append experiment_referer {http.request.header.Referer}
          log {
            output file /var/log/crawltrap/access.jsonl {
              roll_size 10MiB
              roll_keep 14
              roll_keep_for 336h
            }
            format filter {
              request>uri delete
              request>headers delete
              request>remote_port delete
              request>client_ip delete
              resp_headers delete
            }
          }
          file_server
        '';
      };

      "${ci.giteaHost}" = {
        extraConfig = ''
          reverse_proxy 127.0.0.1:${toString ci.giteaPort}
        '';
      };

      # ROI: Return on Inference (see services/roi.nix). Caddy sets
      # X-Forwarded-For, which ROI uses to identify a client for rate
      # limiting; without it every visitor shares one bucket.
      "return-on-inference.dev" = {
        extraConfig = ''
          reverse_proxy localhost:3011
        '';
      };

      "www.return-on-inference.dev" = {
        extraConfig = ''
          redir https://return-on-inference.dev{uri} permanent
        '';
      };

      # albo curated directory (see services/albo.nix)
      "albo.jakegoldsborough.com" = {
        extraConfig = ''
          reverse_proxy localhost:3010
        '';
      };

      "${ci.ciHost}" = {
        extraConfig = ''
          reverse_proxy 127.0.0.1:${toString ci.httpPort}
        '';
      };

      "scrob.jakegoldsborough.com" = {
        extraConfig = ''
          reverse_proxy localhost:3002
        '';
      };

      "ui.scrob.jakegoldsborough.com" = {
        extraConfig = ''
          root * /var/www/scrob-ui
          encode gzip
          # Metadata is in the initial HTML, including for non-JS preview bots.
          @scrobHome path /
          handle @scrobHome {
            rewrite * /index.html
            file_server
          }
          @scrobservationsLanding path /scrobservations /scrobservations/
          handle @scrobservationsLanding {
            rewrite * /scrobservations/index.html
            file_server
          }
          handle /scrobservations/* {
            header X-Robots-Tag "noindex, nofollow, noarchive"
            header Referrer-Policy "no-referrer"
            header Cache-Control "no-store"
            try_files {path} /scrobservations/shared.html
            file_server
          }
          handle {
            try_files {path} /profile.html
            file_server
          }
        '';
      };

      "cfgs.dev" = {
        extraConfig = ''
          reverse_proxy localhost:3003
        '';
      };

      "beanledger.coffee" = {
        extraConfig = ''
          reverse_proxy localhost:3004
        '';
      };

      "isitreal.estate" = {
        extraConfig = ''
          reverse_proxy localhost:3005
        '';
      };

      "schrodingers.life" = {
        extraConfig = ''
          encode zstd gzip
          reverse_proxy localhost:3006

          header {
            X-Content-Type-Options nosniff
            Referrer-Policy no-referrer
            X-Frame-Options DENY
          }
        '';
      };
    } // goatcounterVirtualHosts;

    # Caddy automatically:
    # - Manages Let's Encrypt certificates
    # - Handles renewal
    # - Reloads configuration
  };
}
