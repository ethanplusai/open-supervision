import Darwin
import Foundation

struct ScanProgress: Decodable {
    var scanned = 0
    var total = 0
    var skipped = 0
}

struct HistoryQuery: Encodable, Equatable {
    var level = -1
    var status = "all"
    var reviewed: [String] = []
    var session: String?
    var source: String?
    var text = ""
    var offset = 0
    var limit = 100
    var sort = "severity"
    var category: String?
    var anchor: String?

    static func forQuestion(_ text: String, sources: [Source], markers: Set<String>) -> HistoryQuery {
        let words = text.lowercased()
        let topics = [
            ("sql", "Database"), ("migration", "Database"), ("database", "Database"), ("deploy", "Deployment"),
            ("instruction", "Instructions"), ("delet", "Files"), ("remov", "Files"), ("merge", "Git"),
            ("push", "Git"), ("permission", "Access"),
        ]
        let category = topics.first { words.contains($0.0) }?.1
        let source = sources.first { words.contains($0.name.lowercased()) }?.name
        let newest = ["recent", "latest", "last", "today", "change"].contains { words.contains($0) }
        return HistoryQuery(
            reviewed: Array(markers), source: source, limit: 60, sort: newest ? "newest" : "severity",
            category: category)
    }
}

enum HistoryReader {
    // A scope change cancels the helper, including during a large search.
    final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private let process = Process()
        private var stopped = false
        func cancel() {
            lock.lock()
            defer { lock.unlock() }
            stopped = true
            if process.isRunning { process.terminate() }
        }
        private func launch() throws {
            lock.lock()
            defer { lock.unlock() }
            guard !stopped else { throw CancellationError() }
            try process.run()
        }
        func run(option: String?, input: Data?, progress: @escaping @Sendable (ScanProgress) -> Void) throws -> Data
        {
            guard let script = Bundle.main.url(forResource: "history", withExtension: "py") else {
                throw Reader.Failure.missing
            }
            let out = Pipe()
            let stdin = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-I", "-B", script.path] + (option.map { [$0] } ?? [])
            process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
            process.standardInput = stdin
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            try launch()
            defer { cancel() }
            defer { try? stdin.fileHandleForWriting.close() }
            if let input {
                guard input.count <= 2 * 1024 * 1024,
                    fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0
                else { throw Reader.Failure.invalid }
                try stdin.fileHandleForWriting.write(contentsOf: input)
            }
            try stdin.fileHandleForWriting.close()
            let decoder = JSONDecoder()
            var buffer = Data()
            var result: Data?
            while true {
                let bytes = out.fileHandleForReading.availableData
                if bytes.isEmpty { break }
                buffer.append(bytes)
                guard buffer.count < 8_000_000 else { throw Reader.Failure.invalid }
                while let i = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<i])
                    buffer.removeSubrange(...i)
                    if option == nil, line.count < 100,
                        let update = try? decoder.decode(ScanProgress.self, from: line)
                    {
                        progress(update)
                    } else {
                        result = line
                    }
                }
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0, let result else { throw Reader.Failure.invalid }
            return result
        }
    }

    private static func run<T: Decodable>(
        _ type: T.Type, option: String? = nil, input: Data? = nil,
        progress: @escaping @Sendable (ScanProgress) -> Void = { _ in }
    ) async throws -> T {
        let job = Job()
        return try await withTaskCancellationHandler {
            let value = try await Task.detached(priority: .utility) {
                let raw = try job.run(option: option, input: input, progress: progress)
                return try JSONDecoder().decode(T.self, from: raw)
            }.value
            try Task.checkCancellation()
            return value
        } onCancel: {
            job.cancel()
        }
    }
    static func query(_ query: HistoryQuery) async throws -> Report {
        try await run(Report.self, option: "--query", input: JSONEncoder().encode(query))
    }
    static func scan(progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> Report {
        try await run(Report.self, progress: progress)
    }
    static func request(_ record: Event) async throws -> String {
        struct Excerpt: Decodable { let request: String }
        let input = try JSONEncoder().encode(["id": record.id, "session": record.session])
        return try await run(Excerpt.self, option: "--request", input: input).request
    }
}

enum Scope: String, CaseIterable {
    case recent = "Last 24 hours"
    case history = "History"
}

extension Report {
    var highPending: Int { pendingHigh ?? flags.filter { $0.level == 2 }.count }
    var mediumPending: Int { pendingMedium ?? flags.filter { $0.level == 1 }.count }

    // Keep the alert in memory for this day if rapid activity pushes it out of the live tail.
    func carryingFlags(from older: Report, now: Date = Date()) -> Report {
        guard !indexed, !older.indexed else { return self }
        let ids = Set(events.map(\.id))
        let carry = older.flags.filter { !ids.contains($0.id) && now.timeIntervalSince($0.date) < 86400 }
        guard !carry.isEmpty else { return self }
        let allFlags = (flags + carry).sorted { $0.time > $1.time }.prefix(600)
        let combined = (Array(allFlags) + events.filter { !$0.flagged }).sorted { $0.time > $1.time }
        return Report(sessions: sessions, actions: actions, sources: sources, events: combined, limited: true)
    }

    func offlineAnswer(_ question: String, event: Event?, reviewed: Set<String>) -> String {
        if let event {
            return
                "\(event.source) · \(event.project) · \(event.outcome)\n\(event.detail) Verify the scope in the original session."
        }
        let words = question.lowercased()
        let category = ["database", "deployment", "instructions", "git", "access"].first { words.contains($0) }
        let source = sources.first { words.contains($0.name.lowercased()) }
        let hits = events.filter { row in
            (source == nil || row.source == source?.name)
                && (category == nil || row.category.lowercased() == category)
        }.sorted(by: Event.severityOrder)
        let summary =
            "\(actions.formatted()) tool calls across \(sessions.formatted()) sessions. \(flagCount.formatted()) flagged."
        let examples = hits.prefix(3).map { "\($0.source) · \($0.project) · \($0.title) (\($0.outcome))" }
        return "No compatible local model replied. Here’s a rule-based summary.\n\(summary)\n"
            + (examples.isEmpty ? "No matching examples in this view." : examples.joined(separator: "\n"))
    }
}
