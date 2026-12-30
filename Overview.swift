import SwiftUI

struct ScopePicker: View {
    @EnvironmentObject var model: Supervision
    var body: some View {
        Picker("Period", selection: Binding(get: { model.scope }, set: { model.setScope($0) })) {
            ForEach(Scope.allCases, id: \.self) { scope in Text(scope.rawValue).tag(scope) }
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
    }
}

extension Event {
    var tone: Color { level == 2 ? Color(0xffac99) : level == 1 ? .amber : .spray }
}

struct Overview: View {
    @EnvironmentObject var model: Supervision
    var live: Bool { model.scope == .recent }
    var current: Report { model.display }
    var count: Int { model.pendingCount }
    var needsScan: Bool { !live && !current.indexed }
    var title: String {
        if needsScan { return "Look back through your logs" }
        if live {
            if model.failure != nil { return "Check interrupted" }
            if model.paused { return "Monitoring paused" }
            if model.checked == nil { return "Reading recent activity…" }
            if !current.readable { return "No readable logs" }
        }
        if count > 0 { return "\(count.formatted()) \(count == 1 ? "action" : "actions") to review" }
        if current.actions == 0 { return "No tool calls found" }
        if current.flagCount > 0 { return "All visible flags reviewed" }
        return live ? "No flags in the recent sample" : "No flags in scanned logs"
    }
    var caption: String {
        if needsScan { return "Search older sessions, including supported archives, on this Mac." }
        if live && model.failure != nil { return model.failure! }
        if live && model.paused { return "Last sample shown. Resume monitoring for updates." }
        if live && model.checked == nil { return "Checking local logs on this Mac." }
        let counts = "\(current.actions.formatted()) tool calls across \(current.sessions.formatted()) sessions"
        return live ? "\(counts) · Recent sample" : "\(counts) · Saved scan"
    }
    func open(_ event: Event) {
        model.visit(.review)
        model.selected = event
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    ScopePicker()
                    Spacer()
                    if !live && !model.pending.isEmpty {
                        Button("Recent flags (\(model.pending.count))") { model.setScope(.recent) }.buttonStyle(
                            Press())
                    } else if live, let stamp = model.checked {
                        HStack(spacing: 5) {
                            Text("Last checked")
                            Text(stamp, style: .time)
                        }.foregroundStyle(.white.opacity(0.8))
                    }
                }.font(.system(size: 12, weight: .medium))
                HStack(spacing: 9) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(title).font(.system(size: 31, weight: .semibold)).tracking(-0.65).lineLimit(2)
                            .minimumScaleFactor(0.83)
                        Text(caption).font(.system(size: 14)).foregroundStyle(Color.pearl)
                            .fixedSize(horizontal: false, vertical: true)
                        if !needsScan && current.actions > 0 {
                            HStack(spacing: 10) {
                                severity("High", 2, model.highCount, Color(0xffb2a5))
                                severity("Medium", 1, model.mediumCount, .amber)
                                Button {
                                    model.visit(.review)
                                } label: {
                                    Text("Review all").font(.system(size: 13, weight: .medium))
                                        .padding(.vertical, 7).padding(.horizontal, 4)
                                }.buttonStyle(Press())
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    Lens(size: 136, active: !model.paused).padding(.trailing, 15).saturation(
                        model.paused ? 0.25 : 1)
                }.frame(minHeight: 142)
                if !model.overviewFlags.isEmpty {
                    HStack {
                        Text("Highest priority").font(.system(size: 16, weight: .semibold))
                        Spacer()
                        Text("Severity reflects potential impact").font(.system(size: 12)).foregroundStyle(
                            Color.faint)
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(model.overviewFlags.prefix(3))) { event in
                            Button {
                                open(event)
                            } label: {
                                HStack(spacing: 13) {
                                    Image(systemName: event.symbol).font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(event.tone).frame(width: 36, height: 36).sheen(12)
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 8) {
                                            Text(event.title).font(.system(size: 14, weight: .semibold))
                                            Text(event.severity).foregroundStyle(event.tone).font(
                                                .system(size: 11, weight: .semibold))
                                        }
                                        Text(event.subtitle).font(.system(size: 12)).foregroundStyle(
                                            .white.opacity(0.76))
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 4) {
                                        Text(event.outcome).font(.system(size: 12, weight: .medium))
                                        Text(
                                            event.date.formatted(
                                                date: live ? .omitted : .abbreviated, time: .shortened)
                                        )
                                        .font(.system(size: 11)).foregroundStyle(Color.faint)
                                    }
                                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Color.faint)
                                }.lineLimit(1).padding(.horizontal, 16).frame(height: 62)
                            }.buttonStyle(Press())
                            if event.id != model.overviewFlags.prefix(3).last?.id {
                                Divider().padding(.leading, 65)
                            }
                        }
                    }.sheen(20, opacity: 0.095)
                } else if !needsScan && current.actions > 0 {
                    HStack(spacing: 15) {
                        Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(Color.spray)
                        Text(
                            live
                                ? "Recent checks only read the ends of active logs. Older actions can be missing."
                                : "No unreviewed rules matched in this index. Other actions can still need attention."
                        )
                        .font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Primary(text: "View activity") { model.visit(.activity) }
                    }.padding(19).sheen()
                }
                HistoryControls()
            }.frame(maxWidth: 940, alignment: .leading).padding(.horizontal, 31).padding(.bottom, 24)
                .frame(maxWidth: .infinity)
        }
    }
    func severity(_ label: String, _ level: Int, _ n: Int, _ color: Color) -> some View {
        Button {
            model.visit(.review, level: level)
        } label: {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text("\(n.formatted()) \(label.lowercased())").font(.system(size: 13, weight: .semibold))
            }.padding(.horizontal, 12).frame(height: 32).sheen(16, opacity: 0.11)
        }.buttonStyle(Press()).help("Review \(label.lowercased()) severity")
    }
}

