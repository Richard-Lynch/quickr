import Foundation

/// Feedback (feedback.md §9) from any source: screenshots with a comment, crash reports, and
/// whatever later sources send. Online only: never synced into the store.
///
/// Where it came from. Open: a source this build doesn't know decodes as `other` and shows its
/// id, humanised (feedback.md §18).
public enum FeedbackSource: Sendable, Hashable {
    case testflight
    case other(String)

    public init(rawValue: String) {
        self = rawValue == "testflight" ? .testflight : .other(rawValue)
    }

    public var rawValue: String {
        switch self {
        case .testflight: "testflight"
        case .other(let name): name
        }
    }

    /// The PWA's `sourceLabel`: a known source's name; any other id with its words split on `_`,
    /// `-` and spaces, and the first letter capitalised ("play_store" → "Play store").
    public var label: String {
        switch self {
        case .testflight: "TestFlight"
        case .other(let id): humanised(id)
        }
    }
}

/// What it is. Open: a source may add kinds (`text`, `review`, …) without breaking this build.
public enum FeedbackKind: Sendable, Hashable {
    case screenshot, crash
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "screenshot": self = .screenshot
        case "crash": self = .crash
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .screenshot: "screenshot"
        case .crash: "crash"
        case .other(let name): name
        }
    }

    /// "Screenshot", "Crash", or an unknown kind humanised like a source.
    public var label: String {
        switch self {
        case .screenshot: "Screenshot"
        case .crash: "Crash"
        case .other(let id): humanised(id)
        }
    }
}

/// An id's words split on `_`, `-` and spaces, the first letter capitalised ("play_store" →
/// "Play store"), as the PWA's `sourceLabel`.
private func humanised(_ id: String) -> String {
    let words = id.split(whereSeparator: { $0 == "_" || $0 == "-" || $0.isWhitespace }).joined(separator: " ")
    return words.prefix(1).uppercased() + words.dropFirst()
}

/// Triage status: new → triaged → done (or won't fix).
public enum FeedbackStatus: String, Sendable, Hashable, CaseIterable, Identifiable {
    case new, triaged, done, wontfix

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .new: "New"
        case .triaged: "Triaged"
        case .done: "Done"
        case .wontfix: "Won’t fix"
        }
    }
}

/// A field group asked for with `include` (§9.2). By default only the basics come back; `all` is
/// every group except `source_data`.
public enum FeedbackInclude: String, Sendable, Hashable, CaseIterable {
    case comment, device, build, reporter, triage, screenshots, ingest, all
    case crashLog = "crash_log"
    case sourceData = "source_data"
}

/// How far the server got fetching a submission from Apple (§4.4).
public enum FeedbackIngestState: String, Sendable, Hashable, CaseIterable {
    case complete, partial, failed
}

/// Why a screenshot has no bytes (§2.2).
public enum FeedbackScreenshotError: String, Sendable, Hashable, CaseIterable {
    case tooLarge = "too_large"
    case unsupportedType = "unsupported_type"
    case downloadFailed = "download_failed"
}

/// One feedback item: the basics, and each group that was asked for (nil otherwise).
public struct Feedback: Sendable, Hashable, Identifiable {
    public var id: UUID
    public var source: FeedbackSource
    public var kind: FeedbackKind
    public var submittedAt: Date
    public var status: FeedbackStatus
    /// The comment's first non-blank line, cut to 140 characters; "" without a comment.
    public var summary: String
    public var comment: Comment?
    public var device: Device?
    public var build: Build?
    public var reporter: Reporter?
    public var triage: Triage?
    /// By index; empty for a crash.
    public var screenshots: [Screenshot]?
    public var crashLog: CrashLog?
    public var ingest: Ingest?
    /// The source's own document (its shape depends on `source`), passed through as is; no
    /// screen shows it.
    public var sourceData: JSONValue?

    public init(
        id: UUID, source: FeedbackSource = .testflight, kind: FeedbackKind, submittedAt: Date,
        status: FeedbackStatus, summary: String, comment: Comment? = nil, device: Device? = nil,
        build: Build? = nil, reporter: Reporter? = nil, triage: Triage? = nil, screenshots: [Screenshot]? = nil,
        crashLog: CrashLog? = nil, ingest: Ingest? = nil, sourceData: JSONValue? = nil
    ) {
        self.id = id
        self.source = source
        self.kind = kind
        self.submittedAt = submittedAt
        self.status = status
        self.summary = summary
        self.comment = comment
        self.device = device
        self.build = build
        self.reporter = reporter
        self.triage = triage
        self.screenshots = screenshots
        self.crashLog = crashLog
        self.ingest = ingest
        self.sourceData = sourceData
    }

    public struct Comment: Sendable, Hashable {
        public var text: String?

        public init(text: String?) { self.text = text }
    }

