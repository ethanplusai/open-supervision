import SwiftUI

struct Dashboard: View {
    @EnvironmentObject var model: Supervision
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        HStack(spacing: 0) {
            Sidebar().frame(width: 222)
            VStack(spacing: 0) {
                Header()
                Group {
                    switch model.page {
                    case .monitor: Overview()
                    case .review: Timeline(review: true).id(model.timelineKey)
                    case .activity: Timeline(review: false).id(model.timelineKey)
                    case .agents: Sources()
                    case .chat: Conversation()
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(model.page)
                    .transition(.opacity)
            }
        }
        .background(Sea(page: model.page))
        .animation(reduce ? nil : .easeInOut(duration: 0.22), value: model.page)
        .foregroundStyle(.white)
        .font(.system(size: 14))
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
        .frame(minWidth: 912, minHeight: 594)
    }
}

struct SidebarButton: View {
    @EnvironmentObject var model: Supervision
    let page: Page
    let key: Int
    @State private var hover = false
    var body: some View {
        let current = model.page == page
        Button {
            model.visit(page)
        } label: {
            HStack(spacing: 11) {
                Bead(page: page, selected: current, size: 32)
                Text(page.rawValue).font(.system(size: 14, weight: current ? .semibold : .medium)).lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 0)
                if page == .review && model.pendingCount > 0 {
                    Text(model.pendingCount.formatted(.number.notation(.compactName))).font(
                        .system(size: 12, weight: .bold)
                    ).lineLimit(1).fixedSize()
                        .foregroundStyle(Color(0x49300c)).padding(.horizontal, 7)
                        .frame(minWidth: 21, minHeight: 21).background(Color.amber, in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 56).frame(maxWidth: .infinity)
            .background {
                if current {
                    RoundedRectangle(cornerRadius: 16).fill(
                        LinearGradient(
                            colors: [.white.opacity(0.19), .white.opacity(0.085)], startPoint: .topLeading,
                            endPoint: .bottomTrailing)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.16), lineWidth: 0.7))
                } else if hover {
                    RoundedRectangle(cornerRadius: 16).fill(.white.opacity(0.07))
                }
            }
        }
        .buttonStyle(Press()).onHover { hover = $0 }
        .keyboardShortcut(KeyEquivalent(Character(String(key))), modifiers: .command)
        .accessibilityAddTraits(current ? .isSelected : [])
        .help("\(page.rawValue)   ⌘\(key)")
    }
}

struct Sidebar: View {
    var body: some View {
        VStack(spacing: 7) {
            Color.clear.frame(height: 75)
            ForEach(Array(Page.allCases.prefix(4).enumerated()), id: \.offset) { i, page in
                SidebarButton(page: page, key: i + 1)
            }
            Spacer()
            SidebarButton(page: .chat, key: 5)
        }
        .padding(.horizontal, 14).padding(.bottom, 22)
        .background(
            LinearGradient(
                colors: [Color.white.opacity(0.015), Color.black.opacity(0.09)], startPoint: .top,
                endPoint: .bottom)
        )
        .overlay(alignment: .trailing) {
            LinearGradient(
                colors: [.white.opacity(0.03), .white.opacity(0.15), .white.opacity(0.04)], startPoint: .top,
                endPoint: .bottom
            ).frame(width: 1)
        }
    }
}

struct Header: View {
    @EnvironmentObject var model: Supervision
    @State private var show = false
    var body: some View {
        HStack(spacing: 10) {
            Text(model.page == .monitor ? "Open Supervision" : model.page.rawValue)
                .font(.system(size: 17, weight: .semibold))
            Spacer()
            if model.page == .chat { ModelPicker() }
            if model.page == .chat && (!model.lines.isEmpty || !model.draft.isEmpty || model.attached != nil) {
                RoundButton(glyph: "trash", title: "Clear conversation") { show = true }
                    .confirmationDialog("Clear this conversation?", isPresented: $show) {
                        Button("Clear Chat", role: .destructive) { model.clearChat() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(
                            "Messages and your draft will be removed from memory. The original logs stay on this Mac."
                        )
                    }
            }
            if !model.paused {
                RoundButton(glyph: "arrow.clockwise", title: "Check now   ⌘R") { model.scan() }
                    .disabled(model.sampling).keyboardShortcut("r", modifiers: .command)
            }
            Button {
                model.togglePause()
            } label: {
                HStack(spacing: 8) {
                    let color: Color =
                        model.paused || model.failure != nil || !model.report.readable ? .amber : .spray
                    Circle().fill(color).frame(width: 7, height: 7).shadow(color: color.opacity(0.69), radius: 4)
                    Text(model.status).font(.system(size: 12, weight: .medium))
                    Image(systemName: model.paused ? "play.fill" : "pause.fill").font(.system(size: 9))
                }.padding(.horizontal, 13).frame(height: 34).sheen(17, opacity: 0.09)
            }.buttonStyle(Press()).help(model.paused ? "Resume monitoring" : "Pause monitoring")
                .accessibilityLabel(model.paused ? "Resume monitoring" : "Pause monitoring")
        }.padding(.horizontal, 28).frame(height: 70)
    }
}
