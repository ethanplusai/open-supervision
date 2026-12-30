import Combine
import SwiftUI

@MainActor
final class Supervision: ObservableObject {
    @Published var page = Page.monitor
    @Published var scope = Scope.recent
    @Published var history = Report.empty
    @Published var progress: ScanProgress?
    @Published var historyError: String?
    @Published private(set) var modelChoice: LocalAdvisor.Choice
    @Published private(set) var installedModels: [LocalAdvisor.Installed] = []
    @Published private(set) var checkingModels = false
    @Published private(set) var ollamaUnavailable = false
    private var modelTask: Task<Void, Never>?
    private let discoverModels: () async throws -> [LocalAdvisor.Installed]
    @Published var initialLevel = -1
    @Published var timelineKey = UUID()
    private var scanTask: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?
    var display: Report { scope == .recent ? report : history }
    var indexDate: Date? { history.indexed ? history.indexedAt.map(Date.init(timeIntervalSince1970:)) : nil }
    var overviewFlags: [Event] {
        let list = display.pending(reviewed)
        var types = Set<String>()
        var chosen = list.filter { $0.level == list.first?.level && types.insert($0.title).inserted }.prefix(3)
            .map { $0 }
        for event in list where chosen.count < 3 && !chosen.contains(event) { chosen.append(event) }
        return chosen
    }
    var highCount: Int { scope == .history ? history.highPending : pending.filter { $0.level == 2 }.count }
    var mediumCount: Int { scope == .history ? history.mediumPending : pending.filter { $0.level == 1 }.count }
    var pendingCount: Int { highCount + mediumCount }
    var activeModel: LocalAdvisor.Installed? {
        LocalAdvisor.resolve(modelChoice, in: installedModels)
    }
    var assistantLabel: String {
        if let activeModel { return activeModel.label }
        if modelChoice == .rules { return "Rules only" }
        if checkingModels { return "Checking local models…" }
        return "Rule-based summary"
    }

    func refreshModel(explicit: Bool = false) {
        guard modelChoice != .rules || explicit else { return }
        modelTask?.cancel()
        checkingModels = true
        modelTask = Task {
            let list = try? await discoverModels()
            guard !Task.isCancelled else { return }
            installedModels = list ?? []
            ollamaUnavailable = list == nil
            checkingModels = false
            modelTask = nil
        }
    }

    func chooseModel(_ choice: LocalAdvisor.Choice) {
        guard choice != modelChoice, !thinking else { return }
        if case .installed = choice, !installedModels.contains(where: { $0.choice == choice }) { return }
        stopExplanation()
        notes.removeAll()
        seen.removeAll()
        modelChoice = choice
        prefs.set(try? JSONEncoder().encode(choice), forKey: "localModelChoice")
        if choice == .rules {
            modelTask?.cancel()
            modelTask = nil
            checkingModels = false
        } else {
            refreshModel()
        }
    }

    func setScope(_ next: Scope) {
        scope = next
        selected = nil
        sourceFilter = nil
        sessionFilter = nil
        initialLevel = -1
        timelineKey = UUID()
        prefs.set(next.rawValue, forKey: "scope")
    }

    func loadHistory(preferHistory: Bool = false) {
        #if !PREVIEW
            historyTask?.cancel()
            let q = HistoryQuery(level: 3, status: "pending", reviewed: Array(reviewed), limit: 60)
            historyTask = Task {
                do {
                    let saved = try await HistoryReader.query(q)
                    guard !Task.isCancelled else { return }
                    history = saved
                    if preferHistory && saved.indexed && page == .monitor { setScope(.history) }
                } catch {
                    if !Task.isCancelled {
                        historyError = "Couldn’t read the history index. Try scanning again."
                    }
                }
            }
        #endif
    }

    func scanHistory() {
        guard progress == nil, !paused else { return }
        #if !PREVIEW
            historyError = nil
            progress = ScanProgress()
            scanTask = Task {
                do {
                    let snapshot = try await HistoryReader.scan { [weak self] update in
                        Task { @MainActor in if self?.progress != nil { self?.progress = update } }
                    }
                    guard !Task.isCancelled else { return }
                    history = snapshot
                    if page == .monitor { setScope(.history) }
                    loadHistory()
                } catch {
                    guard !Task.isCancelled else { return }
                    historyError =
                        "History scan interrupted. Check free space and local file access, then try again."
                }
                progress = nil
                scanTask = nil
            }
        #endif
    }

