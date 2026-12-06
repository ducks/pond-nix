# Public deployment settings shared by Gitea, Caddy and CI bootstrap. No secrets.
{
  giteaHost = "code.jakegoldsborough.com";
  ciHost = "ci.jakegoldsborough.com";
  owner = "ducks";
  applicationName = "Pond Woodpecker";
  giteaPort = 3001;
  httpPort = 8000;
  grpcPort = 9000;
}
