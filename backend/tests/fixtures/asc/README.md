# App Store Connect fixtures (docs/specs/feedback.md §14.1)

Served by `tests/fake_asc.py`. Nothing here is sent to Apple.

## Derived from real responses (2026-12-03), sanitised

- `list_screenshots.page1.json`: the real `GET /v1/apps/{id}/betaFeedbackScreenshotSubmissions` answer
  (its `relationships.build` is `{"data": null}`, with no build included; `appUptimeInMilliseconds` and
  `pairedAppleWatch` are null), plus a `links.next`.
- `list_screenshots.page2.json`: the same item with another id, date, comment and URL: the next page.
- `list_crash.json`: the real `GET /v1/apps/{id}/betaFeedbackCrashSubmissions` answer (build included,
  `crashLog` relationship with links only).

Sanitised: both emails (the submission's `email` and the included tester's), the tester's names and id,
`appDevices`, the comment text, and the image URLs' query strings (now `?sig=test`). The real shapes
are kept, including the included testers' extra attributes.

## Synthesised from Apple's documentation (DocC examples and attribute lists)

`screenshot_submission.json` (two screenshots, build and tester included), `crash_submission.json`,
`crash_log.json`, `pre_release_version.json`, `webhook_screenshot_created.json`,
`webhook_crash_created.json`, `webhook_ping.json` (the ping's `data.type` is assumed), `error_429.json`.

Recorded GET-by-id, crash-log and webhook responses (`*.recorded.json`) come with FB-FIXTURES (§15).
