import Foundation
import QuickrCore

/// `FeedbackOut` (listFeedback items, getFeedback, updateFeedback; feedback.md §9.3). Every key
/// is always present: a group is null unless `include` asked for it, so each group decodes with
/// `@RequiredKey` and a missing key fails.
public struct FeedbackDTO: Codable, Sendable, Hashable, WireResponse {
    public var id: String
    /// Open strings: an unknown source or kind maps to `.other` (feedback.md §18).
    public var source: String
    public var kind: String
    public var submittedAt: Date
    public var status: String
    public var summary: String
    @RequiredKey public var comment: FeedbackCommentDTO?
    @RequiredKey public var device: FeedbackDeviceDTO?
    @RequiredKey public var build: FeedbackBuildDTO?
    @RequiredKey public var reporter: FeedbackReporterDTO?
    @RequiredKey public var triage: FeedbackTriageDTO?
    @RequiredKey public var screenshots: [FeedbackScreenshotDTO]?
    @RequiredKey public var crashLog: FeedbackCrashLogDTO?
    @RequiredKey public var ingest: FeedbackIngestDTO?
    /// Free-form: its keys are the source's and none is required.
    @RequiredKey public var sourceData: JSONValue?

    enum CodingKeys: String, CodingKey {
        case id, source, kind, status, summary, comment, device, build, reporter, triage, screenshots, ingest
        case submittedAt = "submitted_at"
        case crashLog = "crash_log"
        case sourceData = "source_data"
    }

    public func toDomain() throws -> Feedback {
        Feedback(
            id: try .wire(id, "feedback.id"), source: FeedbackSource(rawValue: source),
            kind: FeedbackKind(rawValue: kind), submittedAt: submittedAt,
            status: try wireEnum(status, "feedback.status"),
            summary: summary, comment: comment?.toDomain(), device: device?.toDomain(), build: build?.toDomain(),
            reporter: reporter?.toDomain(), triage: triage?.toDomain(), screenshots: try screenshots?.toDomain(),
            crashLog: crashLog?.toDomain(), ingest: try ingest?.toDomain(), sourceData: sourceData)
    }
}

/// `FeedbackPage` (listFeedback): keyset paging, not the offset `PageDTO`.
public struct FeedbackPageDTO: Codable, Sendable, Hashable, WireResponse {
    public var items: [FeedbackDTO]
    @RequiredKey public var nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
    }

    public func toDomain() throws -> FeedbackPage {
        FeedbackPage(items: try items.toDomain(), nextCursor: nextCursor)
    }
}

public struct FeedbackCommentDTO: Codable, Sendable, Hashable, DomainConvertible {
    @RequiredKey public var text: String?

    public func toDomain() -> Feedback.Comment { Feedback.Comment(text: text) }
}

public struct FeedbackDeviceDTO: Codable, Sendable, Hashable, DomainConvertible {
    @RequiredKey public var model: String?
    @RequiredKey public var family: String?
    @RequiredKey public var platform: String?
    @RequiredKey public var appPlatform: String?
    @RequiredKey public var osVersion: String?
    @RequiredKey public var architecture: String?
    @RequiredKey public var locale: String?
    @RequiredKey public var timeZone: String?
    @RequiredKey public var connectionType: String?
    @RequiredKey public var pairedAppleWatch: String?
    @RequiredKey public var batteryPercent: Int?
    @RequiredKey public var screenWidthPt: Int?
    @RequiredKey public var screenHeightPt: Int?
    @RequiredKey public var appUptimeMs: Int?
    @RequiredKey public var diskBytesAvailable: Int?
    @RequiredKey public var diskBytesTotal: Int?

    enum CodingKeys: String, CodingKey {
        case model, family, platform, architecture, locale
        case appPlatform = "app_platform"
        case osVersion = "os_version"
        case timeZone = "time_zone"
        case connectionType = "connection_type"
        case pairedAppleWatch = "paired_apple_watch"
        case batteryPercent = "battery_percent"
        case screenWidthPt = "screen_width_pt"
        case screenHeightPt = "screen_height_pt"
        case appUptimeMs = "app_uptime_ms"
        case diskBytesAvailable = "disk_bytes_available"
        case diskBytesTotal = "disk_bytes_total"
    }

    public func toDomain() -> Feedback.Device {
        Feedback.Device(
            model: model, family: family, platform: platform, appPlatform: appPlatform, osVersion: osVersion,
            architecture: architecture, locale: locale, timeZone: timeZone, connectionType: connectionType,
            pairedAppleWatch: pairedAppleWatch, batteryPercent: batteryPercent, screenWidthPt: screenWidthPt,
            screenHeightPt: screenHeightPt, appUptimeMs: appUptimeMs, diskBytesAvailable: diskBytesAvailable,
            diskBytesTotal: diskBytesTotal)
    }
}

public struct FeedbackBuildDTO: Codable, Sendable, Hashable, DomainConvertible {
    @RequiredKey public var appVersion: String?
    @RequiredKey public var buildNumber: String?
    @RequiredKey public var bundleId: String?

    enum CodingKeys: String, CodingKey {
        case appVersion = "app_version"
        case buildNumber = "build_number"
        case bundleId = "bundle_id"
    }

    public func toDomain() -> Feedback.Build {
        Feedback.Build(appVersion: appVersion, buildNumber: buildNumber, bundleId: bundleId)
    }
}

public struct FeedbackReporterDTO: Codable, Sendable, Hashable, DomainConvertible {
    @RequiredKey public var email: String?
    @RequiredKey public var firstName: String?
    @RequiredKey public var lastName: String?

    enum CodingKeys: String, CodingKey {
        case email
        case firstName = "first_name"
        case lastName = "last_name"
    }

