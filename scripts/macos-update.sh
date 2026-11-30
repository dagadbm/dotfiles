#!/usr/bin/env bash
set -euo pipefail

source "$(dirname "$0")/utils.sh"

# macos
softwareupdate --download --install --all

# touch id for sudo
# sudo_local survives macOS updates, unlike editing /etc/pam.d/sudo directly.
# pam_tid is "sufficient": cancel the popup to type the password instead.
[[ -f /etc/pam.d/sudo_local ]] ||
  sed 's/^#auth/auth/' /etc/pam.d/sudo_local.template | sudo tee /etc/pam.d/sudo_local >/dev/null
