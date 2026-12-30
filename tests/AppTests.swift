import Foundation

@main struct AppTests {
    @MainActor static func main() throws {
        let prefs = UserDefaults(suiteName: "local.open-supervision.test.\(UUID().uuidString)")!
        let model = Supervision(prefs: prefs)
        model.accept(Preview.sample)
        let flagged = Preview.event
        precondition(model.pending == [flagged])
        model.acknowledge(flagged)
        precondition(model.pending.isEmpty)
        let relaunched = Supervision(prefs: prefs)
        relaunched.accept(Preview.sample)
        precondition(relaunched.pending.isEmpty)
        let changed = Event(
            id: flagged.id, time: flagged.time, source: flagged.source, project: flagged.project,
            session: flagged.session, title: flagged.title, detail: flagged.detail, request: "",
            outcome: "Failed", category: flagged.category, level: flagged.level)
        precondition(!relaunched.reviewed.contains(changed.reviewKey))
        model.acknowledge(flagged)
        precondition(model.pending.count == 1)
        let edited = model.report.events.last!
        precondition(edited.matches("failed") && edited.matches("illustrations") && !edited.matches("Claude"))
        model.showSession(edited)
        precondition(model.page == .activity && model.selected == edited && model.sessionFilter == edited.session)
        precondition(model.report.events.filter { $0.session == model.sessionFilter }.count == 2)
        model.explain(flagged)
        precondition(model.page == .chat && model.attached == flagged && model.sessionFilter == nil)
        let selected = model.report.context(
            for: model.attached, question: "What happened?", reviewed: [], checked: model.checked)
        precondition(
            selected.contains("add_title.sql") && !selected.contains("theme.css")
                && !selected.contains(flagged.session))
        var updated = flagged
        updated.request = "New evidence"
        model.accept(Report(sessions: 1, actions: 1, sources: [], events: [updated], limited: false))
        precondition(model.attached == flagged)
        let filter = HistoryQuery.forQuestion(
            "Any Claude SQL changes?", sources: Preview.sample.sources, markers: [])
        precondition(filter.source == "Claude" && filter.category == "Database" && filter.sort == "newest")
        let saved = Report.empty.carryingFlags(from: Preview.sample)
        precondition(saved.flags == [flagged])
        precondition(Report.empty.carryingFlags(from: saved, now: Date().addingTimeInterval(86410)).flags.isEmpty)
        precondition(Preview.sample.offlineAnswer("Help", event: flagged, reviewed: []).contains("add_title.sql"))
        precondition(Preview.sample.pending([flagged.reviewKey]).isEmpty)
        model.clearChat()
        precondition(model.attached == nil && model.draft.isEmpty)
        model.togglePause()
        let stamp = model.checked
        model.scan()
        precondition(model.paused && model.checked == stamp)
        model.togglePause()
        precondition(!model.paused)
        let many = Report(
            sessions: 1, actions: 800, sources: [], events: Array(repeating: edited, count: 800), limited: true)
        let content = many.context(for: nil, question: "Edit files", reviewed: [], checked: nil)
        precondition(content.utf8.count < 8192 && content.contains("theme.css"))
        for key in ["reviewed", "paused"] { prefs.removeObject(forKey: key) }
        print("PASS. Review, changed outcomes, session scope, search, evidence, chat reset, pause and bounds.")
    }
}
