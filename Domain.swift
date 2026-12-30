import Foundation

struct Source: Codable, Identifiable {
    var id: String { name }
    let name: String, available: Bool, sessions: Int, actions: Int
}

struct Event: Codable, Identifiable, Hashable {
    let id: String, time: Double, source: String, project: String, session: String
    let title: String, detail: String
    var request: String
    let outcome: String, category: String, level: Int
    var delegated: Bool?
    var date: Date { Date(timeIntervalSince1970: time) }
    static func severityOrder(_ a: Event, _ b: Event) -> Bool {
        if a.level != b.level { return a.level > b.level }
        if a.time != b.time { return a.time > b.time }
        return a.id < b.id
    }
    var severity: String { level == 2 ? "High" : level == 1 ? "Medium" : "Routine" }
    var flagged: Bool { level > 0 }
    // An attempt can later succeed. The changed outcome deserves a fresh look.
    var reviewKey: String { id + ":" + outcome + ":" + title }
    var subtitle: String { source + (delegated == true ? " subagent" : "") + "  ·  " + project }
    var symbol: String {
        switch category {
        case "Database": "cylinder.split.1x2"
        case "Access": "key"
        case "Scope": "scope"
        case "Deployment", "Publishing": "shippingbox"
        case "Instructions": "list.clipboard"
        case "Git": "point.3.connected.trianglepath.dotted"
        case "Inspection": "magnifyingglass"
        case "Checks": "hammer"
        case "Files": "doc.text"
        case "Messages": "envelope"
        case "Shell": "terminal"
        default: "wrench.and.screwdriver"
        }
    }
    func matches(_ term: String) -> Bool {
        term.isEmpty
            || [source, project, title, category, detail, outcome, request].contains {
                $0.localizedCaseInsensitiveContains(term)
            }
    }
}

struct Report: Codable {
    let sessions: Int, actions: Int, sources: [Source], events: [Event], limited: Bool
    var fingerprint: String?
    var high, medium, routine, skipped, scanned, total, matched, pendingHigh, pendingMedium: Int?
    var indexedAt: Double?
    var start: Int?
    var indexed: Bool { (indexedAt ?? 0) > 0 }
    var flagCount: Int {
        (high ?? flags.filter { $0.level == 2 }.count) + (medium ?? flags.filter { $0.level == 1 }.count)
    }
    func pending(_ markers: Set<String>) -> [Event] {
        flags.filter { !markers.contains($0.reviewKey) }.sorted(by: Event.severityOrder)
    }
    var flags: [Event] { events.filter(\.flagged) }
    var readable: Bool { sources.contains(where: \.available) }
    static let empty = Report(sessions: 0, actions: 0, sources: [], events: [], limited: true)

    func context(for event: Event?, question: String, reviewed: Set<String>, checked: Date?) -> String {
        // Give the model short, directly inspectable evidence. Never pass raw transcript records.
        let terms = Set(question.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
            .subtracting([
                "the", "and", "what", "that", "from", "were", "this", "with", "did", "was", "about", "any",
            ])
            .filter { $0.count > 2 }
        let candidates: [Event]
        if let event {
            candidates = [event]
        } else {
            let scored = events.map { record -> (Event, Int) in
                let fields = [record.project, record.source, record.title, record.category, record.detail].joined(
                    separator: " "
                ).lowercased()
                let score =
                    terms.filter { fields.contains($0) }.count * 10
                    + (record.flagged ? (reviewed.contains(record.reviewKey) ? 1 : 4) : 0)
                return (record, score)
            }
            candidates = scored.sorted { $0.1 > $1.1 }.prefix(20).map(\.0)
        }
        let dateFormat = ISO8601DateFormatter()
        dateFormat.timeZone = .current
        var info: [String: Any] = [
            "sampled_at": checked.map { dateFormat.string(from: $0) } ?? "unknown",
            "scope": event == nil
                ? (indexed ? "Examples from the history index" : "Selected events in a partial 24-hour sample")
                : "Only the selected event",
            "sources": sources.map {
                ["source": $0.name, "available": $0.available, "sessions": $0.sessions, "actions": $0.actions]
                    as [String: Any]
            },
            "total_sampled_actions": actions, "sessions": sessions, "flagged": flagCount,
            "pending": pendingHigh.map { $0 + (pendingMedium ?? 0) } ?? pending(reviewed).count,
        ]
        var examples = [[String: Any]]()
        var budget = 6300
        for record in candidates {
            var entry: [String: Any] = [
                "agent": record.source + (record.delegated == true ? " subagent" : ""), "project": record.project,
                "time": dateFormat.string(from: record.date), "tool_event": record.title,
                "description": record.detail,
                "outcome": record.outcome, "flagged": record.flagged,
                "reviewed": reviewed.contains(record.reviewKey),
            ]
            if !record.request.isEmpty, record.flagged || event != nil {
                entry["request_excerpt"] = record.request
            }
            guard let size = try? JSONSerialization.data(withJSONObject: entry).count, size <= budget else {
                continue
            }
            budget -= size
            examples.append(entry)
        }
        info["examples"] = examples
        guard let bytes = try? JSONSerialization.data(withJSONObject: info, options: [.sortedKeys]) else {
            return "{}"
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

enum Reader {
    enum Failure: Error { case missing, invalid }
    struct Idle: Decodable { let unchanged: String }
    static func sample(previous: Report? = nil) throws -> Report {
        guard let script = Bundle.main.url(forResource: "monitor", withExtension: "py") else {
            throw Failure.missing
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-B", script.path] + (previous?.fingerprint.map { [$0] } ?? [])
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 18, execute: timeout)
        defer { timeout.cancel() }
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, bytes.count < 8_000_000 else { throw Failure.invalid }
        if let previous, let idle = try? JSONDecoder().decode(Idle.self, from: bytes),
            idle.unchanged == previous.fingerprint
        {
            return previous
        }
        return try JSONDecoder().decode(Report.self, from: bytes)
    }
}

struct Line: Identifiable {
    let id = UUID()
    let user: Bool, body: String
    let context: Event?
    var label: String = "Local"
}

enum Page: String, CaseIterable, Identifiable {
    case monitor = "Monitor"
    case review = "Review"
    case activity = "Activity"
    case agents = "Agents"
    case chat = "Ask locally"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .monitor: "eye.fill"
        case .review: "flag.fill"
        case .activity: "waveform.path.ecg"
        case .agents: "square.stack.3d.up.fill"
        case .chat: "bubble.left.and.bubble.right.fill"
        }
    }
}
