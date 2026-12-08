{ config, pkgs, ... }:

let ci = import ./ci-settings.nix; in
{
  services.gitea = {
    enable = true;

    settings = {
      server = {
        DOMAIN = ci.giteaHost;
        ROOT_URL = "https://${ci.giteaHost}/";
        HTTP_PORT = ci.giteaPort;
        HTTP_ADDR = "127.0.0.1";
      };

      # Allow only the CI destination in addition to ordinary external webhooks.
      webhook.ALLOWED_HOST_LIST = "external,${ci.ciHost}";

      service = {
        DISABLE_REGISTRATION = true;
      };

      database = {
        TYPE = "postgres";
        HOST = "localhost";
        NAME = "gitea";
        USER = "gitea";
      };
    };

    # Gitea will automatically:
    # - Create the database
    # - Run migrations
    # - Manage systemd service
    # - Handle updates
  };

  # PostgreSQL for Gitea
  services.postgresql = {
    enable = true;
    ensureDatabases = [ "gitea" ];
    ensureUsers = [{
      name = "gitea";
      ensureDBOwnership = true;
    }];
  };
}
