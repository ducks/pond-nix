{ pkgs, ... }:

# ROI: Return on Inference (github.com/ducks/roi). A developer activity
# research platform: collects public software engineering activity from
# GitHub and package registries, compares reporting periods, and
# publishes both individual reports and aggregate findings.
#
# Single Rust binary + SQLite. Templates, CSS and HTMX are compiled in,
# so the release is one binary packaged as roi.tar.gz. Update the pin:
#   ./scripts/update-service.sh roi ducks/roi
#
# Unlike the other services here, ROI needs a GitHub API token: GitHub
# allows 60 unauthenticated requests an hour, which is not enough to
# collect a single account. The token lives in /var/lib/roi/secrets.env,
# outside Git, and must be public-read only. ROI deliberately excludes
# private repository data, so granting private scope would be wrong as
# well as unnecessary.
#
# One-time bootstrap after the first activation:
#   sudo install -d -o roi -g roi -m 0750 /var/lib/roi
#   printf 'ROI_GITHUB_TOKEN=%s\n' "$TOKEN" \
#     | sudo install -o roi -g roi -m 0400 /dev/stdin /var/lib/roi/secrets.env
# Without it the site still serves; collection is disabled and says so.

let
  # Instance config, version-controlled and immutable. Mutable state is
  # the SQLite database in /var/lib/roi, referenced by absolute path.
  roiToml = pkgs.writeText "roi.toml" ''
    database = "/var/lib/roi/roi.db"
    user_agent = "roi/1.0 (+https://return-on-inference.dev)"

    # crates.io and RubyGems expose owner listings; npm needs an explicit
    # identity mapping before it attributes anything; PyPI has no
    # maintainer-to-projects API and reports as unsupported until
    # manifest discovery is implemented.
    sources = ["github", "crates.io", "npm", "pypi", "rubygems"]

    default_baseline = 2025
    default_comparison = 2026

    # Bounded so one large account cannot saturate the API budget.
    max_concurrency = 4

    # Documented thresholds, reported alongside the metrics they govern.
    maintenance_commit_threshold = 3
    language_byte_threshold = 0.05
  '';

  roi = pkgs.stdenv.mkDerivation {
    pname = "roi";
    version = "20261210.0.2";

    src = pkgs.fetchzip {
      url = "https://github.com/ducks/roi/releases/download/v20261210.0.2/roi.tar.gz";
      # Bumped automatically by scripts/update-service.sh.
      hash = "sha256-kAY7e/Z6O6BMmvrdwKFnb6zVCCcCtOzl0hU9FdG5WOg=";
      stripRoot = false;
    };

    nativeBuildInputs = [ pkgs.autoPatchelfHook ];
    buildInputs = [ pkgs.stdenv.cc.cc.lib ];

    installPhase = ''
      install -Dm755 roi "$out/bin/roi"
    '';
  };
in
{
  users.users.roi = {
    isSystemUser = true;
    group = "roi";
    home = "/var/lib/roi";
    createHome = true;
  };
  users.groups.roi = { };

  systemd.services.roi = {
    description = "ROI - Return on Inference";
    # Collection reaches several public APIs on startup, so wait for
    # routable networking rather than just the interface.
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    restartTriggers = [ roi roiToml ];

    serviceConfig = {
      Type = "simple";
      User = "roi";
      Group = "roi";
      WorkingDirectory = "/var/lib/roi";
      StateDirectory = "roi";

      # The GitHub token, and the only secret. Absent on a first boot,
      # which disables collection without taking the site down.
      EnvironmentFile = "-/var/lib/roi/secrets.env";

      # One worker. The binding constraint is the GitHub API quota, not
      # concurrency: more workers shorten wall-clock time without
      # raising how much can be collected per hour.
      ExecStart =
        "${roi}/bin/roi --config ${roiToml} serve --bind 127.0.0.1:3011 --workers 1";

      Restart = "on-failure";
      RestartSec = "2s";

      # A collection job holds a time-bounded lease, so an interrupted
      # job becomes claimable again rather than stranded. Allow it to
      # finish in-flight HTTP work first.
      TimeoutStopSec = "30s";

      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      ReadWritePaths = [ "/var/lib/roi" ];
    };
  };

  # Available for CLI use on the server: `roi research summary`,
  # `roi jobs list`, and `roi jobs exclude <login>` to honour a removal
  # request.
  environment.systemPackages = [ roi ];
}