    public func toDomain() -> Feedback.Reporter {
        Feedback.Reporter(email: email, firstName: firstName, lastName: lastName)
    }
}

public struct FeedbackTriageDTO: Codable, Sendable, Hashable, DomainConvertible {
    @RequiredKey public var note: String?
    @RequiredKey public var issueUrl: String?
    public var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case note
        case issueUrl = "issue_url"
        case updatedAt = "updated_at"
    }

    public func toDomain() -> Feedback.Triage {
        Feedback.Triage(note: note, issueURL: issueUrl, updatedAt: updatedAt)
    }
}

public struct FeedbackScreenshotDTO: Codable, Sendable, Hashable, DomainConvertible {
    public var index: Int
    public var available: Bool
    @RequiredKey public var url: String?
    @RequiredKey public var width: Int?
    @RequiredKey public var height: Int?
    @RequiredKey public var contentType: String?
    @RequiredKey public var byteSize: Int?
    @RequiredKey public var error: String?

    enum CodingKeys: String, CodingKey {
        case index, available, url, width, height, error
        case contentType = "content_type"
        case byteSize = "byte_size"
    }

    public func toDomain() throws -> Feedback.Screenshot {
        Feedback.Screenshot(
            index: index, available: available, url: url, width: width, height: height, contentType: contentType,
            byteSize: byteSize, error: try error.map { try wireEnum($0, "screenshot.error") })
    }
}

public struct FeedbackCrashLogDTO: Codable, Sendable, Hashable, DomainConvertible {
    @RequiredKey public var text: String?
    public var truncated: Bool

    public func toDomain() -> Feedback.CrashLog { Feedback.CrashLog(text: text, truncated: truncated) }
}

public struct FeedbackIngestDTO: Codable, Sendable, Hashable, DomainConvertible {
    public var sourceId: String
    public var receivedAt: Date
    public var ingestState: String
    @RequiredKey public var ingestError: String?
    @RequiredKey public var webhookEventId: String?

    enum CodingKeys: String, CodingKey {
        case sourceId = "source_id"
        case receivedAt = "received_at"
        case ingestState = "ingest_state"
        case ingestError = "ingest_error"
        case webhookEventId = "webhook_event_id"
    }

    public func toDomain() throws -> Feedback.Ingest {
        Feedback.Ingest(
            sourceId: sourceId, receivedAt: receivedAt, ingestState: try wireEnum(ingestState, "ingest.ingest_state"),
            ingestError: ingestError, webhookEventId: webhookEventId)
    }
}

/// `FeedbackUpdate` (updateFeedback, §9.5): only the fields that are set go on the wire. An absent
/// field is unchanged; a `null` note or issue URL clears it; `status` is never null.
public struct FeedbackUpdateDTO: Codable, Sendable, Hashable {
    public static let maxNoteLength = 4000
    public static let maxIssueURLLength = 2048

    public var status: FeedbackStatus?
    public var note: Nullable<String>
    public var issueURL: Nullable<String>

    enum CodingKeys: String, CodingKey {
        case status, note
        case issueURL = "issue_url"
    }

    public init(status: FeedbackStatus? = nil, note: Nullable<String> = .absent, issueURL: Nullable<String> = .absent) {
        self.status = status
        self.note = note
        self.issueURL = issueURL
    }

    /// Refuses what the server refuses with a 422: a null status, an unknown one, an issue URL that
    /// isn't `http(s)://` without whitespace, and over-long fields.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decodeNullable(String.self, forKey: .status) {
        case .absent: status = nil
        case .null:
            throw DecodingError.dataCorruptedError(
                forKey: .status, in: container, debugDescription: "status can't be null")
        case .value(let raw):
            guard let value = FeedbackStatus(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .status, in: container, debugDescription: "unknown status \(raw)")
            }
            status = value
        }
        note = try container.decodeNullable(String.self, forKey: .note)
        issueURL = try container.decodeNullable(String.self, forKey: .issueURL)
        if case .value(let text) = note, text.unicodeScalars.count > Self.maxNoteLength {
            throw DecodingError.dataCorruptedError(forKey: .note, in: container, debugDescription: "note too long")
        }
        if case .value(let url) = issueURL, !Self.isValidIssueURL(url) {
            throw DecodingError.dataCorruptedError(
                forKey: .issueURL, in: container, debugDescription: "issue_url must be http(s) without whitespace")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(status?.rawValue, forKey: .status)
        try container.encode(note, forKey: .note)
        try container.encode(issueURL, forKey: .issueURL)
    }

    /// The server's rule: `https?://\S+` (lowercase scheme), at most 2048 code points (Python's
    /// `len`, not Swift's grapheme count).
    public static func isValidIssueURL(_ text: String) -> Bool {
        guard text.unicodeScalars.count <= maxIssueURLLength, !text.contains(where: \.isWhitespace) else {
            return false
        }
        return ["http://", "https://"].contains { text.hasPrefix($0) && text.count > $0.count }
    }
}

/// A feedback screenshot (getFeedbackScreenshot): image bytes, not JSON, so it has no fixture.
public struct ImageBody: Sendable, Hashable, WireResponse {
    public var data: Data

    public init(data: Data) { self.data = data }

    public init(from decoder: any Decoder) throws {
        throw ContractError.invalid("image bodies are not JSON")
    }

    public static func decode(_ data: Data, using decoder: JSONDecoder) throws -> ImageBody { ImageBody(data: data) }

    public func toDomain() -> Data { data }
}

/// A wire enum string as its domain enum, or `ContractError`.
private func wireEnum<Value: RawRepresentable>(_ raw: String, _ field: String) throws -> Value
where Value.RawValue == String {
    guard let value = Value(rawValue: raw) else { throw ContractError.invalid("unknown \(field): \(raw)") }
    return value
}
