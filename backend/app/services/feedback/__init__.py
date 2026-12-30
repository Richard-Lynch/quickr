"""TestFlight feedback (docs/specs/feedback.md): App Store Connect's screenshot and crash
submissions, stored in Postgres and read through REST, MCP, the PWA and the iOS app.

- :mod:`.asc`: configuration, the App Store Connect client and the screenshot downloads;
- :mod:`.ingest`: one submission into the database (webhook and reconcile share it);
- :mod:`.reconcile`: the periodic listing that catches what the webhook missed;
- :mod:`.monitoring`: the log events, the persisted counters and the metrics file;
- :mod:`.queries`: the read and triage side shared by REST and MCP.
"""
