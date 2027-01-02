import AppKit
import TandemCore

@MainActor
protocol ClipDestination {
    var name: String { get }
    func insert(_ text: String) -> Bool
}

extension ClipTarget: ClipDestination {}

extension Launcher {
    typealias Review = @MainActor (Action, String, Routine?) async -> Bool

    /// The selected action belongs to this run only. No model, CLI or MCP argument
    /// can request saved destinations or clipboard content.
    func run(_ command: QuickAction, settings: AgentSettings, target: pid_t?,
             capture: (pid_t) -> (any ClipDestination)? = { ClipTarget(pid: $0) },
             superseded: () -> Bool = { false },
             openFolder: (String) -> Bool = { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: $0) },
             choose: ChooseTarget, review: @escaping Review, event: @escaping Trail) async -> Bool {
        func stop(_ reason: String) -> Bool {
            event(.stopped(Task.isCancelled ? "Stopped." : reason))
            return false
        }
        guard !Task.isCancelled else { return stop("Stopped.") }
        let blocked = "Switch to Act and enable the required tools to use this command."
        let approve: Approval = { action, reason, _ in await review(action, reason, nil) }
        switch command {
        case .show(let clips):
            guard !settings.liveVision, settings.permits(clips ? "type_text" : "open_app") else { return stop(blocked) }
            show(clips: clips)
            return true
        case .unavailable(let message):
            return stop(message)
        case .answer(let result):
            event(.finished(result))
            return true
        case .folder(let folder):
            guard settings.permits("open_folder") else { return stop(blocked) }
            return await Agent.launch(.openFolder(folder), settings: settings, onEvent: event, confirm: approve)
        case .paste(let id):
            guard settings.permits("type_text") else { return stop(blocked) }
            guard clips.enabled, let clip = clips.entries.first(where: { $0.id == id }) else {
                return stop("That clip is no longer available.")
            }
            guard let target, let field = capture(target) else {
                return stop("Focus an editable text field that supports insertion and allow Accessibility.")
            }
            guard await review(.typeText(clip.text), "Insert this clip in \(field.name)? Selected text will be replaced.", nil)
            else { return stop("Approval declined.") }
            guard !Task.isCancelled, clips.enabled, clips.entries.contains(where: { $0.id == id }),
                  field.insert(clip.text) else { return stop("Clip not inserted. Check the field and try again.") }
            event(.finished("The field accepted the clip."))
            return true
        case .app, .choose:
            guard settings.permits("open_app") else { return stop(blocked) }
            let app: Destination
            if case .choose(let matches) = command {
                let choices = matches.enumerated().map { i, app in
                    TargetChoice(id: String(i + 1), label: app.name, role: "App",
                                 app: app.id, hint: app.bundleID ?? "")
                }
                guard let selected = await choose(choices), let index = choices.firstIndex(where: { $0.id == selected }),
                      !Task.isCancelled else { return stop("No app selected.") }
                app = matches[index]
            } else if case .app(let selected) = command { app = selected }
            else { return stop("No app selected.") }
            guard apps.contains(app), Destination.read(app.url) == app else {
                return stop("The app changed. Refresh the launcher and choose it again.")
            }
            let success = await Agent.launch(.openApp(app.name), bundle: app.url, settings: settings,
                                             onEvent: event, confirm: approve)
            if success { opened(app) }
            return success
        case .routine(let routine):
            guard routines.contains(routine), let first = routine.steps.first,
                  routine.steps.count <= min(settings.maxSteps, 12),
                  routine.steps.allSatisfy({ settings.permits($0.tool) }) else {
                return stop("Check the saved routine, Act mode, allowed tools and step limit.")
            }
            let action: Action = first.bundleID == nil ? .openFolder(first.id) : .openApp(first.name)
            guard await review(action, "Run “\(routine.name)” in this order?", routine) else {
                return stop("Approval declined.")
            }
            guard !Task.isCancelled, routines.contains(routine),
                  routine.steps.allSatisfy({ Destination.read($0.url, allowFolder: true) == $0 }) else {
                return stop("A destination changed. Review the routine in Launcher settings.")
            }
            for step in routine.steps {
                guard !superseded() else { return stop("Routine interrupted. Remaining steps skipped.") }
                guard !Task.isCancelled, Destination.read(step.url, allowFolder: true) == step else {
                    return stop("A destination changed. Remaining steps skipped.")
                }
                if step.bundleID != nil {
                    let ok = await Agent.launch(.openApp(step.name), bundle: step.url, settings: settings,
                        onEvent: { entry in
                            if case .finished = entry { return }
                            event(entry)
                        }, confirm: approve)
                    guard ok else { return false }
                    opened(step)
                } else {
                    event(.call(.openFolder(step.name)))
                    let ok = openFolder(step.id)
                    event(.result("open_folder", status: ok ? .ok : .failed))
                    guard ok else { return stop("Finder did not accept the folder. Remaining steps skipped.") }
                }
            }
            event(.finished("Finished \(routine.name)."))
            return true
        }
    }
}
