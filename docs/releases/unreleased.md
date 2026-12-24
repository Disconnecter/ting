# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## New

- **Micro-apps: choose how long the final toast stays.** **Settings › Micro-apps › Keep final toast on screen** (`microApps.keepToastsFor`, 0–30 seconds, 3 by default) sets how long the `✓`, **Copied** and **No output** stay after a successful run, counted from your next pointer movement, click or key press. **Off** shows none of them; a copy you make by hand in a panel still says **Copied**. Thanks to [@pavel-alay](https://github.com/pavel-alay) (#136).

## Changed

- **Micro-apps: a banner only from a `notify` step.** A run longer than 3 seconds now ends with the same toast as a short one instead of a system notification. A micro-app that needs a banner asks for it with a last `notify` step (#136, [@pavel-alay](https://github.com/pavel-alay)).
- **Micro-apps: `↩` in a result panel says "Copied".** It copies everything and closes the panel as before, and now confirms it with a toast.

## Fixed

- **Warnings and errors no longer get lost around a micro-app run.** They show next to the final `✓` instead of being dropped, and the ones already on screen stay when a run finishes. Other notifications are held back only while the spinner is on screen (#136, [@pavel-alay](https://github.com/pavel-alay)).