    func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        progress = nil
    }
    func shutDown() {
        stopScan()
        historyTask?.cancel()
        modelTask?.cancel()
        timer?.invalidate()
        stopExplanation()
        stop()
    }
    @Published private(set) var report = Report.empty
    @Published private(set) var checked: Date?
    @Published private(set) var sampling = false
    @Published private(set) var failure: String?
    @Published private(set) var paused: Bool
    @Published private(set) var reviewed: Set<String>
    @Published var selected: Event?
    @Published var sourceFilter: String?
    @Published var sessionFilter: String?
    @Published var draft = ""
    @Published var attached: Event?
    @Published private(set) var lines: [Line] = []
    @Published private(set) var chatError: String?
    @Published private(set) var thinking = false
    @Published private(set) var autoExplain: Bool
    @Published private(set) var notes: [String: String] = [:]
    @Published private(set) var explaining: String?
    @Published private(set) var explainError: String?
    private var seen = Set<String>()
    private var answerTask: Task<Void, Never>?
    private var noteTask: Task<Void, Never>?
    private var timer: Timer?
    private var generation = 0
    private let prefs: UserDefaults

    init(
        prefs: UserDefaults = .standard,
        discoverModels: @escaping () async throws -> [LocalAdvisor.Installed] = LocalAdvisor.discover
    ) {
        self.prefs = prefs
        self.discoverModels = discoverModels
        if let data = prefs.data(forKey: "localModelChoice") {
            modelChoice = (try? JSONDecoder().decode(LocalAdvisor.Choice.self, from: data)) ?? .rules
        } else {
            modelChoice = .automatic
        }
        paused = prefs.bool(forKey: "paused")
        autoExplain = prefs.bool(forKey: "explain")
        reviewed = Set(prefs.stringArray(forKey: "reviewed") ?? [])
    }
    var pending: [Event] { report.pending(reviewed) }
    var status: String {
        if paused { return "Paused" }
        if failure != nil { return "Check failed" }
        if checked == nil { return "Checking" }
        if !report.readable { return "No sources" }
        return "Monitoring"
    }

    func start() {
        if timer == nil {
            loadHistory(preferHistory: prefs.string(forKey: "scope") != Scope.recent.rawValue)
            refreshModel()
        }
        timer?.invalidate()
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scan(reuse: true) }
        }
        timer.tolerance = 3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        scan()
    }

    func scan(reuse: Bool = false) {
        guard !sampling && !paused else { return }
        #if PREVIEW
            accept(Preview.sample)
            return
        #else
            let ticket = generation
            let prior = reuse && failure == nil ? report : nil
            sampling = true
            Task {
                let result = await Task.detached(priority: .utility) {
                    Result { try Reader.sample(previous: prior) }
                }.value
                sampling = false
                guard generation == ticket, !paused else {
                    if !paused { scan() }
                    return
                }
                switch result {
                case .failure:
                    failure =
                        "Couldn’t read the local logs. Check that Apple’s Python 3 and the bundled reader are available."
                case .success(let sample):
                    accept(sample.carryingFlags(from: report))
                }
            }
        #endif
    }

    func accept(_ sample: Report) {
        report = sample
        failure = nil
        checked = Date()
        if scope == .recent, let selected {
            self.selected = sample.events.first { $0.id == selected.id } ?? selected
        }
        let keys = Set(sample.flags.map(\.reviewKey))
        notes = notes.filter { keys.contains($0.key) }
        seen.formIntersection(keys)
        if autoExplain { nextExplanation() }
    }

    func togglePause() {
        generation += 1
        paused.toggle()
        prefs.set(paused, forKey: "paused")
        if paused {
            stopExplanation()
            stopScan()
        } else {
            scan()
        }
    }

    func acknowledge(_ event: Event) {
        guard event.flagged else { return }
        let key = event.reviewKey
        if reviewed.contains(key) { reviewed.remove(key) } else { reviewed.insert(key) }
        if history.indexed { loadHistory() }
        prefs.set(Array(reviewed), forKey: "reviewed")
    }

    func visit(_ target: Page, source: String? = nil, level: Int = -1) {
        initialLevel = level
        timelineKey = UUID()
        if target == .chat || target == .agents { refreshModel() }
        sourceFilter = source
        sessionFilter = nil
        selected = nil
        page = target
    }

    func showSession(_ event: Event) {
        visit(.activity)
        sessionFilter = event.session
        selected = event
    }

    func explain(_ event: Event) {
        visit(.chat)
        attached = event
        if draft.isEmpty { draft = "What happened here, and what should I check?" }
    }

    func send() {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !thinking, !question.isEmpty else { return }
        guard question.utf8.count <= 4096 else {
            chatError = "Try a shorter question."
            return
        }
        stopExplanation()
        let history = lines.suffix(8).map { ($0.user, $0.body) }
        let choice = modelChoice
        let record = attached
        let base = display
        let stamp = scope == .recent ? checked : indexDate
        let markers = reviewed
        draft = ""
        chatError = nil
        thinking = true
        lines.append(Line(user: true, body: question, context: record))
        answerTask = Task {
            var snapshot = base
            if base.indexed && record == nil {
                let query = HistoryQuery.forQuestion(question, sources: base.sources, markers: markers)
                if let focused = try? await HistoryReader.query(query) { snapshot = focused }
            }
            guard !Task.isCancelled else { return }
            let context = snapshot.context(for: record, question: question, reviewed: markers, checked: stamp)
            var reply: LocalAdvisor.Answer?
            if choice != .rules {
                reply = try? await LocalAdvisor.answer(
                    question: question, history: history, evidence: context, choice: choice)
            }
            guard !Task.isCancelled else { return }
            if let reply {
                lines.append(Line(user: false, body: reply.text, context: record, label: reply.model.label))
            } else {
                let brief = snapshot.offlineAnswer(question, event: record, reviewed: markers)
                let label = choice == .rules ? "Rule-based summary" : "Model unavailable · Rule-based summary"
                lines.append(Line(user: false, body: brief, context: record, label: label))
                refreshModel()
            }
            thinking = false
            answerTask = nil
        }
    }

    private func restoreQuestion() {
        guard let last = lines.last, last.user else { return }
        if draft.isEmpty {
            draft = last.body
            attached = last.context
        }
        lines.removeLast()
    }
    func stop() {
        answerTask?.cancel()
        answerTask = nil
        if thinking { restoreQuestion() }
        thinking = false
    }
    func clearChat() {
        stop()
        lines = []
        chatError = nil
        draft = ""
        attached = nil
    }

    func setExplanations(_ value: Bool) {
        autoExplain = value
        prefs.set(value, forKey: "explain")
        if value {
            seen.removeAll()
            nextExplanation()
        } else {
            stopExplanation()
        }
    }

    private func stopExplanation() {
        noteTask?.cancel()
        noteTask = nil
        if let explaining { seen.remove(explaining) }
        explaining = nil
        explainError = nil
    }

    // At most one pass per poll. An explicit question always takes priority.
    private func nextExplanation() {
        guard !paused, !thinking, explaining == nil, autoExplain, modelChoice != .rules,
            let event = pending.first(where: { !seen.contains($0.reviewKey) && notes[$0.reviewKey] == nil })
        else { return }
        let key = event.reviewKey
        let prompt =
            "Explain this event and one thing I should verify. If the request is missing or unclear, don't assume permission or misconduct."
        let context = report.context(for: event, question: prompt, reviewed: reviewed, checked: checked)
        explaining = key
        seen.insert(key)
        let choice = modelChoice
        noteTask = Task {
            do {
                let reply = try await LocalAdvisor.answer(
                    question: prompt, history: [], evidence: context, choice: choice)
                guard !Task.isCancelled else { return }
                notes[key] = reply.text
                explainError = nil
            } catch {
                guard !Task.isCancelled else { return }
                explainError = error.localizedDescription
            }
            explaining = nil
            noteTask = nil
        }
    }
}
