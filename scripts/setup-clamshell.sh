#!/usr/bin/env zsh
set -euo pipefail

# Grants the current user passwordless access ONLY to `pmset -a disablesleep 0|1` and
# `pmset -a lowpowermode 0|1` so Clamperl can safely keep your MacBook awake with the lid
# closed, save power while it's shut, and always restore both.
SUDOERS_FILE="/etc/sudoers.d/clamperl"
USER_NAME="${SUDO_USER:-$USER}"

echo "Installing Clamperl lid-closed helper for user: $USER_NAME"
TMP_FILE=$(mktemp)
cat > "$TMP_FILE" <<EOF
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/pmset -a lowpowermode 0
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/pmset -a lowpowermode 1
EOF

visudo -cf "$TMP_FILE"
sudo install -m 0440 -o root -g wheel "$TMP_FILE" "$SUDOERS_FILE"
rm -f "$TMP_FILE"
echo "Done. Clamperl can now safely manage lid-closed sleep."
