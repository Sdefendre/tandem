import Foundation
import Testing
@testable import TandemCore

struct ChatStreamTests {
    @Test func splitStringsAndEscapes() throws {
        var stream = ChatStream()
        for payload in [
            #"{"choices":[{"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"a","type":"function"}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"type_"}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"text","arguments":"{\"text\":\"hel"}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"type_text","arguments":"lo\\"}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"nworld\"}"}}]}}]}"#
        ] {
            _ = try stream.consume(payload)
            #expect(try stream.takeReady() == nil)
        }
        _ = try stream.consume(#"{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#)
        #expect(stream.finished)
        let item = try #require(try stream.takeReady())
        #expect(item.call.id == "a")
        #expect(item.action == .typeText("hello\nworld"))
        _ = try stream.consume("[DONE]")
        #expect(try stream.takeReady() == nil)
    }

    @Test func rejectsEmptyPartsAndNegativeIndices() throws {
        for parts in [#"{"index":0},{"index":0}"#, #"{"index":0},{"index":1}"#, #"{"index":1}"#, #"{"index":-1}"#] {
            var stream = ChatStream()
            let frame = #"{"choices":[{"delta":{"tool_calls":[\#(parts)]}}]}"#
            #expect(throws: AgentError.invalidResponse) { try stream.consume(frame) }
            #expect(try stream.takeReady() == nil)
        }
    }

    @Test func invalidFramesLeaveCallAndTextUnchanged() throws {
        var stream = ChatStream()
        _ = try stream.consume(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"list_apps","arguments":"{"}}]}}]}"#)
        for payload in [
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"b"}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"_late"}}]}}]}"#,
            #"{"choices":[{"delta":{"content":"ignored","tool_calls":[{"index":0,"function":{"arguments":"!"}}]},"finish_reason":"length"}]}"#
        ] {
            #expect(throws: AgentError.invalidResponse) { try stream.consume(payload) }
            #expect(!stream.finished && stream.text.isEmpty)
        }
        _ = try stream.consume(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"arguments":"}"}}]},"finish_reason":"stop"}]}"#)
        #expect(try stream.takeReady()?.action == .listApps)
    }

    @Test func badFramesCannotFinishACall() throws {
        let cases: [(String, AgentError)] = [
            ("[DONE]", .invalidStream), ("{", .invalidStream), ("bad line", .invalidStream),
            (#"{"choices":[{"delta":{},"finish_reason":"length"}]}"#, .invalidResponse),
            (#"{"choices":[{"delta":{"tool_calls":[{"index":2}]}}]}"#, .invalidResponse),
            (#"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":1}}]}}]}"#, .invalidStream)
        ]
        for (payload, error) in cases {
            var stream = ChatStream()
            _ = try stream.consume(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"list_apps","arguments":"{}"}}]}}]}"#)
            #expect(throws: error) { try stream.consume(payload) }
            #expect(try stream.takeReady() == nil)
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

    private func frame(_ parts: String, finish: Bool = false) -> String {
        let reason = finish ? #","finish_reason":"tool_calls""# : ""
        return #"{"choices":[{"delta":{"tool_calls":[\#(parts)]}\#(reason)}]}"#
    }

    private let first = #"{"index":0,"id":"a","function":{"name":"list_apps","arguments":"{}"}}"#
    private let second = #"{"index":1,"id":"b","function":{"name":"clear_annotations","arguments":"{}"}}"#

    @Test func nextIndexSealsOnlyTheCompletePrefix() throws {
        var stream = ChatStream()
        _ = try stream.consume(frame(first))
        #expect(try stream.takeReady() == nil)
        _ = try stream.consume(frame(second))
        #expect(try stream.takeReady()?.action == .listApps)
        #expect(!stream.finished)
        #expect(try stream.takeReady() == nil)
        #expect(stream.remainingNames == ["clear_annotations"])
        _ = try stream.consume(frame("", finish: true))
        #expect(try stream.takeReady()?.action == .clearAnnotations)
        #expect(try stream.takeReady() == nil)
        #expect(stream.remainingNames.isEmpty)
    }

    @Test func interleavedAndOutOfOrderDeltasPreserveIndexOrder() throws {
        for reversed in [false, true] {
            var stream = ChatStream()
            let partial = first.replacingOccurrences(of: "{}", with: "{")
            let pair = reversed ? [second, partial] : [partial, second]
            for part in pair {
                _ = try stream.consume(frame(part))
                #expect(try stream.takeReady() == nil)
            }
            _ = try stream.consume(frame(#"{"index":0,"function":{"arguments":"}"}}"#))
            #expect(try stream.takeReady()?.action == .listApps)
            _ = try stream.consume(frame("", finish: true))
            #expect(try stream.takeReady()?.action == .clearAnnotations)
        }
    }

    @Test func duplicateAndMissingIndicesCannotReplayOrReorderCalls() throws {
        for parts in [first + "," + first, second, first + "," + second.replacingOccurrences(of: #""b""#, with: #""a""#)] {
            var stream = ChatStream()
            #expect(throws: AgentError.invalidResponse) { try stream.consume(frame(parts, finish: true)) }
            #expect(stream.remainingNames.isEmpty)
        }
        var stream = ChatStream()
        _ = try stream.consume(frame(first + "," + second))
        #expect(try stream.takeReady()?.action == .listApps)
        #expect(throws: AgentError.invalidResponse) { try stream.consume(frame(first)) }
        #expect(try stream.takeReady() == nil)
    }

    @Test func finalMessageCanSupplyCallsOrRepeatAPrefixExactlyOnce() throws {
        let message = #"{"choices":[{"delta":{},"message":{"role":"assistant","tool_calls":[{"type":"function","id":"a","function":{"name":"list_apps","arguments":"{}"}},{"type":"function","id":"b","function":{"name":"clear_annotations","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"#
        for prefix in [false, true] {
            var stream = ChatStream()
            if prefix {
                _ = try stream.consume(frame(first + "," + second))
                #expect(try stream.takeReady()?.action == .listApps)
                #expect(throws: AgentError.invalidResponse) {
                    try stream.consume(message.replacingOccurrences(of: "list_apps", with: "get_ui_tree"))
                }
            }
            _ = try stream.consume(message)
            if !prefix { #expect(try stream.takeReady()?.action == .listApps) }
            #expect(try stream.takeReady()?.action == .clearAnnotations)
            #expect(try stream.takeReady() == nil)
        }
    }
}

@Test func nullFinishCannotSealASnapshot() throws {
    let body = #"{"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"a","type":"function","function":{"name":"list_apps","arguments":"{}"}}]},"finish_reason":null}]}"#
    for buffered in [true, false] {
        var stream = ChatStream()
        #expect(throws: AgentError.invalidResponse) { try stream.consume(Data(body.utf8), buffered: buffered) }
        #expect(!stream.finished)
        #expect(try stream.takeReady() == nil)
    }
}

@Test func issuedArgumentsCanOnlyGainJSONWhitespace() throws {
    var stream = ChatStream()
    _ = try stream.consume(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"list_apps","arguments":"{}"}},{"index":1,"id":"b","function":{"name":"clear_annotations","arguments":"{}"}}]}}]}"#)
    #expect(try stream.takeReady()?.action == .listApps)
    for fragment in ["x", "\u{a0}"] {
        let update = #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\#(fragment)"}}]}}]}"#
        #expect(throws: AgentError.invalidResponse) { try stream.consume(update) }
    }
    _ = try stream.consume(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":" \r\n\t"}}]},"finish_reason":"tool_calls"}]}"#)
    #expect(try stream.takeReady()?.action == .clearAnnotations)
}

@Test func assistantTextHasAnAggregateUTF8Budget() throws {
    let full = String(repeating: "é", count: ChatStream.maximumTextBytes / 2)
    var stream = ChatStream()
    _ = try stream.consume(#"{"choices":[{"delta":{"content":"\#(full)"}}]}"#)
    for payload in [
        #"{"choices":[{"delta":{"content":"!"}}]}"#,
        #"{"choices":[{"message":{"role":"assistant","content":"\#(full)!"},"finish_reason":"stop"}]}"#
    ] {
        #expect(throws: AgentError.invalidResponse) { try stream.consume(payload) }
        #expect(!stream.finished && stream.text == full)
    }
}
