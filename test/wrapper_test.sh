#!/bin/bash
# Checks shell/brew-cooldown.sh in the shell given as the first argument, with a fake `brew`.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
directory="$(mktemp -d)"
trap 'rm -rf "${directory}"' EXIT
printf '#!/bin/sh\necho "$*"\n' >"${directory}/brew"
chmod +x "${directory}/brew"

check()
{
  local actual
  actual="$(PATH="${directory}:${PATH}" "${shell}" -c ". '${root}/shell/brew-cooldown.sh'; $1")"
  if [[ "${actual}" != "$2" ]]
  then
    echo "FAIL  ${shell}: $1: expected '$2', got '${actual}'"
    exit 1
  fi
}

shell="$1"
check "brew install a --cask" "cooldown install a --cask"
check "brew instal a" "cooldown install a"
check "brew reinstall a" "cooldown reinstall a"
check "brew upgrade" "cooldown upgrade"
check "brew outdated --json=v2 a" "cooldown outdated --json=v2 a"
check "brew list 'a b'" "list a b"
check "brew cooldown outdated" "cooldown outdated"
check "command brew install a" "install a"
check "brew" ""
echo "ok    wrapper in ${shell}"
