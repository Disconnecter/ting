# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## New

- **launcha: keep the search after closing.** **Settings › launcha › Keep search after closing** (`launcha.keepSearchFor`, 0–180 seconds, off by default) keeps launcha's query and selected result when it closes on a click elsewhere, its hotkey, the leader or another Ting panel. Opened again within that time, launcha shows them, with the query selected so that typing starts a new search. `Esc`, `⌘W`, **Close** and opening a result start fresh, and so do a wake or an unlock (#79, #132, [@pavel-alay](https://github.com/pavel-alay)).
- **Micro-apps: choose how long the final toast stays.** **Settings › Micro-apps › Keep final toast on screen** (`microApps.keepToastsFor`, 0–30 seconds, 3 by default) sets how long the `✓`, **Copied** and **No output** stay after a run that worked; **Off** shows none. A run longer than 3 seconds now ends with the same toast instead of a system notification: only a `notify` step sends one.

## Fixed

- **launcha's hotkey and double tap toggle a micro-app panel.** With **Keep panel after focus loss** on, the launcha hotkey and a double tap of the leader now hide a visible micro-app panel and show a kept one, with the run going on while it is hidden. On an approval panel they refuse the approval: it closes, nothing runs, and launcha stays closed. launcha opens again once `Esc` closes the panel, its time runs out or the run ends without a panel, and it still opens while a run works with no visible or kept panel. Before, a press on the shown panel opened launcha, and a double tap brought the panel back or opened launcha depending on how fast it was. Thanks to [@pavel-alay](https://github.com/pavel-alay) (#131).
