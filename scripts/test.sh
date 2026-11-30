#!/usr/bin/env zsh
set -euo pipefail

# regenerates the xcode project and runs the test suite. same script ci runs
cd "$(dirname "$0")/.."
xcodegen generate --quiet

if [[ -n "${CI:-}" ]] && ! git diff --quiet -- Clamperl.xcodeproj; then
  echo "::error::Clamperl.xcodeproj is out of date, run xcodegen generate and commit it" >&2
  git diff --stat -- Clamperl.xcodeproj >&2
  exit 1
fi

xcodebuild \
  -project Clamperl.xcodeproj \
  -scheme Clamperl \
  -derivedDataPath build/DerivedData \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  -quiet \
  test
