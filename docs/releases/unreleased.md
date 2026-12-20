# Unreleased

Notes for the next Ting release. The release Ticket moves them into `docs/releases/v<version>.md`.

## Fixed

- **launcha stays responsive while Spotlight starts a search.** Spotlight now starts file searches off the main thread. If it waits on a network volume or a pending access prompt, launcha keeps responding, and after 10 seconds the search ends with **Spotlight search timed out.** instead of freezing Ting. Search folders, results and settings are unchanged (#126, lmn451).

Thanks to lmn451.
