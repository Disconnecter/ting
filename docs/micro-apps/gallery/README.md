# Ting Micro-app Gallery

Type `App Gallery` in launcha: `↩` installs the selected micro-app, or runs one you already
have, and `⌘↩` opens its YAML on GitHub. Ting 0.9.0 or later.

Or open **Settings → Micro-apps → Browse Gallery** to browse or search these starter
apps. Choose **Review YAML** to see the verified source before clicking **Install**.
Then record an optional hotkey or find the app in launcha. Ting does not run it or
grant approval on install. On first run of new code, review the file before
approving it.

The in-app catalog and YAML come from the release tag of the running Ting version,
not `main`. Gallery changes reach the app with the next Ting release.

| Micro-app | What it does |
| --- | --- |
| [Format JSON](format-json.yaml) | Format clipboard JSON and sort object keys. |
| [Count Words](count-text.yaml) | Count words, characters, and newlines in clipboard text. |
| [Sort Selected Lines](sort-selection.yaml) | Sort text in place in the front app. |
| [Swap Keyboard Layouts](swap-layout.yaml) | [Fix selected text typed in the wrong layout](#swap-keyboard-layouts): `k.,jdm` ↔ `любовь`, `ghbdsn` ↔ `привіт`. |
| [Copy Page Link](copy-page-link.yaml) | Copy the front browser tab as a Markdown link. |
| [Finder Checksum](finder-checksum.yaml) | Show SHA-256 checksums for files selected in Finder. |
| [Change Case](change-case.yaml) | Convert clipboard text to upper, lower, or title case. |
| [About the Active App](app-info.yaml) | Show the active app and its front window details. |
| [Add Reminder](add-reminder.yaml) | Review and add an undated reminder to Apple Reminders’ default list. |
| [Toggle macOS Theme](toggle-macos-theme.yaml) | Switch macOS between light and dark appearance. |
| [Calendar capture](calendar-capture.yaml) | Review a one-off event and open it in Apple Calendar to import. |
| [Quit Apps](quit-apps.yaml) | Mark running apps by name, memory or opening time, and quit them together. |
| [Kill Process](kill-process.yaml) | Pick a running process by memory, CPU, name or start time, and stop it. |
| [Uninstall Application](uninstall-app.yaml) | Move an app to the Trash with its settings, caches and other files. |

See [`catalog.json`](catalog.json) for what each tool reads or writes, any network
use, and what permissions or tools it needs. Curated by Ting means reviewed for
listing, not automatically approved to run. Local files are never overwritten.

## Swap Keyboard Layouts

Select text in an editor and run the micro-app. It uses the unmodified and Shift keys
of two enabled macOS layouts, including the actual key for `ё` on Russian layouts.
It replaces the selection without switching your input source. The first run needs
Xcode or Command Line Tools to compile the [Swift step](../FORMAT.md#swift-experimental).

With exactly two enabled keyboard layouts, no setup is needed. With more, the first
run lists their IDs instead of guessing. Uncomment the `env` block at the end of the
installed YAML and set both IDs, for example:

```yaml
    env:
      SWAP_LAYOUT_A: com.apple.keylayout.ABC
      SWAP_LAYOUT_B: com.apple.keylayout.Russian
```

Letters unique to each layout set the direction. If none are present, the text stays
unchanged. Mixed selections swap only unambiguous letter pairs (`ghbdtn, руддщ!` →
`привет, hello!`). With English alone, even real commas and periods become `б` and
`ю` on Russian layouts. Running twice may not restore punctuation: `привет,` →
`ghbdtn,` → `приветб`.

## Propose a listing

1. Open a pull request against `bobuk-io/ting`. Add a standalone `<id>.yaml` here,
   with a stable kebab-case ID. No library dependencies in this first version.
2. Add the listing to `catalog.json` and link it above. Explain what it does, what
   it reads or changes, what it sends and where, and which tools and permissions
   it needs. Set the minimum Ting version that supports the YAML, not the version
   that introduced the gallery. When the YAML has an `icon`, copy it to `icon` here. See the [format guide](../FORMAT.md).
3. Run `ting-micro check docs/micro-apps/gallery/<id>.yaml`. Set `sha256` from
   `shasum -a 256 docs/micro-apps/gallery/<id>.yaml`, and update it when bytes change.
   Run `swift test --filter MicroAppGallery` to check the published catalog.
4. Review the whole YAML, including scripts, data access, and external commands,
   against the listing before merging. The listing appears on GitHub after merge
   and in Ting once included in a release. Ting never updates an already installed
   file automatically.

## Preview a local catalog

From the repo root, launch a debug build with a temporary configuration:

```sh
TING_CONFIG="$(mktemp -d)/config.json" \
TING_GALLERY_PREVIEW="$PWD/docs/micro-apps/gallery" Scripts/run.sh
```

Release builds ignore `TING_GALLERY_PREVIEW`.
