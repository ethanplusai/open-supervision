#if PREVIEW
    import Foundation
    enum Preview {
        static let event = Event(
            id: "sample", time: Date().timeIntervalSince1970 - 137, source: "Claude", project: "Field Notes",
            session: "synthetic", title: "Database file",
            detail: "The change targets add_title.sql. A file change alone does not show SQL execution.",
            request: "Please simplify the title field in the editor.", outcome: "Reported complete",
            category: "Database", level: 1)
        static let sample = Report(
            sessions: 2, actions: 3,
            sources: [
                Source(name: "Claude", available: true, sessions: 1, actions: 1),
                Source(name: "Codex", available: true, sessions: 1, actions: 2),
                Source(name: "Grok Build", available: false, sessions: 0, actions: 0),
            ],
            events: [
                event,
                Event(
                    id: "read", time: event.time - 67, source: "Codex", project: "Illustrations",
                    session: "synthetic2", title: "Workspace inspection",
                    detail: "The command inspects workspace information.", request: "What are the recent changes?",
                    outcome: "Reported complete", category: "Inspection", level: 0),
                Event(
                    id: "edit", time: event.time - 91, source: "Codex", project: "Illustrations",
                    session: "synthetic2", title: "File edit", detail: "The edit targets theme.css.",
                    request: "Use a teal background.", outcome: "Failed", category: "Files", level: 0),
            ], limited: false)
    }
#endif
