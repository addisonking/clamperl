#!/usr/bin/env zsh
set -euo pipefail

# Grants the current user passwordless access ONLY to `pmset -a disablesleep 0|1` and
# `pmset -a lowpowermode 0|1` so Clamperl can safely keep your MacBook awake with the lid
# closed, save power while it's shut, and always restore both.
USER_NAME="${SUDO_USER:-$USER}"
if [[ ! "$USER_NAME" =~ '^[A-Za-z0-9._-]+$' ]]; then
  echo "Refusing unexpected user name: $USER_NAME" >&2
  exit 1
fi

echo "Installing Clamperl lid-closed helper for user: $USER_NAME"
# the rule is written and validated entirely as root so nothing running as you can swap it mid-install
sudo /bin/sh -c '
  set -e
  tmp=$(mktemp /etc/sudoers.d/.clamperl.XXXXXX)
  trap "rm -f \"$tmp\"" EXIT
  for cmd in "disablesleep 0" "disablesleep 1" "lowpowermode 0" "lowpowermode 1"; do
    printf "%s ALL=(root) NOPASSWD: /usr/bin/pmset -a %s\n" "$1" "$cmd"
  done > "$tmp"
  chown root:wheel "$tmp"
  chmod 0440 "$tmp"
  visudo -cf "$tmp"
  mv "$tmp" /etc/sudoers.d/clamperl
' clamperl-setup "$USER_NAME"
echo "Done. Clamperl can now safely manage lid-closed sleep."
echo "To undo: ./scripts/uninstall-clamshell.sh (or Settings → Lid-closed awake → Remove…)"
