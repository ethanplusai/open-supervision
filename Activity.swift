import SwiftUI

struct Timeline: View {
    @EnvironmentObject var model: Supervision
    let review: Bool
    @State private var archived = false
    @State private var category: String?
    @State private var query = ""
    @State private var filter: Int?
    @State private var ordering: String?
    @State private var page = 0
    @State private var results: Report?
    @State private var loading = false
    @State private var failed = false
    @FocusState private var searchFocus: Bool
    private let pageSize = 100
    var full: Bool { model.scope == .history }
    var level: Int { filter ?? model.initialLevel }
    var order: String { ordering ?? (review ? "severity" : "newest") }
    var levelTitle: String { [2: "High", 1: "Medium", 0: "Routine"][level] ?? "All levels" }
    var filters: HistoryQuery {
        HistoryQuery(
            level: review && level < 0 ? 3 : level, status: review ? (archived ? "reviewed" : "pending") : "all",
            reviewed: Array(model.reviewed).sorted(), session: model.sessionFilter, source: model.sourceFilter,
            text: query.trimmingCharacters(in: .whitespacesAndNewlines), offset: page * pageSize, limit: pageSize,
            sort: order, category: category)
    }
    var rows: [Event] {
        if full { return results?.events ?? [] }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let events = model.report.events.filter { event in
            (!review || event.flagged && model.reviewed.contains(event.reviewKey) == archived)
                && (model.sourceFilter == nil || model.sourceFilter == event.source)
                && (model.sessionFilter == nil || model.sessionFilter == event.session)
                && (category == nil || event.category == category)
                && (level < 0 || level == event.level) && event.matches(term)
        }
        return order == "severity" ? events.sorted(by: Event.severityOrder) : events
    }
    func reload() async {
        guard full, model.history.indexed else { return }
        loading = true
        failed = false
        var f = filters
        if model.sessionFilter != nil && results == nil { f.anchor = model.selected?.id }
        do {
            try await Task.sleep(for: .milliseconds(f.text.isEmpty ? 25 : 260))
            let value = try await HistoryReader.query(f)
            guard !Task.isCancelled else { return }
            if f.offset > 0 && value.events.isEmpty {
                page = 0
                return
            }
            if let start = value.start, start / pageSize != page { page = start / pageSize }
            results = value
        } catch {
            guard !Task.isCancelled else { return }
            results = nil
            failed = true
        }
        loading = false
    }
    var body: some View {
        let events = rows
        let current = events.first { $0.id == model.selected?.id } ?? events.first
        let matched = full ? (results?.matched ?? 0) : events.count
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                ScopePicker()
                if review {
                    Picker("Show", selection: $archived) {
                        Text("Pending").tag(false)
                        Text("Reviewed").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                } else if model.sessionFilter != nil {
                    Button {
                        model.visit(.activity)
                    } label: {
                        Label("This session", systemImage: "xmark.circle.fill").padding(.horizontal, 13).frame(
                            height: 30
                        ).sheen(15)
                    }.buttonStyle(Press()).help("Clear session filter")
                }
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.faint)
                    TextField("Project or action", text: $query).textFieldStyle(.plain)
                        .focused($searchFocus).font(.system(size: 13))
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(Press()).accessibilityLabel("Clear search")
                    }
                }.padding(.horizontal, 11).frame(width: 177, height: 32).sheen(11)
                    .background(
                        Button("") { searchFocus = true }.keyboardShortcut("f", modifiers: .command).opacity(0)
                            .accessibilityHidden(true))
            }
            HStack(spacing: 10) {
                Menu {
                    Button("All levels") { filter = -1 }
                    Button("High") { filter = 2 }
                    Button("Medium") { filter = 1 }
                    if !review { Button("Routine") { filter = 0 } }
                } label: {
                    Text(levelTitle)
                }.fixedSize().help("Filter by severity")
                if model.sessionFilter == nil {
                    Menu {
                        Button("All agents") { model.sourceFilter = nil }
                        ForEach(model.display.sources) { source in
                            Button(source.name) { model.sourceFilter = source.name }.disabled(!source.available)
                        }
                    } label: {
                        Text(model.sourceFilter ?? "All agents")
                    }.fixedSize()
                }
                Menu {
                    Button("All categories") { category = nil }
                    ForEach(
                        [
                            "Database", "Deployment", "Instructions", "Files", "Git", "Scope", "Access", "Messages",
                            "Publishing", "Inspection", "Tools", "Shell", "Checks",
                        ], id: \.self
                    ) { key in
                        Button(key) { category = key }
                    }
                } label: {
                    Text(category ?? "Category")
                }.fixedSize()
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Menu {
                    Button("Highest severity") { ordering = "severity" }
                    Button("Newest first") { ordering = "newest" }
                } label: {
                    Label(
                        order == "severity" ? "Highest severity" : "Newest first",
                        systemImage: "arrow.up.arrow.down")
                }
                .fixedSize().help("Sort actions")
            }.controlSize(.regular)
            if full && !model.history.indexed {
                Spacer()
                HistoryControls()
                Spacer()
            } else if failed {
                Spacer()
                Text("Couldn’t read this history page.")
                Button("Try again") { model.timelineKey = UUID() }
                Spacer()
            } else if loading {
                Spacer()
                Text("Searching local history…").foregroundStyle(Color.faint)
                Spacer()
            } else if let current {
                GeometryReader { box in
                    HStack(spacing: 16) {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 4) {
                                    ForEach(events) { event in
                                        EventRow(event: event, active: event.id == current.id).id(event.id)
                                    }
                                }.padding(6)
                            }
                            .onAppear {
                                if let selected = model.selected { proxy.scrollTo(selected.id, anchor: .center) }
                            }
                            .onMoveCommand { direction in
                                guard !searchFocus, direction == .up || direction == .down,
                                    let index = events.firstIndex(of: current)
                                else { return }
                                let next = events[
                                    min(events.count - 1, max(0, index + (direction == .up ? -1 : 1)))]
                                model.selected = next
                                proxy.scrollTo(next.id)
                            }
                        }.frame(width: max(252, min(368, box.size.width * 0.42))).sheen(21, opacity: 0.045)
                        Detail(event: current).id(current.id)
                    }
                }
            } else {
                VStack(spacing: 15) {
                    Bead(page: review ? .review : .activity, selected: true, size: 54)
                    Text(archived ? "No reviewed actions here" : "No matching actions").font(.title2)
                    Text("Try another filter or time period.").foregroundStyle(.secondary)
                    Button("Reset filters") { model.visit(review ? .review : .activity) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                if full && matched > pageSize {
                    Button {
                        page = max(0, page - 1)
                    } label: {
                        Image(systemName: "chevron.left")
                    }.disabled(page == 0 || loading).accessibilityLabel("Previous results")
                    Text("\(page*pageSize+1)–\(min(page*pageSize+pageSize,matched)) of \(matched.formatted())")
                    Button {
                        page += 1
                    } label: {
                        Image(systemName: "chevron.right")
                    }.disabled((page + 1) * pageSize >= matched || loading).accessibilityLabel("Next results")
                } else {
                    Text("\(matched.formatted()) \(matched == 1 ? "result":"results")")
                }
                Spacer()
                Button {
                    model.visit(.agents)
                } label: {
                    Label(full ? "History coverage" : "Recent sample", systemImage: "info.circle")
                }.buttonStyle(Press())
            }.font(.system(size: 12)).foregroundStyle(Color.faint)
        }.padding(.horizontal, 27).padding(.bottom, 20)
            .task(id: filters) { await reload() }
            .onChange(of: category) { _, _ in page = 0 }
            .onChange(of: query) { _, _ in page = 0 }
            .onChange(of: level) { _, _ in page = 0 }
            .onChange(of: archived) { _, _ in page = 0 }
            .onChange(of: order) { _, _ in page = 0 }
            .onChange(of: model.sourceFilter) { _, _ in page = 0 }
            .onChange(of: model.history.indexedAt) { _, _ in if full { model.timelineKey = UUID() } }
            .onChange(of: current?.id, initial: true) { _, _ in
                if let current, model.selected?.id != current.id { model.selected = current }
            }
    }
}
struct EventRow: View {
    let event: Event, active: Bool
    @EnvironmentObject var model: Supervision
    @State private var hover = false
    var body: some View {
        Button {
            model.selected = event
        } label: {
            HStack(spacing: 11) {
                let marked = model.reviewed.contains(event.reviewKey)
                Image(systemName: marked ? "checkmark.circle" : event.flagged ? "flag.fill" : event.symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(marked ? Color.spray : event.flagged ? event.tone : .pearl)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Text(event.title).font(.system(size: 13, weight: .semibold))
                        Spacer(minLength: 0)
                        Text(
                            event.date.formatted(
                                date: model.scope == .history ? .numeric : .omitted,
                                time: model.scope == .history ? .omitted : .shortened)
                        ).font(.system(size: 11)).foregroundStyle(Color.faint)
                    }
                    HStack(spacing: 6) {
                        Text(event.severity).foregroundStyle(event.tone).fontWeight(.medium)
                        Text(event.subtitle).foregroundStyle(.white.opacity(0.75))
                    }.font(.system(size: 12))
                }.lineLimit(1)
            }.padding(.horizontal, 11).frame(height: 63)
                .background(
                    .white.opacity(active ? 0.14 : hover ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 15))
        }.buttonStyle(Press()).onHover { hover = $0 }.accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct Detail: View {
    @EnvironmentObject var model: Supervision
    let event: Event
    @State private var excerpt: String?
    @State private var fetching = false
    @State private var fetchTask: Task<Void, Never>?
    func fetchExcerpt() {
        fetching = true
        fetchTask = Task {
            let request = try? await HistoryReader.request(event)
            guard !Task.isCancelled else { return }
            excerpt = request ?? ""
            fetching = false
        }
    }
    var reviewed: Bool { model.reviewed.contains(event.reviewKey) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                HStack {
                    Label(event.severity + " · " + event.category, systemImage: event.symbol).font(
                        .system(size: 13, weight: .medium)
                    )
                    .foregroundStyle(event.tone)
                    Spacer()
                    Text(event.outcome).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.pearl).padding(.horizontal, 10).padding(.vertical, 5).sheen(14)
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text(event.title).font(.system(size: 25, weight: .medium))
                    Text(event.subtitle).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.pearl)
                    Text(event.date.formatted(date: .abbreviated, time: .standard)).font(.system(size: 12))
                        .foregroundStyle(Color.faint)
                }
                block("Logged action", event.detail)
                if model.scope == .history && excerpt == nil && event.request.isEmpty {
                    Button(fetching ? "Checking original log…" : "Read request from original log") {
                        fetchExcerpt()
                    }
                    .disabled(fetching).controlSize(.large)
                } else {
                    let request = excerpt ?? event.request
                    block(
                        event.delegated == true ? "Delegated request" : "Request excerpt",
                        request.isEmpty ? "No shareable excerpt found in the original log." : request)
                }
                if model.sessionFilter == nil {
                    let count = model.report.events.filter { $0.session == event.session }.count
                    if count > 1 || model.scope == .history {
                        Button {
                            model.showSession(event)
                        } label: {
                            Label(
                                model.scope == .history
                                    ? "View session activity" : "View session activity (\(count))",
                                systemImage: "list.bullet.indent"
                            )
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.spray)
                        }.buttonStyle(Press())
                    }
                }
                if let text = model.notes[event.reviewKey] {
                    block("Local explanation", text)
                } else if model.explaining == event.reviewKey {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Reviewing on this Mac…").font(.callout)
                    }
                }
                if event.flagged {
                    Text(
                        "Check the original session for approval. A flag alone can’t tell you whether the action was authorized."
                    )
                    .font(.system(size: 12)).foregroundStyle(Color.faint)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                .padding(22)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions }.fixedSize()
                VStack(spacing: 10) { actions }
            }.padding(.horizontal, 14).padding(.vertical, 16)
                .frame(maxWidth: .infinity).background(.ultraThinMaterial)
        }.sheen(21).clipShape(RoundedRectangle(cornerRadius: 21)).onDisappear { fetchTask?.cancel() }
    }
    @ViewBuilder var actions: some View {
        if event.flagged {
            Primary(
                text: reviewed ? "Reopen" : "Mark reviewed", glyph: reviewed ? "arrow.uturn.backward" : "checkmark"
            ) {
                model.acknowledge(event)
                model.selected = nil
            }.help("Only change the review status in Open Supervision")
        }
        Button {
            var context = event
            if let excerpt { context.request = excerpt }
            model.explain(context)
        } label: {
            Label("Ask locally", systemImage: "bubble.left").font(.system(size: 13, weight: .medium)).padding(
                .horizontal, 13
            )
            .frame(height: 36).sheen(18, opacity: 0.1)
        }.buttonStyle(Press())
    }
    private func block(_ label: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.pearl)
            Text(body).font(.system(size: 14)).foregroundStyle(.white.opacity(0.85)).lineSpacing(3).fixedSize(
                horizontal: false, vertical: true)
        }
    }
}

