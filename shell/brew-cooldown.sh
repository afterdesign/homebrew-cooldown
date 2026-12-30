# Optional wrapper for zsh and bash. Source it from ~/.zshrc or ~/.bashrc to make interactive
# `brew install`, `brew reinstall`, `brew upgrade` and `brew outdated` respect the cooldown.
#
# To skip it once, run `command brew ...`.
# shellcheck shell=bash

brew()
{
  case "${1-}" in
    install | reinstall | upgrade | outdated)
      command brew cooldown "$@"
      ;;
    instal) # Homebrew's own alias for `install`
      shift
      command brew cooldown install "$@"
      ;;
    *)
      command brew "$@"
      ;;
  esac
}
