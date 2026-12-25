# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## New

- **Scratchpad: fixed padding.** **Settings › Scratchpad › Page › Padding** (`scratchpad.padding`) sets 0–200 points on all four sides at any window size, and the lines fill the window. **Automatic** stays the default: its sides grow with the window, so a line stops at about 70 characters. In a very small window a large padding shrinks on screen to leave room for the text; the setting does not change. See [Scratchpad](../CONFIGURING.md#scratchpad). Thanks to [@pavel-alay](https://github.com/pavel-alay) (#140).

## Changed

- **Scratchpad looks like the other Ting windows.** Its window shows the title and the line under the strip. Automatic padding above and below the text is now 28 points at any height; it used to grow with the window up to 100. The notice about a file that cannot be read or saved is now below the text instead of over its last line. Thanks to [@pavel-alay](https://github.com/pavel-alay) (#140).

## Fixed

- **selecta: a menu taller than the screen scrolls.** Its rows used to be cut off. Now only the rows scroll, the header and the shortcut footer stay in view, and the menu follows the selected row: with the arrows, with the section jumps, and when calendar events or widgets appear or bindings move while it is open. Short menus keep their compact size. Thanks to [@Disconnecter](https://github.com/Disconnecter) (#134).
- **The actions list of a panel closes at once and stays on the screen.** `⌘K` and the gear now also close it, and repeated `⌘K` in Chatta no longer queues menus. A click or `↩` runs an action without the fade of a system menu. One click outside, or a switch to another app or Space, dismisses the list; a panel that closes when it loses focus closes with it, and Chatta stays open. The list opens above the gear when there is no room below and scrolls only when it is taller than the screen. **Tools** and **Needs Attention** open in place (`→` or `↩`, `←` goes back). After a wake no menu is left on the screen holding back the keyboard and hotkeys. Thanks to [@pavel-alay](https://github.com/pavel-alay) (#135).
- **Chatta: a new API key keeps the open chat.** Replacing or removing the API key in **Settings › Chatta** emptied the open chat, and the next question then replaced the saved chat with only the new messages. Now the chat and the unsent text stay, and the next question carries the earlier messages as before. A key you replaced is still removed from saved text when a server repeats it.
