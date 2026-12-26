#!/usr/bin/env bash
# Executes on Pond from the Git checkout, never from locally copied source.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(hostname) == pond ]] || { echo 'This command must run on Pond.' >&2; exit 1; }
[[ -z $(git status --porcelain) ]] || { echo 'Pond checkout has uncommitted changes.' >&2; exit 1; }
revision=$(git rev-parse HEAD)
backup="/var/backups/nixos-${revision:0:12}-$(date -u +%Y%m%dT%H%M%SZ)"
sudo mkdir -p /var/backups
sudo cp -a /etc/nixos "$backup"
# This checkout excludes hardware-configuration.nix; retain the host-specific file.
while IFS= read -r file; do
  sudo install -D -m 0644 "$file" "/etc/nixos/$file"
done < <(git ls-files '*.nix')
sudo install -D -m 0644 scripts/bootstrap-ci.py /etc/nixos/scripts/bootstrap-ci.py
sudo nixos-rebuild build
sudo nixos-rebuild switch
if systemctl is-active --quiet docker-highinference; then
  curl --retry 15 --retry-connrefused --retry-delay 1 --fail --silent http://127.0.0.1:3067/readyz
  sudo systemctl start highinference-backup.service
fi
if systemctl cat docker-shadow-tower.service >/dev/null 2>&1; then
  systemctl is-active --quiet docker-shadow-tower
  curl --retry 15 --retry-connrefused --retry-delay 1 --fail --silent \
    --output /dev/null http://127.0.0.1:3068/state
  test "$(curl --silent --output /dev/null --write-out '%{http_code}' \
    --request POST http://127.0.0.1:3068/control/reset)" = 403
  sudo systemctl start shadow-tower-backup.service
fi
if systemctl cat docker-doi.service >/dev/null 2>&1; then
  systemctl is-active --quiet docker-doi
  curl --retry 15 --retry-connrefused --retry-delay 1 --fail --silent \
    --output /dev/null http://127.0.0.1:3069/healthz
  test "$(curl --silent --output /dev/null --write-out '%{http_code}' \
    http://127.0.0.1:3069/inbox)" = 401
  sudo systemctl start doi-backup.service
fi
if systemctl cat cutting-floor.service >/dev/null 2>&1; then
  systemctl is-active --quiet cutting-floor
  curl --retry 15 --retry-connrefused --retry-delay 1 --fail --silent \
    --output /dev/null http://127.0.0.1:3070/health
  sudo systemctl start cutting-floor-backup.service
fi
if systemctl cat specimen.service >/dev/null 2>&1; then
  systemctl is-active --quiet specimen.service
  curl --retry 15 --retry-connrefused --retry-delay 1 --fail --silent \
    --output /dev/null http://127.0.0.1:3012/readyz
  sudo systemctl start specimen-backup.service
fi
/run/current-system/sw/bin/pond-check-ci
sudo systemctl start woodpecker-backup.service
printf '\nActivated Git revision %s; previous config: %s\n' "$revision" "$backup"
