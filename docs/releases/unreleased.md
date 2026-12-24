# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## New

- **Micro-apps: choose how long the final toast stays.** **Settings › Micro-apps › Keep final toast on screen** (`microApps.keepToastsFor`, 0–30 seconds, 3 by default) sets how long the `✓`, **Copied** and **No output** stay after a run that worked; **Off** shows none. A run longer than 3 seconds now ends with the same toast instead of a system notification: only a `notify` step sends one.