    /// Apple's attributes verbatim (`model` is a machine id such as `iPhone17_2`).
    public struct Device: Sendable, Hashable {
        public var model: String?
        public var family: String?
        public var platform: String?
        public var appPlatform: String?
        public var osVersion: String?
        public var architecture: String?
        public var locale: String?
        public var timeZone: String?
        public var connectionType: String?
        public var pairedAppleWatch: String?
        public var batteryPercent: Int?
        public var screenWidthPt: Int?
        public var screenHeightPt: Int?
        public var appUptimeMs: Int?
        public var diskBytesAvailable: Int?
        public var diskBytesTotal: Int?

        public init(
            model: String? = nil, family: String? = nil, platform: String? = nil, appPlatform: String? = nil,
            osVersion: String? = nil, architecture: String? = nil, locale: String? = nil, timeZone: String? = nil,
            connectionType: String? = nil, pairedAppleWatch: String? = nil, batteryPercent: Int? = nil,
            screenWidthPt: Int? = nil, screenHeightPt: Int? = nil, appUptimeMs: Int? = nil,
            diskBytesAvailable: Int? = nil, diskBytesTotal: Int? = nil
        ) {
            self.model = model
            self.family = family
            self.platform = platform
            self.appPlatform = appPlatform
            self.osVersion = osVersion
            self.architecture = architecture
            self.locale = locale
            self.timeZone = timeZone
            self.connectionType = connectionType
            self.pairedAppleWatch = pairedAppleWatch
            self.batteryPercent = batteryPercent
            self.screenWidthPt = screenWidthPt
            self.screenHeightPt = screenHeightPt
            self.appUptimeMs = appUptimeMs
            self.diskBytesAvailable = diskBytesAvailable
            self.diskBytesTotal = diskBytesTotal
        }
    }

    public struct Build: Sendable, Hashable {
        public var appVersion: String?
        public var buildNumber: String?
        public var bundleId: String?

        public init(appVersion: String?, buildNumber: String?, bundleId: String?) {
            self.appVersion = appVersion
            self.buildNumber = buildNumber
            self.bundleId = bundleId
        }

        /// `0.4.5 (20261021.194105)`, or whichever half is known; nil when neither is.
        public var label: String? {
            switch (appVersion, buildNumber) {
            case (let version?, let build?): "\(version) (\(build))"
            case (let version?, nil): version
            case (nil, let build?): "(\(build))"
            case (nil, nil): nil
            }
        }
    }

    /// Who sent it (TestFlight: the tester).
    public struct Reporter: Sendable, Hashable {
        public var email: String?
        public var firstName: String?
        public var lastName: String?

        public init(email: String?, firstName: String?, lastName: String?) {
            self.email = email
            self.firstName = firstName
            self.lastName = lastName
        }

        /// The name, else the email; nil when neither is known.
        public var displayName: String? {
            let name = [firstName, lastName].compactMap { $0 }.joined(separator: " ")
            return name.isEmpty ? email : name
        }
    }

    public struct Triage: Sendable, Hashable {
        public var note: String?
        public var issueURL: String?
        public var updatedAt: Date

        public init(note: String?, issueURL: String?, updatedAt: Date) {
            self.note = note
            self.issueURL = issueURL
            self.updatedAt = updatedAt
        }
    }

    public struct Screenshot: Sendable, Hashable, Identifiable {
        public var index: Int
        public var available: Bool
        /// The image's path (`/api/v1/feedback/{id}/screenshots/{index}`); nil when not available.
        public var url: String?
        public var width: Int?
        public var height: Int?
        public var contentType: String?
        public var byteSize: Int?
        public var error: FeedbackScreenshotError?

        public var id: Int { index }

        public init(
            index: Int, available: Bool, url: String?, width: Int?, height: Int?, contentType: String?,
            byteSize: Int?, error: FeedbackScreenshotError?
        ) {
            self.index = index
            self.available = available
            self.url = url
            self.width = width
            self.height = height
            self.contentType = contentType
            self.byteSize = byteSize
            self.error = error
        }
    }

    public struct CrashLog: Sendable, Hashable {
        /// Nil for a screenshot, or when Apple no longer had the log.
        public var text: String?
        public var truncated: Bool

        public init(text: String?, truncated: Bool) {
            self.text = text
            self.truncated = truncated
        }
    }

    /// How the server got it from its source.
    public struct Ingest: Sendable, Hashable {
        /// The source's own id for it (TestFlight: Apple's submission id).
        public var sourceId: String
        public var receivedAt: Date
        public var ingestState: FeedbackIngestState
        public var ingestError: String?
        public var webhookEventId: String?

        public init(
            sourceId: String, receivedAt: Date, ingestState: FeedbackIngestState, ingestError: String?,
            webhookEventId: String?
        ) {
            self.sourceId = sourceId
            self.receivedAt = receivedAt
            self.ingestState = ingestState
            self.ingestError = ingestError
            self.webhookEventId = webhookEventId
        }
    }
}

/// One page of feedback, newest first (keyset paging, §9.4).
public struct FeedbackPage: Sendable, Hashable {
    public var items: [Feedback]
    /// Pass back as `cursor` for the next page; nil on the last.
    public var nextCursor: String?

    public init(items: [Feedback], nextCursor: String?) {
        self.items = items
        self.nextCursor = nextCursor
    }
}
