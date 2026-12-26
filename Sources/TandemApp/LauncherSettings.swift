import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class LauncherForm {
    var editing: RoutineDraft?
    var deleting: Routine?
    var error: String?
}

struct LauncherSettings: View {
    let launcher: Launcher
    @Bindable var form: LauncherForm

    var body: some View {
        Form {
            Section("Routines") {
                Text("Say “Start coding” to run a routine named Coding. You’ll review the destinations before they open.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(launcher.routines) { routine in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(routine.name).bold()
                            Text(routine.steps.map(\.name).joined(separator: " → "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Button("Edit") { form.editing = RoutineDraft(routine) }
                        Button(role: .destructive) { form.deleting = routine } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Remove \(routine.name)")
                    }
                }
                Button { form.editing = RoutineDraft(Routine()) } label: { Label("New routine", systemImage: "plus") }
            }
            Section("Clipboard") {
                Toggle("Remember copied text", isOn: Binding(
                    get: { launcher.clips.enabled }, set: { launcher.clips.setEnabled($0) }))
                Text("Keep the last 20 distinct text clips in memory until you quit or turn this off. Some private text can still be captured. Review each insertion first.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Clear history") { launcher.clips.clear() }.disabled(launcher.clips.entries.isEmpty)
            }
            Section("Applications") {
                Text("Star favorites in the launcher. Tandem remembers successful launches on this Mac to rank matches.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Add app…") {
                        guard let urls = pickDestinations(appsOnly: true) else { return }
                        form.error = nil
                        for url in urls {
                            if let app = Destination.read(url) { launcher.add(app) }
                            else { form.error = "Choose an installed Mac app." }
                        }
                    }
                    Button("Reset ranking") { launcher.resetRanking() }.disabled(launcher.uses.isEmpty)
                }
                if let error = form.error { Text(error).foregroundStyle(.red) }
            }
        }.formStyle(.grouped).frame(width: 510, height: 560)
        .sheet(item: $form.editing) { draft in RoutineEditor(launcher: launcher, draft: draft) }
        .confirmationDialog("Delete this routine?", isPresented: Binding(
            get: { form.deleting != nil }, set: { if !$0 { form.deleting = nil } }), presenting: form.deleting) { routine in
            Button("Delete \(routine.name)", role: .destructive) { launcher.remove(routine.id) }
        }
    }
}

@MainActor
private func pickDestinations(appsOnly: Bool) -> [URL]? {
    let panel = NSOpenPanel()
    panel.title = appsOnly ? "Choose apps" : "Choose apps or folders"
    panel.prompt = "Add"
    panel.canChooseDirectories = !appsOnly
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = true
    panel.treatsFilePackagesAsDirectories = false
    panel.allowedContentTypes = appsOnly ? [.applicationBundle] : [.applicationBundle, .folder]
    panel.directoryURL = URL(filePath: "/Applications")
    return panel.runModal() == .OK ? panel.urls : nil
}

@MainActor @Observable
final class RoutineDraft: Identifiable {
    var routine: Routine
    var error: String?
    init(_ routine: Routine) { self.routine = routine }
}

struct RoutineEditor: View {
    let launcher: Launcher
    @Bindable var draft: RoutineDraft
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Routine").font(.title2.bold())
            TextField("Name, e.g. Coding", text: $draft.routine.name).textFieldStyle(.roundedBorder)
            Text("Apps open in order. Folders open in Finder.").foregroundStyle(.secondary)
            List {
                ForEach(Array(draft.routine.steps.enumerated()), id: \.element.id) { index, step in
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: step.id)).resizable().frame(width: 26, height: 26)
                        VStack(alignment: .leading) {
                            Text(step.name).lineLimit(1)
                            Text(step.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button { draft.routine.steps.swapAt(index, index - 1) } label: { Image(systemName: "arrow.up") }
                            .disabled(index == 0).accessibilityLabel("Move up")
                        Button { draft.routine.steps.swapAt(index, index + 1) } label: { Image(systemName: "arrow.down") }
                            .disabled(index == draft.routine.steps.count - 1).accessibilityLabel("Move down")
                        Button { draft.routine.steps.remove(at: index) } label: { Image(systemName: "minus.circle") }
                            .accessibilityLabel("Remove \(step.name)")
                    }.buttonStyle(.borderless)
                }
            }.overlay { if draft.routine.steps.isEmpty { Text("Add an app or project folder").foregroundStyle(.secondary) } }
            if let error = draft.error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Button("Add apps or folders…") {
                    guard let urls = pickDestinations(appsOnly: false) else { return }
                    draft.error = nil
                    for url in urls {
                        guard let step = Destination.read(url, allowFolder: true) else {
                            draft.error = "Choose apps or regular folders only."
                            continue
                        }
                        if !draft.routine.steps.contains(step) { draft.routine.steps.append(step) }
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if launcher.save(draft.routine) { dismiss() }
                    else { draft.error = "Use a unique name of up to 48 letters, numbers or spaces and 1–12 destinations." }
                }.keyboardShortcut(.defaultAction).disabled(draft.routine.steps.isEmpty || draft.routine.name.isEmpty)
            }
        }.padding(20).frame(width: 470, height: 410)
    }
}
