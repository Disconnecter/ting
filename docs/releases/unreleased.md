# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## Fixed

- **launcha's hotkey and double tap toggle a kept micro-app.** With **Keep panel after focus loss** on, the launcha hotkey and a double tap of the leader now show and hide a micro-app panel that is alive, with the run going on while it is hidden; launcha opens again once `Esc` closes the panel or its time runs out. Before, a press on the shown panel opened launcha, and a double tap brought the panel back or opened launcha depending on how fast it was.
