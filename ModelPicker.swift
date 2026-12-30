import SwiftUI

struct ModelPicker: View {
    @EnvironmentObject var model: Supervision

    private var title: String {
        switch model.modelChoice {
        case .automatic: "Automatic"
        case .rules: "Rules only"
        case .installed(let tag, _): model.activeModel?.label ?? "\(tag) · Unavailable"
        }
    }

    var body: some View {
        Menu {
            Picker("Local model", selection: Binding(get: { model.modelChoice }, set: model.chooseModel)) {
                Text("Automatic").tag(LocalAdvisor.Choice.automatic)
                Text("Rules only").tag(LocalAdvisor.Choice.rules)
                if !model.installedModels.isEmpty {
                    Section("Installed in Ollama") {
                        ForEach(model.installedModels, id: \.choice) { item in
                            let size = ByteCountFormatter.string(
                                fromByteCount: Int64(clamping: item.size), countStyle: .file)
                            Text("\(item.label)  ·  \(size)").tag(item.choice)
                        }
                    }
                }
                if case .installed = model.modelChoice, model.activeModel == nil {
                    Text(title).tag(model.modelChoice).disabled(true)
                }
            }.pickerStyle(.inline)
            Divider()
            Button(model.checkingModels ? "Checking models…" : "Refresh local models") {
                model.refreshModel(explicit: true)
            }.disabled(model.checkingModels)
        } label: {
            Label(title, systemImage: model.modelChoice == .rules ? "checklist" : "cpu")
                .lineLimit(1).truncationMode(.middle)
        }.menuStyle(.borderlessButton).menuIndicator(.visible)
            .font(.system(size: 13, weight: .medium))
            .frame(maxWidth: 220)
            .padding(.horizontal, 12).frame(height: 34).sheen(17, opacity: 0.10)
            .disabled(model.thinking)
            .accessibilityLabel("Local model").accessibilityValue(title)
            .help(model.thinking ? "Stop the current answer before switching models" : "Local model · \(title)")
    }
}
