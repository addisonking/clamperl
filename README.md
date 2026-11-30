<a href="https://pokemondb.net/pokedex/clamperl"><img src="assets/clamperl.png" width="72" height="72" alt="Clamperl"></a>

# Clamperl

A small native macOS 27 menu bar app that keeps your MacBook awake with the lid closed while agents run, with battery, dock, and brightness safeguards.

**Agent setup prompt:** `Clone https://github.com/addisonking/clamperl and check out the latest release tag, build Clamperl.app with xcodegen + xcodebuild, install it to /Applications, and run ./scripts/setup-clamshell.sh so it can safely keep my Mac awake with the lid closed.`

## Install

Building from source (the prompt above) is the recommended path. Release downloads are ad-hoc signed, not notarized, so macOS will block the first launch until you allow it in System Settings → Privacy & Security → Open Anyway.

Updates are checked against GitHub releases on launch and are only installed if their ed25519 signature matches the key built into the app.

## MCP

Agents can check status and start, extend, or stop sessions over MCP. The app binary doubles as a stdio server that talks to the running app, and launches it if it isn't running:

```sh
claude mcp add clamperl -- /Applications/Clamperl.app/Contents/MacOS/Clamperl --mcp
```

Other clients work the same way: `command` is `/Applications/Clamperl.app/Contents/MacOS/Clamperl` and `args` is `["--mcp"]`. Tools: `get_status`, `start_session` (`30m`, `1h`, `2h`, `4h`, `indefinite`), `extend_session`, and `stop_session`, which leaves approved-app auto-awake alone. Battery and thermal cutoffs still apply.

## Uninstall

Settings → Lid-closed awake → Remove…, or run `./scripts/uninstall-clamshell.sh`. Either restores normal sleep and deletes `/etc/sudoers.d/clamperl` and the login restore agent. Then delete `/Applications/Clamperl.app` and `~/.config/clamperl`.

If a Mac ever stops sleeping with the lid closed after a crash, run `sudo pmset -a disablesleep 0`.
