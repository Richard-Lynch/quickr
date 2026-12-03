#if DEBUG
import Foundation
import QuickrCore
import QuickrData
import Synchronization
import UIKit

/// The fake server's TestFlight feedback (`-QuickrUITest`, feedback.md §9): three items, newest
/// first (a screenshot with one of its two images missing, a triaged crash with its log, a done
/// screenshot), the status PATCH (`FeedbackUITests`), and generated PNG screenshots. Every group
/// but `source_data` is always filled, whatever `include` asked for; one page, no cursor.
enum FakeFeedback {
    static let screenshotId = UUID(uuidString: "00000000-0000-4000-8000-0000000000c1")!
    static let crashId = UUID(uuidString: "00000000-0000-4000-8000-0000000000c2")!
    static let doneId = UUID(uuidString: "00000000-0000-4000-8000-0000000000c3")!

    private static let statuses = Mutex([screenshotId: "new", crashId: "triaged", doneId: "done"])
    /// Triage fields a PATCH set, by item: a nil value is a cleared field.
    private static let triage = Mutex([UUID: [String: String?]]())

    static func route(_ request: HTTPRequest, headers: HTTPHeaders) -> HTTPResponse? {
        let path = request.url.path()
        guard path == "/api/v1/feedback" || path.hasPrefix("/api/v1/feedback/") else { return nil }
        let parts = path.split(separator: "/").map(String.init)  // api v1 feedback {id} screenshots {i}
        func json(_ status: Int, _ object: Any) -> HTTPResponse {
            HTTPResponse(
                status: status, headers: headers, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
        }
        let notFound = json(404, ["code": "not_found", "detail": "feedback not found", "errors": []] as [String: Any])
        if parts.count == 3, request.method == .get {
            let wanted = Set(
                (URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                    .filter { $0.name == "status" }.compactMap(\.value))
            let items = [screenshotId, crashId, doneId].compactMap(item).filter {
                wanted.isEmpty || wanted.contains($0["status"] as? String ?? "")
            }
            return json(200, ["items": items, "next_cursor": NSNull()] as [String: Any])
        }
        guard parts.count >= 4, let id = UUID(uuidString: parts[3]), var object = item(id) else { return notFound }
        if parts.count == 4, request.method == .get { return json(200, object) }
        if parts.count == 4, request.method == .patch {
            if let body = request.body.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) {
                if let status = body["status"] as? String {
                    statuses.withLock { $0[id] = status }
                    object["status"] = status
                }
                // The note and issue link as sent (null clears), kept for the rest of the launch.
                for key in ["note", "issue_url"] where body.keys.contains(key) {
                    let value = body[key] as? String
                    triage.withLock { $0[id, default: [:]][key] = .some(value) }
                }
                object = item(id) ?? object
            }
            for group in ["comment", "device", "build", "reporter", "screenshots", "crash_log", "ingest"] {
                object[group] = NSNull()
            }
            return json(200, object)
        }
        if parts.count == 6, parts[4] == "screenshots", request.method == .get, let index = Int(parts[5]),
            let png = image(id: id, index: index)
        {
            var image = headers
            image["Content-Type"] = "image/png"
            return HTTPResponse(status: 200, headers: image, body: png)
        }
        return notFound
    }

    /// The item with every group but `source_data`.
    private static func item(_ id: UUID) -> [String: Any]? {
        guard let status = statuses.withLock({ $0[id] }) else { return nil }
        let now = Date()
        func ago(_ hours: Double) -> String { WireDate.format(now.addingTimeInterval(-hours * 3600)) }
        func shot(_ index: Int, available: Bool) -> [String: Any] {
            [
                "index": index, "available": available,
                "url": available ? "/api/v1/feedback/\(id.wireString)/screenshots/\(index)" : NSNull(),
                "width": 1320, "height": 2868, "content_type": available ? "image/png" : NSNull(),
                "byte_size": available ? 48_213 : NSNull(), "error": available ? NSNull() : "download_failed",
            ]
        }
        let device: [String: Any] = [
            "model": "iPhone17_2", "family": "IPHONE", "platform": "IOS", "app_platform": "IOS",
            "os_version": "26.1", "architecture": "arm64e", "locale": "en-GB", "time_zone": "Europe/London",
            "connection_type": "WIFI", "paired_apple_watch": NSNull(), "battery_percent": 64,
            "screen_width_pt": 440, "screen_height_pt": 956, "app_uptime_ms": 754_000,
            "disk_bytes_available": 69_222_400_000, "disk_bytes_total": 511_414_849_536,
        ]
        let reporter: [String: Any] = ["email": "tester@example.com", "first_name": "Test", "last_name": "Tester"]
        var object: [String: Any] = [
            "id": id.wireString, "status": status, "source": "testflight", "device": device, "reporter": reporter,
            "source_data": NSNull(),
            "build": ["app_version": "0.4.5", "build_number": "20261201.092155", "bundle_id": "com.bahumia.quickr"],
        ]
        let (comment, submitted, note, issue): (String, Double, Any, Any)
        switch id {
        case screenshotId:
            comment = "The timer skips a lap when the screen locks.\n\nSteps: start a run, lock, wait a minute."
            (submitted, note, issue) = (2, NSNull(), NSNull())
            object["kind"] = "screenshot"
            object["screenshots"] = [shot(0, available: true), shot(1, available: false)]
            object["crash_log"] = ["text": NSNull(), "truncated": false]
        case crashId:
            comment = "Crashed while in the background"
            (submitted, note, issue) = (26, "Reproduced on 0.4.5.", "https://github.com/Richard-Lynch/quickr/issues/1")
            object["kind"] = "crash"
            object["screenshots"] = [Any]()
            object["crash_log"] = [
                "text":
                    "Incident Identifier: 0D1F0C1E-4B5A-4968-8778-000000000001\nHardware Model: iPhone17,2\n"
                    + "Process: trackR [1234]\nException Type: EXC_CRASH (SIGABRT)\n\nThread 0 Crashed:\n"
                    + "0   libsystem_kernel.dylib  0x0000000100000000 __pthread_kill + 8\n",
                "truncated": false,
            ]
        default:
            comment = "Cobalt looks washed out in dark mode"
            (submitted, note, issue) = (72, "Fixed in the theme tokens.", NSNull())
            object["kind"] = "screenshot"
            object["screenshots"] = [shot(0, available: true)]
            object["crash_log"] = ["text": NSNull(), "truncated": false]
        }
        object["submitted_at"] = ago(submitted)
        object["summary"] = comment.split(separator: "\n").first.map(String.init) ?? ""
        object["comment"] = ["text": comment]
        var fields: [String: Any] = ["note": note, "issue_url": issue, "updated_at": ago(1)]
        for (key, value) in triage.withLock({ $0[id] ?? [:] }) { fields[key] = value ?? NSNull() }
        object["triage"] = fields
        object["ingest"] = [
            "source_id": "AD8JvKbr0BK0Cj9OnM6WO6I", "received_at": ago(submitted), "ingest_state": "complete",
            "ingest_error": NSNull(), "webhook_event_id": NSNull(),
        ]
        return object
    }

    /// A phone-shaped PNG: a gradient, a fake toolbar and a label, different per item and index.
    private static func image(id: UUID, index: Int) -> Data? {
        guard id != crashId, index == 0 else { return nil }
        let size = CGSize(width: 220, height: 478)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let hue: CGFloat = id == screenshotId ? 0.58 : 0.08
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            let colors = [
                UIColor(hue: hue, saturation: 0.55, brightness: 0.95, alpha: 1).cgColor,
                UIColor(hue: hue + 0.1, saturation: 0.7, brightness: 0.6, alpha: 1).cgColor,
            ]
            if let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(
                    gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            UIColor.white.withAlphaComponent(0.85).setFill()
            UIBezierPath(roundedRect: CGRect(x: 16, y: 40, width: size.width - 32, height: 56), cornerRadius: 14).fill()
            UIBezierPath(roundedRect: CGRect(x: 16, y: 112, width: size.width - 32, height: 120), cornerRadius: 14)
                .fill()
            let label = id == screenshotId ? "Lap 3 · 01:42" : "Cobalt · dark"
            (label as NSString).draw(
                at: CGPoint(x: 28, y: 58),
                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 17), .foregroundColor: UIColor.darkGray])
        }
    }
}
#endif
