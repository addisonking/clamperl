<a href="https://pokemondb.net/pokedex/clamperl"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/icon/clamperl-icon-dark-256.png">
  <img src="assets/icon/clamperl-icon-light-256.png" width="96" height="96" alt="Clamperl">
</picture></a>

# Clamperl

A small native macOS 27 menu bar app that keeps your MacBook awake with the lid closed while agents run. It darkens the screen while shut and lets the Mac sleep at 15% battery or when it gets too hot.

**Agent setup prompt:** `Clone https://github.com/addisonking/clamperl and check out the latest release tag, build Clamperl.app with xcodegen + xcodebuild, install it to /Applications, and run ./scripts/setup-clamshell.sh so it can safely keep my Mac awake with the lid closed.`

## MCP

Agents keep the Mac awake through holds. A hold is a lease, not a switch: an agent asks for a block of time, gets a `hold_id` back, and gives it back when it's done. The Mac stays awake until the last hold is released or expires, so one agent finishing never cuts off another. Holds work on battery.

To connect, point an agent at this section and give it this prompt:

> Register Clamperl as an MCP server in whatever agent client I'm using. The command is `/Applications/Clamperl.app/Contents/MacOS/Clamperl` with the single argument `--mcp`, over stdio. Look at my setup first, pick the right client, ask if it's unclear, then confirm it works with `get_status`.

<!--
for agents, as fallbacks only
claude code: claude mcp add clamperl -- /Applications/Clamperl.app/Contents/MacOS/Clamperl --mcp
mcpServers json: {"clamperl": {"command": "/Applications/Clamperl.app/Contents/MacOS/Clamperl", "args": ["--mcp"]}}
the bridge talks to the running app over an owner-only socket and opens it if needed
-->

Tools:

- `hold_awake(minutes, reason, hold_id?)`: open a hold, or with `hold_id` reset its expiry to now plus `minutes`. `minutes` runs from 1 to 1440.
- `release_hold(hold_id)`: give a hold back. Succeeds even if it already expired or you ended it.
- `get_status()`: what is keeping the Mac awake, every hold with time left, and battery, power, lid, and thermal state. Every tool reply includes this.

Holds show in the popover by their reason. End one with its x and any later `hold_awake` with that id fails with a message saying you ended it, so agents don't quietly re-hold. A battery or thermal cutoff clears every hold at once, and restarting Clamperl forgets them all. Closing the lid still sleeps until you set up Settings > Lid Closed.
