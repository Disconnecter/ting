# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## Fixed

- **selecta: a menu taller than the screen scrolls.** Its rows used to be cut off. Now only the rows scroll, the header and the shortcut footer stay in view, and the menu follows the selected row: with the arrows, with the section jumps, and when calendar events or widgets appear or bindings move while it is open. Short menus keep their compact size. Thanks to [@Disconnecter](https://github.com/Disconnecter) (#134).
