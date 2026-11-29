#!/usr/bin/env zsh
set -euo pipefail

# Restores normal lid-closed sleep and removes everything setup-clamshell.sh / the app installed.
MARKERS="$HOME/.config/clamperl"
# only undo low power mode if Clamperl turned it on, so a user's own setting is left alone
sudo /bin/sh -c '
  /usr/bin/pmset -a disablesleep 0 || exit 1
  if [ -f "$1/lowpower-active" ]; then /usr/bin/pmset -a lowpowermode 0 || exit 1; fi
  rm -f /etc/sudoers.d/clamperl
' clamperl-uninstall "$MARKERS"
rm -f "$HOME/Library/LaunchAgents/com.addisonking.clamperl.restore-sleep.plist"
rm -f "$MARKERS/clamshell-active" "$MARKERS/lowpower-active"
echo "Clamperl lid-closed helper removed. Delete /Applications/Clamperl.app and ~/.config/clamperl to remove the app entirely."
