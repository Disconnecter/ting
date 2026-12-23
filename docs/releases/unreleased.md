# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## Fixed

- **launcha's hotkey and double tap toggle a micro-app panel.** With **Keep panel after focus loss** on, the launcha hotkey and a double tap of the leader now hide a visible micro-app panel and show a kept one, with the run going on while it is hidden. On an approval panel they refuse the approval: it closes, nothing runs, and launcha stays closed. launcha opens again once `Esc` closes the panel, its time runs out or the run ends without a panel, and it still opens while a run works with no visible or kept panel. Before, a press on the shown panel opened launcha, and a double tap brought the panel back or opened launcha depending on how fast it was. Thanks to [@pavel-alay](https://github.com/pavel-alay) (#131).
