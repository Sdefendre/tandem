import ApplicationServices
import Foundation

@MainActor
public enum VisionBenchmark {
    static let prompt = "Name the frontmost app and one visible button."

    public static func run(settings: Settings, apiKey: String, maxEdges: [Int], frames: Int,
                           confirm: @escaping Approval, report: ([String: String]) -> Void) async -> Bool {
        do {
            try await measure(settings: settings, apiKey: apiKey, maxEdges: maxEdges, frames: frames,
                              confirm: confirm, report: report)
            return true
        } catch {
            let reason = Task.isCancelled ? "Cancelled." : ((error as? AgentError) ?? .network).localizedDescription
            report(["event": "stopped", "reason": reason])
            return false
        }
    }

    private static func measure(settings: Settings, apiKey: String, maxEdges: [Int], frames: Int,
                                confirm: @escaping Approval, report: ([String: String]) -> Void) async throws {
        guard settings.liveVision, (1...100).contains(frames), !maxEdges.isEmpty,
              maxEdges.allSatisfy({ (64...4096).contains($0) }) else { throw AgentError.invalidVision }
        let transport = try ChatTransport(settings: settings, apiKey: apiKey)
        guard CGPreflightScreenCaptureAccess() else { throw AgentError.recordingDenied }
        let executor = MacExecutor()
        let target = executor.context(for: .getUITree)
        let reason = "Inspect the front window of \(target) locally? Only separately approved images go to the model."
        guard await confirm(.getUITree, reason, nil) else { throw AgentError.declined }
        try Task.checkCancellation()
        guard executor.context(for: .getUITree) == target else { throw AgentError.windowChanged }
        let inspection = try await executor.execute(.getUITree)
        guard !inspection.failed,
              let window = executor.inspectedWindow else { throw AgentError.windowChanged }

        for edge in maxEdges {
            var options = settings.liveOptions
            options.maxEdge = edge
            let live = LiveObservation(executor: executor, options: options)
            var samples = [[String: Double]]()
            for index in 1...frames {
                // An idle window may never emit another complete frame. Sample a fresh stream each time.
                guard window.stillMatches(executor.inspectedWindow) else { throw AgentError.windowChanged }
                let frame = try await capture(live: live, settings: settings, executor: executor, confirm: confirm)
                guard CGPreflightScreenCaptureAccess() else { throw AgentError.recordingDenied }
                guard window.stillMatches(executor.inspectedWindow) else { throw AgentError.windowChanged }
                let body = request(model: settings.model, jpeg: frame.jpeg)
                let start = DispatchTime.now().uptimeNanoseconds
                let response = try await transport.send(body)
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                let sample = try metrics(frame: frame, response: response, elapsed: elapsed)
                samples.append(sample)
                report(row(sample, edge: edge, index: index))
            }
            report(row(medians(samples), edge: edge, index: nil))
        }
    }

    static func capture(live: LiveSource, settings: Settings, executor: Executor,
                        confirm: @escaping Approval) async throws -> LiveFrame {
        var captureError: AgentError?
        let review = Task {
            try await live.start()
            guard let frame = try await live.reviewedFrame(refresh: false, settings: settings, executor: executor,
                                                           onEvent: { _ in }, confirm: confirm)
            else { throw AgentError.frameTimeout }
            return frame
        }
        live.onFailure = { error in
            guard !review.isCancelled else { return }
            captureError = error
            review.cancel()
        }
        let result = await withTaskCancellationHandler {
            await review.result
        } onCancel: {
            review.cancel()
        }
        await live.stop()
        live.onFailure = { _ in }
        try Task.checkCancellation()
        if let captureError { throw captureError }
        return try result.get()
    }

    static func request(model: String, jpeg: Data) -> [String: Any] {
        let content: [[String: Any]] = [["type": "text", "text": prompt], ChatTransport.image(jpeg)]
        return ["model": model, "messages": [["role": "user", "content": content]], "max_tokens": 64, "temperature": 0]
    }

    static func metrics(frame: LiveFrame, response: Data, elapsed: Double) throws -> [String: Double] {
        guard let json = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]], choices.count == 1,
              let message = choices[0]["message"] as? [String: Any],
              let answer = message["content"] as? String, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw AgentError.invalidBenchmarkResponse }
        var result = ["capture_to_selected_ms": frame.selectionMS, "encode_ms": frame.encodeMS,
                      "fresh_capture_ms": frame.freshCaptureMS,
                      "width": Double(frame.size.width), "height": Double(frame.size.height),
                      "jpeg_bytes": Double(frame.jpeg.count), "vlm_ms": elapsed]
        if let usage = json["usage"] as? [String: Any], let raw = usage["prompt_tokens"] as? NSNumber,
           CFGetTypeID(raw) != CFBooleanGetTypeID(), let tokens = raw as? Int, tokens >= 0 {
            result["prompt_tokens"] = Double(tokens)
        }
        return result
    }

    static func medians(_ samples: [[String: Double]]) -> [String: Double] {
        var result = [String: Double]()
        for key in Set(samples.flatMap(\.keys)) {
            let values = samples.compactMap { $0[key] }.sorted()
            result[key] = (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
        }
        return result
    }

    private static func row(_ metrics: [String: Double], edge: Int, index: Int?) -> [String: String] {
        var fields = metrics.mapValues { String(format: $0.rounded() == $0 ? "%.0f" : "%.3f", $0) }
        fields["max_edge"] = String(edge)
        fields["event"] = index == nil ? "median" : "frame"
        if let index { fields["frame"] = String(index) }
        return fields
    }
}
