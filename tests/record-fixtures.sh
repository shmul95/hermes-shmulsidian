#!/usr/bin/env bash
# Re-record the existing-consumer fixtures. Run ONLY against the commit whose
# behaviour is to be preserved (origin/main before this change).
set -euo pipefail
cd "$(dirname "$0")/.."
ev() { nix eval --impure --json --expr "(import ./tests/fingerprint.nix { flake = builtins.getFlake (toString ./.); }).$1"; }
ev default | jq -S . > tests/fixtures/default-module-main.json
ev hm | jq -S . > tests/fixtures/hm-options-main.json
