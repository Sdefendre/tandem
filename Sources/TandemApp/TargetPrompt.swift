import SwiftUI
import TandemCore

@MainActor @Observable
final class TargetPrompt {
    private(set) var items: [TargetChoice] = []
    private(set) var id = UUID()
    private var continuation: CheckedContinuation<String?, Never>?
    var retry = false
    var active: Bool { !items.isEmpty }

    func present(_ choices: [TargetChoice]) {
        id = UUID()
        retry = false
        items = choices
    }

    func ask(_ choices: [TargetChoice], show: () -> Void) async -> String? {
        guard !choices.isEmpty, !active, !Task.isCancelled else { return nil }
        present(choices)
        let request = id
        return await withTaskCancellationHandler {
            await withCheckedContinuation {
                continuation = $0
                if Task.isCancelled { cancel() } else { show() }
            }
        } onCancel: {
            Task { @MainActor in self.resolve(nil, request: request) }
        }
    }

    func cancel() { resolve(nil, request: id) }

    func resolve(_ target: String?, request: UUID) {
        guard id == request, let continuation else { return }
        self.continuation = nil
        items = []
        continuation.resume(returning: target)
    }
}

struct TargetPromptView: View {
    let model: AppModel
    var body: some View {
        let prompt = model.choice
        let request = prompt.id
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Which one?").font(.headline)
                Spacer()
                Button("Cancel") {
                    model.resolveChoice(nil, request: request)
                }
            }
            Text(prompt.retry ? "Try again. Say a number from 1 to \(prompt.items.count), or Cancel."
                 : "Click an item or use the microphone and say its number.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack {
                    ForEach(Array(prompt.items.enumerated()), id: \.element.id) { index, item in
                        Button {
                            model.resolveChoice(item.id, request: request)
                        } label: {
                            HStack {
                                Text("\(index + 1)").font(.headline.monospacedDigit()).frame(width: 30)
                                VStack(alignment: .leading) {
                                    Text(Action.reveal(item.label)).bold().lineLimit(2)
                                    Text(Action.reveal("\(item.role) · \(item.app) · \(item.hint) · \(item.id)"))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                                Spacer()
                            }.padding(6).contentShape(Rectangle())
                        }.buttonStyle(.bordered)
                    }
                }
            }.frame(height: 180)
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}
