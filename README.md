<a href="https://pokemondb.net/pokedex/clamperl"><img src="assets/clamperl.png" width="72" height="72" alt="Clamperl"></a>

# Clamperl

A small native macOS 27 menu bar app that keeps your MacBook awake with the lid closed while agents run, with battery, dock, and brightness safeguards.

**Agent setup prompt:** `Clone https://github.com/addisonking/clamperl and check out the latest release tag, build Clamperl.app with xcodegen + xcodebuild, install it to /Applications, and run ./scripts/setup-clamshell.sh so it can safely keep my Mac awake with the lid closed.`

## Install

Building from source (the prompt above) is the recommended path. Release downloads are ad-hoc signed, not notarized, so macOS will block the first launch until you allow it in System Settings → Privacy & Security → Open Anyway.

Updates are checked against GitHub releases on launch and are only installed if their ed25519 signature matches the key built into the app.

## Uninstall

Settings → Lid-closed awake → Remove…, or run `./scripts/uninstall-clamshell.sh`. Either restores normal sleep and deletes `/etc/sudoers.d/clamperl` and the login restore agent. Then delete `/Applications/Clamperl.app` and `~/.config/clamperl`.

If a Mac ever stops sleeping with the lid closed after a crash, run `sudo pmset -a disablesleep 0`.

## Releasing

1. Bump `MARKETING_VERSION` in `project.yml` and push to `main`.
2. Run the Release workflow with tag `vX.Y.Z`. It builds a draft release.
3. Run `./scripts/sign-release.sh vX.Y.Z` to verify its build attestation, sign it with the key in your keychain, and publish it.

The update key lives only in the macOS keychain item `com.addisonking.clamperl.update-signing-key`. Back it up somewhere safe, because losing it means installed copies can't auto-update anymore.
