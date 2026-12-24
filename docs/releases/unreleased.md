# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## Fixed

- **selecta: a menu taller than the screen scrolls.** Its rows used to be cut off. Now only the rows scroll, the header and the shortcut footer stay in view, and the menu follows the selected row: with the arrows, with the section jumps, and when calendar events or widgets appear or bindings move while it is open. Short menus keep their compact size. Thanks to [@Disconnecter](https://github.com/Disconnecter) (#134).
- **The actions list of a panel closes at once and stays on the screen.** `⌘K` and the gear now also close it, and repeated `⌘K` in Chatta no longer queues menus. A click or `↩` runs an action without the fade of a system menu. One click outside, or a switch to another app or Space, dismisses the list; a panel that closes when it loses focus closes with it, and Chatta stays open. The list opens above the gear when there is no room below and scrolls only when it is taller than the screen. **Tools** and **Needs Attention** open in place (`→` or `↩`, `←` goes back). After a wake no menu is left on the screen holding back the keyboard and hotkeys. Thanks to [@pavel-alay](https://github.com/pavel-alay) (#135).
