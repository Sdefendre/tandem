import Foundation

/// A single, cancellable loopback request. No executor, event stream or access
/// to live inputs. Only the submitted planner can decode and act on the reply.
@MainActor
package final class SpeculativePlan {
    private let settings: Settings
    private let payload: Data
    private let response: Task<(Data, Duration), Error>

    package init?(goal: String, settings: Settings, context: [ConversationTurn]) throws {
        guard !settings.liveVision, let endpoint = ProviderEndpoint(settings.baseURL), endpoint.isLoopback,
              LocalCommandRouter.parse(goal) == nil, try !KeychainStore.contains(account: endpoint.account) else { return nil }
        let session = ChatPlanner.session(for: settings)
        do {
            let planner = try ChatPlanner(goal: goal, settings: settings, apiKey: "", context: context, session: session)
            let body = try planner.requestBody(liveImage: nil)
            self.settings = settings
            payload = try ChatTransport.encode(body)
            let transport = try ChatTransport(settings: settings, apiKey: "", session: session)
            response = Task {
                defer { session.invalidateAndCancel() }
                let start = ContinuousClock.now
                let data = try await transport.send(body)
                return (data, start.duration(to: .now))
            }
        } catch {
            session.invalidateAndCancel()
            throw error
        }
    }

    package func cancel() { response.cancel() }

    func take(settings: Settings, request: [String: Any]) async throws -> (Data, Duration)? {
        // Compare the actual model request after spelling, pointer review,
        // history and any queued corrections have been folded into it.
        guard self.settings == settings, try ChatTransport.encode(request) == payload else {
            cancel()
            return nil
        }
        let data = await withTaskCancellationHandler {
            try? await response.value
        } onCancel: { [response] in response.cancel() }
        try Task.checkCancellation()
        return data
    }
}
