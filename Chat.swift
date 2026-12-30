import SwiftUI

struct Conversation: View {
    @EnvironmentObject var model: Supervision
    @FocusState private var focus: Bool
    var body: some View {
        VStack(spacing: 14) {
            if model.lines.isEmpty {
                Spacer(minLength: 0)
                Lens(size: 106)
                Text("Ask about your agents").font(.system(size: 28, weight: .medium)).tracking(-0.5)
                Text("\(model.assistantLabel)  ·  On this Mac  ·  Read-only").foregroundStyle(Color.faint)
                    .lineLimit(1).truncationMode(.middle)
                if model.attached == nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { suggestions }.fixedSize()
                        VStack(spacing: 10) { suggestions }
                    }.padding(.top, 12)
                }
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(model.lines) { line in
                                HStack {
                                    if line.user { Spacer(minLength: 65) }
                                    VStack(alignment: .leading, spacing: 8) {
                                        if !line.user {
                                            HStack(spacing: 8) {
                                                Lens(size: 21)
                                                Text(line.label).font(.system(size: 13, weight: .semibold))
                                                    .foregroundStyle(Color.spray)
                                            }
                                        } else if let event = line.context {
                                            Label(event.title + " · " + event.source, systemImage: "paperclip")
                                                .font(.system(size: 12, weight: .medium)).foregroundStyle(
                                                    Color.pearl)
                                        }
                                        Text(line.body).textSelection(.enabled).lineSpacing(4)
                                            .font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
                                    }
                                    .padding(.horizontal, line.user ? 17 : 0).padding(
                                        .vertical, line.user ? 13 : 0
                                    )
                                    .background(
                                        .white.opacity(line.user ? 0.125 : 0),
                                        in: RoundedRectangle(cornerRadius: 18))
                                    if !line.user { Spacer(minLength: 44) }
                                }
                            }
                            if model.thinking {
                                HStack(spacing: 10) {
                                    ProgressView().controlSize(.small)
                                    Text("Checking the local sample…").foregroundStyle(Color.faint)
                                }
                            }
                            Color.clear.frame(height: 1).id("end")
                        }.padding(.horizontal, 12).padding(.vertical, 10)
                    }
                    .onChange(of: model.lines.count, initial: true) { _, _ in
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                }
            }
            if let error = model.chatError { Text(error).foregroundStyle(Color.amber).font(.callout) }
            VStack(alignment: .leading, spacing: 10) {
                if let event = model.attached {
                    HStack(spacing: 8) {
                        Image(systemName: "paperclip")
                        Text("\(event.source)  ·  \(event.project)  ·  \(event.title)").lineLimit(1)
                        Spacer()
                        Button {
                            model.attached = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(Press()).help("Remove event").accessibilityLabel("Remove event")
                    }.font(.system(size: 13)).foregroundStyle(Color.pearl).padding(9).sheen(12)
                }
                HStack(alignment: .bottom, spacing: 10) {
                    TextField(
                        "Ask about \(model.scope == .history ? "your history" : "recent activity")…",
                        text: $model.draft, axis: .vertical
                    )
                    .focused($focus).font(.system(size: 15)).textFieldStyle(.plain)
                    .lineLimit(1...6).padding(.vertical, 8).padding(.leading, 6)
                    .onKeyPress(keys: [.return], phases: .down) { press in
                        guard !press.modifiers.contains(.shift) else { return .ignored }
                        model.send()
                        return .handled
                    }
                    if model.thinking {
                        RoundButton(glyph: "stop.fill", title: "Stop", size: 36) { model.stop() }
                    } else {
                        Button {
                            model.send()
                            focus = true
                        } label: {
                            Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold))
                                .frame(width: 36, height: 36).background(.blue.gradient, in: Circle())
                        }.buttonStyle(Press()).accessibilityLabel("Ask on this Mac").help("Send")
                            .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }.padding(12).sheen(24, opacity: 0.11)
            Text(
                model.attached != nil
                    ? "One action attached  ·  Verify answers against the session"
                    : "\(model.scope.rawValue)  ·  Uses selected examples  ·  Chat clears when you quit"
            )
            .font(.system(size: 12)).foregroundStyle(Color.faint)
        }.padding(.bottom, 22).frame(maxWidth: 730).padding(.horizontal, 33)
            .onAppear { focus = true }
            .onExitCommand { if model.thinking { model.stop() } else { focus = false } }
    }
    @ViewBuilder private var suggestions: some View {
        suggestion("What needs my attention?")
        suggestion("What did Claude change?")
        suggestion("Any database activity?")
    }
    func suggestion(_ text: String) -> some View {
        Button {
            model.draft = text
            focus = true
        } label: {
            Text(text).font(.system(size: 13, weight: .medium)).padding(.vertical, 10).padding(.horizontal, 13)
                .sheen(19)
        }.buttonStyle(Press())
    }
}
