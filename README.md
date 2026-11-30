<a href="https://pokemondb.net/pokedex/clamperl"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/icon/clamperl-icon-dark-256.png">
  <img src="assets/icon/clamperl-icon-light-256.png" width="96" height="96" alt="Clamperl">
</picture></a>

# Clamperl

A small native macOS 27 menu bar app that keeps your MacBook awake with the lid closed while agents run, with battery, dock, and brightness safeguards.

**Agent setup prompt:** `Clone https://github.com/addisonking/clamperl and check out the latest release tag, build Clamperl.app with xcodegen + xcodebuild, install it to /Applications, and run ./scripts/setup-clamshell.sh so it can safely keep my Mac awake with the lid closed.`

## Install

Building from source (the prompt above) is the recommended path. Release downloads are ad-hoc signed, not notarized, so macOS will block the first launch until you allow it in System Settings → Privacy & Security → Open Anyway.

Updates are checked against GitHub releases on launch and are only installed if their ed25519 signature matches the key built into the app.

## MCP

Agents keep the Mac awake through MCP with holds. Each agent calls `hold_awake` with an estimate of how long its work takes and gets back a `hold_id`, then calls `release_hold` when it's done. The Mac stays awake until every hold is released or has expired, so one agent finishing never cuts off another. Holds work on battery. Each hold shows up in the menu bar popover by its reason, and you can end it with its ✕. A later `hold_awake` with that `hold_id` then fails with a message saying you ended it (and `get_status` lists it under `endedByUser`), so the agent doesn't quietly re-hold. Those records live in memory, so they're forgotten when Clamperl restarts. A battery or thermal cutoff clears every hold at once.

The app binary doubles as a stdio MCP server that talks to the running app, and launches the app if it isn't running:

```sh
claude mcp add clamperl -- /Applications/Clamperl.app/Contents/MacOS/Clamperl --mcp
```

Other clients work the same way: `command` is `/Applications/Clamperl.app/Contents/MacOS/Clamperl` and `args` is `["--mcp"]`. Tools: `get_status`, `hold_awake` (`minutes`, `reason`, and `hold_id` to extend an existing hold), and `release_hold`.

## Uninstall

Settings → Lid-closed awake → Remove…, or run `./scripts/uninstall-clamshell.sh`. Either restores normal sleep and deletes `/etc/sudoers.d/clamperl` and the login restore agent. Then delete `/Applications/Clamperl.app` and `~/.config/clamperl`.

If a Mac ever stops sleeping with the lid closed after a crash, run `sudo pmset -a disablesleep 0`.
