import Foundation
import Testing
@testable import TandemCore

struct ChatStreamTests {
    @Test func splitStringsAndEscapes() throws {
        var stream = ChatStream()
        for line in [
            ": ping", "",
            #"data: {"choices":[{"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"a","type":"function"}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"type_"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"text","arguments":"{\"text\":\"hel"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"type_text","arguments":"lo\\"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"nworld\"}"}}]}}]}"#
        ] {
            _ = try stream.consume(line)
            #expect(stream.completed == nil)
        }
        _ = try stream.consume(#"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#)
        #expect(stream.finished)
        #expect(stream.completed?.id == "a")
        #expect(try stream.completed?.decode() == .typeText("hello\nworld"))
        _ = try stream.consume("data: [DONE]")
        #expect(stream.completed != nil)
    }

    @Test func rejectsDuplicateBackwardsAndNonzeroIndices() {
        for parts in [#"{"index":0},{"index":0}"#, #"{"index":0},{"index":1}"#, #"{"index":1}"#, #"{"index":-1}"#] {
            var stream = ChatStream()
            let frame = #"data: {"choices":[{"delta":{"tool_calls":[\#(parts)]}}]}"#
            #expect(throws: AgentError.invalidResponse) { try stream.consume(frame) }
            #expect(stream.completed == nil)
        }
    }

    @Test func invalidFramesLeaveCallAndTextUnchanged() throws {
        var stream = ChatStream()
        _ = try stream.consume(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"list_apps","arguments":"{"}}]}}]}"#)
        for line in [
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"b"}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"_late"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"content":"ignored","tool_calls":[{"index":0,"function":{"arguments":"!"}}]},"finish_reason":"length"}]}"#
        ] {
            #expect(throws: AgentError.invalidResponse) { try stream.consume(line) }
            #expect(!stream.finished && stream.text.isEmpty)
        }
        _ = try stream.consume(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"arguments":"}"}}]},"finish_reason":"stop"}]}"#)
        #expect(try stream.completed?.decode() == .listApps)
    }

    @Test func badFramesCannotFinishACall() throws {
        for line in [
            "data: [DONE]", "data: {", "bad line",
            #"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":2}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":1}}]}}]}"#
        ] {
            var stream = ChatStream()
            _ = try stream.consume(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"list_apps","arguments":"{}"}}]}}]}"#)
            #expect(throws: AgentError.invalidResponse) { try stream.consume(line) }
            #expect(stream.completed == nil)
        }
    }

    @Test func punctuationInsideArgumentsIsLiteral() throws {
        let args = #"{"text":"an escaped quote \",} and ,]"}"#
        #expect(try Tool.decode(name: "type_text", arguments: args) == .typeText("an escaped quote \",} and ,]"))
    }

    @Test func sealedCallsStillRequireValidArguments() {
        for args in [#"{"text":"abc""#, #"{"text":"abc",}"#, #"{"text":42}"#] {
            let call = ChatStream.Call(id: "a", name: "type_text", arguments: args)
            #expect(throws: AgentError.invalidCall) { try call.decode() }
        }
    }
}