struct HistoryControls: View {
    @EnvironmentObject var model: Supervision
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 13) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 22)).foregroundStyle(Color.spray)
                VStack(alignment: .leading, spacing: 5) {
                    if let task = model.progress {
                        Text("Scanning local history…").fontWeight(.semibold)
                        Text(
                            "\(task.scanned.formatted()) of \(task.total.formatted()) logs checked · \(task.skipped.formatted()) with gaps"
                        )
                    } else if let stamp = model.indexDate {
                        Text("History scanned \(stamp.formatted(date:.abbreviated,time:.shortened))").fontWeight(
                            .semibold)
                        Text(
                            "\((model.history.scanned ?? 0).formatted()) session logs checked · \((model.history.skipped ?? 0).formatted()) with gaps"
                        )
                    } else {
                        Text("Check your full history").fontWeight(.semibold)
                        Text(
                            "Index supported local logs and archives. Only summaries are saved. Large histories can take several minutes."
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }.font(.system(size: 13)).foregroundStyle(Color.pearl)
                Spacer()
                if model.progress != nil {
                    Button("Stop") { model.stopScan() }.buttonStyle(.bordered)
                } else if model.indexDate != nil && model.scope == .recent {
                    Primary(text: "View history") { model.setScope(.history) }
                } else {
                    Primary(text: model.indexDate == nil ? "Scan history" : "Rescan", glyph: "arrow.clockwise") {
                        model.scanHistory()
                    }
                    .disabled(model.paused)
                }
            }
            if let task = model.progress {
                ProgressView(value: Double(task.scanned), total: Double(max(1, task.total))).tint(Color.spray)
            }
            if let error = model.historyError { Text(error).font(.callout).foregroundStyle(Color.amber) }
            if model.paused { Text("Resume monitoring to run a new scan.").font(.callout) }
        }.padding(17).sheen(18, opacity: 0.05)
    }
}
