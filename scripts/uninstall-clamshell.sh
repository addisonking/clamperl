#!/usr/bin/env zsh
set -euo pipefail

# Restores normal lid-closed sleep and removes everything setup-clamshell.sh and the app installed.
sudo /bin/sh -c '/usr/bin/pmset -a disablesleep 0 && rm -f /etc/sudoers.d/clamperl'
rm -f "$HOME/Library/LaunchAgents/com.addisonking.clamperl.restore-sleep.plist"
rm -f "$HOME/.config/clamperl/clamshell-active"
echo "Clamperl lid-closed helper removed. Delete /Applications/Clamperl.app and ~/.config/clamperl to remove the app entirely."
