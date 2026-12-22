# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## New

- **Lingva.** A translator panel, off until you turn on **Settings › Lingva › Use Lingva**. Open it from launcha (`lingva` or `translate`), a selecta binding (`"open": "lingva"`) or an optional hotkey. Type, and each pause translates into your other languages, one row each: words typed on the wrong keyboard layout are fixed, the spelling is corrected, and a single word gets its dictionary entry and synonyms. `↩` pastes the row into the app in front, `⌘↩` copies it, and with **Learn** on `⌘L` saves it to an Anki CSV. DeepL (the default) and Google need an API key, kept in the Keychain, and get your text automatically after each typing pause; synonyms send extra requests. Apple translates on this Mac without a key, on macOS 26 or later. See [Lingva](../CONFIGURING.md#lingva) (#129, [Pavel Alay](https://github.com/pavel-alay)).
- **Micro-apps: icons, sizes and details in lists.** An option of a `choose` step can have an `icon` (an app, a file, a small PNG or JPEG, an emoji or an SF Symbol), a `trailing` text at the right edge and a markdown `detail` for the pane beside the list. A missing icon shows a neutral sign. See [`ask` and `choose`](../micro-apps/FORMAT.md#ask-and-choose).
- **Micro-apps: mark several options.** With `multiple: true` on a `choose` step, `⇥` or a click on the circle marks an option, `↩` continues with all marked ones, and the next step gets a JSON array.
- **Micro-apps: icons in results.** Markdown results can show icons in text, lists and tables: `![Mail](app:com.apple.mail)`. Pictures from the web are never loaded.
- **App Gallery in launcha.** Type `App Gallery` to browse the curated micro-apps: `↩` installs the selected one, or runs it when you already have it, and `⌘↩` opens its code on GitHub. Installing runs nothing: Ting still shows the code on the first run and asks.
- **Gallery: Quit Apps and Kill Process.** Mark running apps and quit them together, or pick a process by memory, with its icon and details, and stop it.

## Changed

- **Chatta: replies show more markdown.** Nested lists, column alignment and icons are drawn. A link to a file now shows the file in Finder instead of opening it.
- **launcha: an exact name or alias comes first.** When the query is a whole name or a whole alias, that result ranks first, ahead of running status and usage: `dt` finds the quicklink with alias `dt` even if you open DeepL Translator more often, and `safari` finds Safari before a running 1Password for Safari. Other matches keep their order (#127, [Pavel Alay](https://github.com/pavel-alay)).

## Fixed

- **launcha stays responsive while Spotlight starts a search.** Spotlight now starts file searches off the main thread. If it waits on a network volume or a pending access prompt, launcha keeps responding, and after 10 seconds the search ends with **Spotlight search timed out.** instead of freezing Ting. Search folders, results and settings are unchanged (#126, lmn451).
- **⌘K opens the actions menu at the gear.** In launcha, selecta, Clipbawd, Emojja and My Schedule the menu now opens at the footer's gear, where a click opens it, instead of at a fixed distance from the window's corner. The gear stays lit while the menu is open (#128, Pavel Alay).
- **launcha's window fits its card.** The window follows the height of the results instead of keeping an empty transparent area below them, so window screenshots show only launcha. With larger text or the explanation of folder access open, a long result list gives way and the footer stays visible (#128, Pavel Alay).

Thanks to Pavel Alay and lmn451.
