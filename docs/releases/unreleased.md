# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## Changed

- **Clipbawd: a calculation shows its expression as the source.** A calculator or converter result copied from launcha is listed with what you typed, such as `1 mi to km`, instead of the app that was in front. Search finds the value by the expression, the item has its own icon, and **Never Keep from** is not offered for it. The result is kept even when the app in front is excluded or is a browser with a private window, because it comes from launcha. The expression is kept as long as the item, also on disk with **Keep history between launches**; see [SECURITY.md](../../SECURITY.md). Items already in the history do not change. Thanks to [@pavel-alay](https://github.com/pavel-alay) (#138).
