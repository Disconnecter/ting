# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## New

- **Keep search after closing in launcha, Lingva, Emojja and Clipbawd.** **Settings › General › Keep search after closing** (`keepSearchFor` at the root of `config.json`, 0–180 seconds, off by default) keeps the search of each of the four panels when it closes on a click elsewhere, its hotkey, the leader or another Ting panel. Opened again within that time, the panel shows its own text, selected so that typing starts a new search; launcha also selects the same result. `Esc`, `⌘W`, **Close** and using a result start fresh, and a wake or an unlock clears all four. The searches stay in memory and are never written to disk (#79, #132, [@pavel-alay](https://github.com/pavel-alay)).

## Changed

- **Lingva clears its text when it closes.** Until now Lingva kept the text and its translation for 15 minutes, also after `Esc`. By default it now clears both as soon as it closes, and `Esc` always clears them. To keep them after a click elsewhere, Lingva's hotkey, the leader or another Ting panel, turn on **Settings › General › Keep search after closing**: it restores them for up to 180 seconds. The setting **Forget the text after** in **Settings › Lingva** is gone; its value in `config.json` is ignored and not converted.

## Fixed

- **launcha's hotkey and double tap toggle a micro-app panel.** With **Keep panel after focus loss** on, the launcha hotkey and a double tap of the leader now hide a visible micro-app panel and show a kept one, with the run going on while it is hidden. On an approval panel they refuse the approval: it closes, nothing runs, and launcha stays closed. launcha opens again once `Esc` closes the panel, its time runs out or the run ends without a panel, and it still opens while a run works with no visible or kept panel. Before, a press on the shown panel opened launcha, and a double tap brought the panel back or opened launcha depending on how fast it was. Thanks to [@pavel-alay](https://github.com/pavel-alay) (#131).
