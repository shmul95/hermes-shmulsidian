#!/usr/bin/env bash
# Mutation control for tests/split.nix: the unmutated tree must pass, and each
# mutant must turn the `split` check red. Exits 1 naming any surviving mutant.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
system="${SYSTEM:-x86_64-linux}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fresh() { # copy the tree (tracked + new files, no .git) into a clean git repo
  rm -rf "$work/t"; mkdir "$work/t"
  (cd "$src" && tar --exclude=.git -cf - .) | tar -xf - -C "$work/t"
  (cd "$work/t" && git init -q && git add -A)
}
check() { (cd "$work/t" && nix build ".#checks.$system.split" --no-link >/dev/null 2>&1); }

fresh
check || { echo "control: unmutated tree is RED, cannot judge mutants" >&2; exit 1; }
echo "control: unmutated tree green"

survivors=()
mutant() { # name file perl-expr
  local name="$1" file="$2" expr="$3"
  fresh
  cp "$work/t/$file" "$work/before"
  perl -0pi -e "$expr" "$work/t/$file"
  if cmp -s "$work/before" "$work/t/$file"; then
    echo "mutant $name: expression changed nothing" >&2; exit 1
  fi
  (cd "$work/t" && git add -A)
  if check; then survivors+=("$name"); echo "mutant $name: SURVIVED"; else echo "mutant $name: killed"; fi
}

mutant a-container-ignores-enable nixos/container.nix 's/config = lib\.mkIf cfg\.enable \{/config = {/'
mutant b-apikey-secret-default nixos/general.nix 's/(apiKeyFile = lib\.mkOption \{\n.*?default = )null;/$1"\/run\/agenix\/grok-api-key";/s'
mutant c-plugin-order nixos/container.nix 's/\[ localExtractPlugin vaultPermsPlugin \]/[ vaultPermsPlugin localExtractPlugin ]/'
mutant d-plugin-byte-removed nixos/plugins/vault-perms/__init__.py 's/.\z//s'
mutant e-user-literal nixos/general.nix 's/User = username;/User = "root";/'

if [ "${#survivors[@]}" -gt 0 ]; then
  echo "SURVIVING MUTANTS: ${survivors[*]}" >&2
  exit 1
fi
echo "all mutants killed"