struct Sources: View {
    @EnvironmentObject var model: Supervision
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                HStack {
                    Text("Local session logs")
                    Spacer()
                    ScopePicker()
                }.font(.system(size: 23, weight: .medium))
                VStack(spacing: 0) {
                    ForEach(model.display.sources) { source in
                        Button {
                            model.visit(.activity, source: source.name)
                        } label: {
                            HStack(spacing: 16) {
                                Image(
                                    systemName: source.name == "Claude"
                                        ? "sun.max.fill" : source.name == "Codex" ? "terminal.fill" : "bolt.fill"
                                )
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(source.available ? Color.spray : .faint)
                                .frame(width: 40, height: 40).sheen(13)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(source.name).font(.system(size: 15, weight: .semibold))
                                    Text(description(source)).font(.system(size: 13)).foregroundStyle(Color.faint)
                                }
                                Spacer()
                                if source.available {
                                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color.faint)
                                }
                            }.padding(.horizontal, 18).frame(minHeight: 68)
                        }.buttonStyle(Press()).disabled(!source.available)
                        if source.name != model.display.sources.last?.name { Divider().padding(.leading, 73) }
                    }
                    if model.display.sources.isEmpty {
                        Text(
                            model.failure
                                ?? (model.paused
                                    ? "Resume monitoring to check your sources." : "Checking local logs…")
                        )
                        .padding(18)
                    }
                }.sheen()
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Local model").font(.system(size: 16, weight: .semibold))
                        Spacer()
                        if model.checkingModels { ProgressView().controlSize(.small) }
                        ModelPicker()
                    }
                    Text(modelStatus).fixedSize(horizontal: false, vertical: true)
                    Divider()
                    Toggle(
                        "Explain new flags with a local model",
                        isOn: Binding(get: { model.autoExplain }, set: { model.setExplanations($0) })
                    )
                    .toggleStyle(.switch).controlSize(.small).font(.system(size: 14, weight: .medium)).tint(.teal)
                    .disabled(model.modelChoice == .rules && !model.autoExplain)
                    Text(model.modelChoice == .rules
                        ? "Automatic explanations are paused in Rules only."
                        : "Only recent flags get automatic explanations. This uses extra memory and battery.")
                        .foregroundStyle(Color.faint)
                    if let error = model.explainError { Text(error).foregroundStyle(Color.amber) }
                }.font(.system(size: 13)).foregroundStyle(Color.pearl).lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(19).sheen()
                VStack(alignment: .leading, spacing: 7) {
                    Text("What the monitor can see").font(.system(size: 14, weight: .semibold))
                    Text(
                        "Every 30 seconds, Open Supervision samples the last 24 hours of local tool calls. It checks the last 2 MB of up to 48 recent logs and shows up to 200 flagged and 600 routine actions."
                    )
                    Text(
                        "Rules flag known actions such as database writes, deployments and instruction changes. Missing logs, scripts and unsupported tools can hide activity. A successful tool result doesn’t verify its effects."
                    )
                    Text(
                        "History scans read supported local logs, including Codex archives. Encrypted, oversized, unreadable or undated records may be skipped. History saves local summaries, never raw commands or prompts. Closing the window keeps the menu bar active. Quit to stop."
                    )
                }.foregroundStyle(.white.opacity(0.78)).font(.system(size: 13)).lineSpacing(2).padding(
                    .horizontal, 4)
            }.frame(maxWidth: 720, alignment: .leading).padding(.bottom, 27)
                .frame(maxWidth: .infinity).padding(.horizontal, 28)
        }
    }
    private var modelStatus: String {
        if model.modelChoice == .rules {
            return "Monitoring and summaries use rules. Choose Refresh local models in the menu to check Ollama."
        }
        if let selected = model.activeModel {
            if model.modelChoice == .automatic {
                return "Using \(selected.label) for chat and explanations. Choose another installed model at any time."
            }
            if selected.size > LocalAdvisor.localMemory / 2 {
                return "This model may strain available memory. Choose a smaller model if replies are slow."
            }
            return "Chat and explanations use this model on your Mac. If it’s unavailable, you’ll get a rule-based summary."
        }
        if model.checkingModels { return "Checking installed models on this Mac…" }
        if model.ollamaUnavailable { return "Using rules. Start Ollama on this Mac, then refresh local models." }
        if case .installed = model.modelChoice {
            return "The saved model changed or is missing. Using rules until you reselect it or choose another model."
        }
        if model.installedModels.isEmpty {
            return "Using rules. No local Ollama chat models were found. Nothing is downloaded automatically."
        }
        return "Using rules. No recommended build fits this Mac. You can choose an installed model manually."
    }

    func description(_ source: Source) -> String {
        if !source.available {
            return source.name == "Grok Build"
                ? "No dated activity available in supported logs" : "No readable logs found"
        }
        return
            "\(source.actions.formatted()) tool \(source.actions == 1 ? "call" : "calls")  ·  \(source.sessions) \(source.sessions == 1 ? "session" : "sessions")  ·  \(model.scope.rawValue)"
    }
}
