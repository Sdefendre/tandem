import SwiftUI
import TandemCore

struct LauncherView: View {
    let model: AppModel
    @Bindable var launcher: Launcher
    @FocusState private var focused: Bool
    private var selection: Int {
        get { launcher.selection }
        nonmutating set { launcher.selection = newValue }
    }

    struct Result: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let command: String
        let action: QuickAction
        let symbol: String
    }

    var results: [Result] {
        let query = Launcher.key(launcher.query)
        if launcher.showingClips {
            return launcher.clips.entries.enumerated().compactMap { index, clip in
                guard query.isEmpty || Launcher.key(clip.text).contains(query) else { return nil }
                let command = "Paste clip \(index + 1)"
                return Result(id: clip.id.uuidString, title: Action.reveal(String(clip.text.prefix(100))),
                              subtitle: command, command: command, action: .paste(clip.id), symbol: "doc.on.clipboard")
            }
        }

        var rows: [Result] = []
        if let value = QuickMath.evaluate(query) {
            rows.append(Result(id: "math", title: value, subtitle: "Calculated on this Mac",
                               command: query, action: .answer(value), symbol: "equal.circle"))
        }
        for routine in launcher.routines where query.isEmpty || Launcher.key("start " + routine.name).contains(query) {
            rows.append(Result(id: routine.id.uuidString, title: routine.name,
                               subtitle: "Routine  ·  " + routine.steps.map(\.name).joined(separator: " → "),
                               command: "Start \(routine.name)", action: .routine(routine), symbol: "play.circle"))
        }
        let search = LocalLaunchRouter.requestedName(query) ?? query
        for app in launcher.ranked(search) {
            rows.append(Result(id: app.id, title: Action.reveal(app.name),
                               subtitle: Action.reveal((app.id as NSString).abbreviatingWithTildeInPath),
                               command: "Open \(app.name)", action: .app(app), symbol: "app"))
        }
        for name in ["Downloads", "Documents", "Desktop", "Home"] where
            search.isEmpty || name.lowercased().contains(search) {
            rows.append(Result(id: "folder-" + name, title: name, subtitle: "Open in Finder",
                               command: "Open \(name)", action: .folder(name), symbol: "folder"))
        }
        return rows
    }

    private func run(_ result: Result) {
        guard launcher.visible, !model.isRunning, !model.isListening, model.arrowApp == nil else { return }
        model.goal = result.command
        model.submit(result.action)
    }

    var body: some View {
        let rows = results
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(.mint)
                TextField("Search", text: $launcher.query,
                          prompt: Text(launcher.showingClips ? "Find copied text" : "Search apps, routines or calculate…"))
                    .font(.system(size: 16)).textFieldStyle(.plain).focused($focused)
                    .onSubmit { if rows.indices.contains(selection) { run(rows[selection]) } }
                    .onKeyPress(.downArrow) {
                        selection = min(selection + 1, max(0, rows.count - 1))
                        return .handled
                    }
                    .onKeyPress(.upArrow) { selection = max(0, selection - 1); return .handled }
                Button { model.toggleLauncher() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3)
                }.buttonStyle(.plain).keyboardShortcut("k").accessibilityLabel("Back to task")
            }
            .padding(.horizontal, 20).frame(height: 58)
            .background(Color(red: 0.085, green: 0.095, blue: 0.115))
            HStack {
                Picker("View", selection: $launcher.showingClips) {
                    Text("Launch").tag(false)
                    Text("Clipboard").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 205)
                Spacer()
                if launcher.showingClips {
                    Button("Clear") { launcher.clips.clear() }.disabled(launcher.clips.entries.isEmpty)
                } else {
                    Button { launcher.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(launcher.scanning).accessibilityLabel("Refresh apps")
                }
                Button { model.showLauncherSettings() } label: {
                    Label("Manage", systemImage: "slider.horizontal.3")
                }.help("Routines, ranking and clipboard settings")
            }.padding(.horizontal, 14).frame(height: 48)
            if rows.isEmpty {
                VStack(spacing: 10) {
                    let off = launcher.showingClips && !launcher.clips.enabled
                    Image(systemName: off ? "lock" : "magnifyingglass").font(.title).foregroundStyle(.secondary)
                    Text(off ? "Clipboard history is off" : launcher.scanning && !launcher.showingClips ?
                         "Finding apps…" : launcher.showingClips && launcher.clips.entries.isEmpty ?
                         "Copy some text to get started" : "No matches").font(.headline)
                    if off { Button("Clipboard settings…") { model.showLauncherSettings() } }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                resultRow(row, selected: selection == index).id(row.id)
                            }
                        }.padding(.horizontal, 8)
                    }
                    .onChange(of: selection) { _, value in
                        if rows.indices.contains(value) { proxy.scrollTo(rows[value].id) }
                    }
                }
                // Recreate only the list when the search changes, keeping focus in the field.
                .id(rows.map(\.id))
            }
            Divider()
            HStack {
                Label("On this Mac", systemImage: "laptopcomputer")
                Spacer()
                Text("↑ ↓  Select     ↩  \(launcher.showingClips ? "Review" : "Open")     esc  Back")
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 34)
        }
        .environment(\.colorScheme, .dark)
        .background(Color(red: 0.12, green: 0.13, blue: 0.15), in: RoundedRectangle(cornerRadius: 22))
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.16)))
        .onAppear { focused = true }
        .onChange(of: launcher.query) { selection = 0 }
        .onChange(of: launcher.showingClips) { launcher.query = ""; selection = 0; focused = true }
        .onChange(of: rows.count) { selection = min(selection, max(0, rows.count - 1)) }
    }

    private func resultRow(_ row: Result, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Button { run(row) } label: {
                HStack(spacing: 12) {
                    if case .app(let app) = row.action {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.id)).resizable().frame(width: 32, height: 32)
                    } else {
                        Image(systemName: row.symbol).font(.title2).frame(width: 32).foregroundStyle(.mint)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title).font(.body.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                        Text(row.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if case .app(let app) = row.action {
                let favorite = launcher.favorites.contains(app.id)
                Button { launcher.toggleFavorite(app) } label: {
                    Image(systemName: favorite ? "star.fill" : "star")
                        .foregroundStyle(favorite ? Color.yellow : Color.secondary).frame(width: 28, height: 30)
                }.buttonStyle(.plain).accessibilityLabel(favorite ? "Unfavorite \(app.name)" : "Favorite \(app.name)")
            }
        }
        .padding(.horizontal, 12).frame(height: 50)
        .background(selected ? Color.mint.opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 10))
    }
}
