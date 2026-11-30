#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "$0")/utils.sh"

_sudo_keepalive

mise run --continue-on-error --jobs 100 \
  ::: brew:update \
  ::: tmux:update \
  ::: submodules:update \
  ::: shell:update \
  ::: mise:update \
  ::: hk:update \
  ::: herdr:update \
  ::: nvim:update \
  ::: claude:update \
  ::: alfred-workflows:update \
  ::: macos:update \
  ::: tailscale:update
