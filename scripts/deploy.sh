#!/usr/bin/env bash
# Run from a clean main checkout after committing changes. No source is SCPed.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(git branch --show-current) == main ]] || { echo 'Deploy from main after merging the feature branch.' >&2; exit 1; }
[[ -z $(git status --porcelain) ]] || { echo 'Commit changes before deployment.' >&2; exit 1; }
revision=$(git rev-parse HEAD)
ssh_args=()
[[ ! -f "$HOME/.ssh/config" ]] || ssh_args=(-F "$HOME/.ssh/config")
git -c core.sshCommand="ssh ${ssh_args[*]}" push origin main
ssh "${ssh_args[@]}" "${POND_HOST:-pond}" "nix-shell -p git gnumake rsync --run 'set -eu; cd /home/ducks/pond-nix; test -z \"\$(git status --porcelain)\"; git fetch origin; git checkout main; git merge --ff-only origin/main; test \"\$(git rev-parse HEAD)\" = $revision; bash scripts/activate.sh'"
