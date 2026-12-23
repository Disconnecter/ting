# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## New

- **launcha: keep the search after closing.** **Settings › launcha › Keep search after closing** (`launcha.keepSearchFor`, 0–180 seconds, off by default) keeps launcha's query and selected result when it closes on a click elsewhere, its hotkey, the leader or another Ting panel. Opened again within that time, launcha shows them, with the query selected so that typing starts a new search. `Esc`, `⌘W`, **Close** and opening a result start fresh, and so do a wake or an unlock (#79, #132, [@pavel-alay](https://github.com/pavel-alay)).
