# Ting project rules

- Ting is a leader-key launcher for macOS: a global leader key opens a menu, then
  one key or a short sequence opens an app or a URL.
- The GitHub repository is `bobuk-io/ting`. Do not change its visibility unless the user explicitly asks.
  Never publish credentials, signing keys or private configuration.
- Use `io.bobuk.ting` for the app and `io.bobuk` for new identifiers.
- When you merge a pull request from someone new, add them to `CONTRIBUTORS.md` and
  `Sources/TingCore/Contributors.swift` (shown in About Ting); a test keeps the two equal.
- Commit messages: a clear subject that says what changed; explain why in the body when the
  reason would be hard to infer from the subject alone.
- Shared UI and infrastructure come from the public BobukKit package, pinned in
  `Package.resolved`; its checkout is `.build/checkouts/BobukKit` (read-only). Read `README.md`,
  `AGENTS.md` and `COOKBOOK.md` there before adding windows, panels, controls, hotkeys, file
  stores, processes or update code here, and follow the Project rules in your Handoff (the root
  `AGENTS.md` of the bobuk-io workspace). When the checkout is missing, run
  `Scripts/update_bobukkit.sh --locked`. The release kit in `Scripts/release/` and the entry
  points marked `managed` in `Scripts/release/ENTRIES` are copies from the same revision; never
  edit them here. A new kit comes in with `Scripts/check.sh` without arguments, never with a ref
  passed to `Scripts/update_bobukkit.sh`.
- A leader is any non-modifier key, alone or with modifiers. A modifier key on its
  own must never become a leader.
- `Sources/TingCore` holds pure logic with tests (it re-exports BobukCore). Run
  the fewest tests that prove a change after every change
  (`swift test --filter <name>` for the code you changed); do not run a test again after
  it passed, and docs-only changes need no tests. The CM checks after a Run and the
  release run the full `swift test`; tests must pass without warnings.
- Releases use the shared release kit (`Scripts/release/README.md`); app facts live in
  `release.env`.
- The app's Deploy makes a release: signed with Developer ID, notarized and stapled,
  signed for Sparkle, published to GitHub Releases (the ZIP, `SHA256SUMS.txt` and the Sparkle
  feed `appcast.xml`) and the Homebrew cask, **installed at `/Applications/Ting.app` and
  restarted**. The Deploy makes no commits and no pushes. The update feed of installed copies is
  `https://bobuk.io/apps/ting/appcast.xml`; the landing site takes it from the GitHub release
  at build time, so after the Deploy run `cm deploy landing`. The release signs with
  `APP_IDENTITY` and `NOTARY_PROFILE` (`ting`).
- A release is a work Ticket «Release Ting <version>»: it runs `Scripts/release/prepare.sh`
  (raises `version.env` and the Swift version file) and writes `docs/releases/v<version>.md`
  and, when the release needs it, the landing copy (a Ticket in landing). It lands through the
  Merge train; then the app's Deploy publishes the release and the feed in the GitHub release;
  then `cm deploy landing`. Never run `Scripts/release_next.sh`, `Scripts/release.sh`,
  `Scripts/publish.sh` or `Scripts/install.sh` in a Ticket; `Scripts/release/doctor.sh` and the
  offline `Scripts/release/test_kit.sh` are safe checks.
- Each release needs a higher `BUILD_NUMBER` in `version.env` and release notes in
  `docs/releases/v<version>.md`.
- The Sparkle EdDSA private key stays in the login Keychain under account
  `io.bobuk.ting`. Never export, print, commit or upload it.
- Release artifacts must also pass `Scripts/check_bundle.swift`.
- Never overwrite the user's `~/.config/ting/config.json` during development or
  testing. Use `TING_CONFIG=/tmp/...` for manual checks.
- Tests and manual checks of micro-apps use a temporary micro-apps folder through
  `TING_CONFIG` (`$TING_CONFIG.micro/`); never write to `~/.config/ting/micro/`,
  its error log or the approvals and values in `~/Library/Application Support/Ting/`.
- The leader menu takes keyboard focus and can swallow the user's typing: never send
  synthetic key presses while the user works.
- For lowkey automation, use the native `lowkey` step, not shell commands or
  synthetic input. See `docs/CONFIGURING.md#lowkey-sites` for bindings and
  `docs/micro-apps/FORMAT.md#lowkey-steps` for action syntax. Validate examples
  with `ting-micro check`; use demo pages, never personal sites, for action tests.
- A release Ticket includes the Ting pages on the landing site (a Ticket in landing) when the
  release changes what they say.
