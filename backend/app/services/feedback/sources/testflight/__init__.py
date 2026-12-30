"""TestFlight: App Store Connect's screenshot and crash submissions (docs/specs/feedback.md §3-§8)."""

from app.models import FeedbackSourceName

SOURCE = FeedbackSourceName.testflight.value
