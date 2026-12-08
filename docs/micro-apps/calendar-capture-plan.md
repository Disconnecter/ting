# Plan: quick Calendar capture

## Goal

Create a one-off event from a Ting leader binding without navigating Calendar first. Ting prepares the event; in the prototype, Apple Calendar owns the final import. Keep invites, recurrence, all-day events, and edits in Calendar. No AI, network, synthetic input, or Calendar permissions for the prototype.

## Prototype: open a reviewed `.ics` draft

1. **Enter details.** Use the existing micro-app parameter form: title, local start (`YYYY-MM-DD HH:MM`, 24-hour), and duration in minutes (default 30). Don't remember event details between runs. Leave the key sequence up to the user.
2. **Validate and review.** Trim and require the title, parse the date strictly, and require a positive whole-minute duration (max 24 hours). Use the Mac's current time zone. Reject skipped or ambiguous local times at daylight-saving transitions rather than guessing. Display the resolved start, end, and time zone with the title. Make it clear that Continue opens Calendar and does not save the event. Esc stops without creating a file or opening Calendar.
3. **Hand off to Calendar.** After Continue, write a single-event `.ics` in a unique, private temporary directory and hand the absolute path to the existing `open` step with `app: Calendar`. Use a unique UID, UTC timestamps, iCalendar TEXT escaping, CRLF line endings, and UTF-8-safe line folding. Keep the file long enough for Calendar to read it; expire old prototype drafts on later runs, not immediately after opening. Report handoff failures as errors. Never report “event saved”: Ting cannot observe whether the user finished the import.

## Implementation order

1. **Verify the handoff first.** Manually open a fixed `.ics` fixture in Apple Calendar on macOS 14+ and check how the user chooses the destination and confirms or cancels. Use a disposable local calendar and a fake event. Stop if import is unreliable or the flow takes longer than typing into Calendar's own quick-add field.
2. **Build `docs/micro-apps/examples/calendar-capture.yaml`.** Use `params` → `python` (normalize to a resolved draft) → `json` (extract review text) → `preview: text` → `python` (write the resolved draft) → `open`. Pass the original normalized draft to the writer with step IDs and `stdin`, not by parsing the displayed text. Use fixed command source and pass input as data. Python 3 is a prototype dependency; document it and don't promote this to the default gallery yet. No runtime or UI changes expected.
3. **Prove the flow.** Validate with `ting-micro check`. Add focused coverage in `Tests/TingServiceTests`: valid draft and default duration, invalid input, skipped and repeated local times, Unicode and punctuation in titles, cancellation before any file or open side effect, and a stubbed Calendar handoff. Manually check the final import and cancel paths with temporary `TING_CONFIG` and a disposable calendar. Check actual event times, including an event spanning midnight, and confirm Ting never claims to have saved an event.

## Follow-up decision

If users prefer this flow to opening Calendar directly but import is still too slow, design a native `calendar` write step backed by EventKit. Keep review and explicit confirmation before saving. Request write-only access when permission is needed; don't tie event creation to My Schedule's full-access prompt or expose arbitrary calendar reads. Start with the system default calendar and give actionable errors for denied access or no writable default. Treat the save as a distinct, permissioned side effect and test it with a fake service before trying a real save.

If date entry turns out to be the main friction, test typed date controls or narrow local shortcuts such as `tomorrow 12:00` separately. Don't add general natural-language parsing until there is evidence it improves capture.
