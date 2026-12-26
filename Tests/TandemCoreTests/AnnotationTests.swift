import Foundation
import Testing
@testable import TandemCore

struct AnnotationTests {
    let ring = Annotation.circle(CGRect(x: -20, y: 30, width: 80, height: 40))
    let label = Annotation.label(at: CGPoint(x: 100, y: 120), text: "Choose PNG")

    @Test func addReplaceClearAreAtomicAndBounded() throws {
        var store = AnnotationStore()
        try store.add([ring])
        try store.add([label])
        #expect(store.marks == [ring, label])
        #expect(throws: Tool.InvalidValue.self) { try store.add([], replace: true) }
        #expect(throws: Tool.InvalidValue.self) {
            try store.add([ring, .label(at: .zero, text: "")], replace: true)
        }
        #expect(store.marks == [ring, label])
        let full = Array(repeating: label, count: AnnotationStore.limit)
        try store.add(full, replace: true)
        #expect(throws: Tool.InvalidValue.self) { try store.add([ring]) }
        #expect(throws: Tool.InvalidValue.self) { try store.add(full + [ring], replace: true) }
        #expect(store.marks == full)
        store.clear()
        store.clear()
        #expect(store.marks.isEmpty)
    }

    @Test func decodesCoordinatesAndInspectedTargets() throws {
        let json = #"""
        {"replace":true,"marks":[
            {"kind":"circle","x":-20,"y":30,"width":80,"height":40},
            {"kind":"arrow","from_x":1.5,"from_y":2,"x":-200,"y":5,"text":"Here"},
            {"kind":"label","x":100,"y":120,"text":"Choose PNG"},
            {"kind":"circle","id":"e3","text":"First"},
            {"kind":"arrow","id":"e4"},
            {"kind":"label","id":"e5","text":"Next"}
        ]}
        """#
        let action = try Tool.decode(name: "annotate", arguments: json)
        #expect(action == .annotate([
            .positioned(ring), .positioned(.arrow(from: CGPoint(x: 1.5, y: 2), to: CGPoint(x: -200, y: 5), text: "Here")),
            .positioned(label), .circle(id: "e3", text: "First"), .arrow(id: "e4"), .label(id: "e5", text: "Next")
        ], replace: true))
        #expect(action.requiresForeground)
        #expect(!Action.annotate([.positioned(label)]).requiresForeground)
    }

    @Test func acceptsOnlyStrictCaptionColors() throws {
        func decode(_ fields: String) throws -> Action {
            try Tool.decode(name: "annotate", arguments: #"{"marks":[{"kind":"label","id":"e2","text":"Here",\#(fields)}]}"#)
        }
        let short = try decode(##""text_color":"#fA0","background_color":"#057""##)
        let full = try decode(##""text_color":"#FFaa00","background_color":"#005577""##)
        #expect(short == full)
        guard case .annotate(let requests, _) = short,
              case .label(_, _, let colors) = try requests[0].resolve(frame: { _ in .zero })
        else { Issue.record("Expected an element label."); return }
        #expect(colors.text == 0xFFAA00 && colors.background == 0x005577)
        #expect(try decode(##""text_color":"#fff""##) != decode(##""background_color":"#fff""##))
        for field in ["text_color", "background_color"] {
            for value in ["null", "123", "false", "[]", "{}", #""fff""#, ##""#abcd""##, ##""#12345678""##,
                          ##""#xyz""##, ##""#-12""##, ##""#12 ""##, ##"" #abc""##, ##""#fff\n""##] {
                #expect(throws: (any Error).self) { try decode("\"\(field)\":\(value)") }
            }
        }
        #expect(throws: (any Error).self) { try decode(##""text_color":"#fff","extra":true"##) }
        #expect(throws: (any Error).self) {
            try Tool.decode(name: "annotate", arguments: ##"{"marks":[{"kind":"circle","id":"e1","text_color":"#fff"}]}"##)
        }
    }

    @Test func schemaDescribesCaptionColorHexFormat() throws {
        let annotate = try #require(Tool.all.first { $0.name == "annotate" })
        let function = try #require(annotate.schema["function"] as? [String: Any])
        let parameters = try #require(function["parameters"] as? [String: Any])
        let properties = try #require(parameters["properties"] as? [String: Any])
        let marks = try #require(properties["marks"] as? [String: Any])
        let items = try #require(marks["items"] as? [String: Any])
        let fields = try #require(items["properties"] as? [String: Any])
        for key in ["text_color", "background_color"] {
            let field = try #require(fields[key] as? [String: Any])
            let description = try #require(field["description"] as? String)
            #expect(description.contains("#RGB") && description.contains("#RRGGBB"))
            #expect(field["pattern"] as? String != nil)
        }
    }

    @Test func rejectsInvalidCallsBeforeDispatch() {
        let id = #"{"kind":"circle","id":"e1"}"#
        let overLimit = Array(repeating: id, count: AnnotationStore.limit + 1).joined(separator: ",")
        for mark in [
            "", overLimit, #"{"kind":"line","id":"e1"}"#, #"{"kind":"circle","id":"e0"}"#,
            #"{"kind":"circle","id":"e1","x":10}"#, #"{"kind":"label","id":"e2","text":" "}"#,
            #"{"kind":"circle","x":0,"y":0,"width":-1,"height":2}"#,
            #"{"kind":"circle","x":0,"y":0,"width":8193,"height":2}"#,
            #"{"kind":"circle","x":99999,"y":0,"width":5,"height":1}"#,
            #"{"kind":"circle","id":"e1","text":null}"#, #"{"kind":"label","id":"e2","text":"a\nb"}"#,
            #"{"kind":"label","x":false,"y":5,"text":"Label"}"#,
            #"{"kind":"label","id":"e1","text":"\#(String(repeating: "a", count: 65))"}"#,
            #"{"kind":"arrow","x":1,"y":2}"#, #"{"kind":"arrow","from_x":1,"id":"e2"}"#,
            #"{"kind":"arrow","from_x":1,"from_y":2,"x":1,"y":2}"#,
            #"{"kind":"arrow","from_x":1e400,"from_y":2,"x":0,"y":0}"#,
            #"{"kind":"arrow","from_x":0,"from_y":-100001,"id":"e2"}"#
        ] {
            #expect(throws: (any Error).self) {
                try Tool.decode(name: "annotate", arguments: #"{"marks":[\#(mark)]}"#)
            }
        }
        #expect(throws: (any Error).self) { try Tool.decode(name: "clear_annotations", arguments: #"{"x":0}"#) }
        for value in [CGFloat.nan, .infinity, -.infinity] {
            #expect(throws: Tool.InvalidValue.self) { try Annotation.validate(CGPoint(x: value, y: 0)) }
        }
    }

    @Test func displayCoordinatesStayInPointsAcrossSeams() {
        let main = AnnotationDisplay(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), primaryMaxY: 900)
        let left = AnnotationDisplay(frame: CGRect(x: -1920, y: -60, width: 1920, height: 1080), primaryMaxY: 900)
        let rect = CGRect(x: -20, y: 30, width: 80, height: 40)
        #expect(main.local(rect) == rect)
        #expect(left.local(rect) == CGRect(x: 1900, y: 150, width: 80, height: 40))
        #expect(left.shows(ring) && main.shows(ring))
        #expect(!left.shows(label) && main.shows(label))
        #expect(left.local(CGPoint(x: -1920, y: -120)) == .zero)
        #expect(main.local(CGPoint(x: 720, y: 450)) == CGPoint(x: 720, y: 450))
        let above = AnnotationDisplay(frame: CGRect(x: 300, y: 900, width: 1280, height: 720), primaryMaxY: 900)
        #expect(above.local(CGPoint(x: 320, y: -700)) == CGPoint(x: 20, y: 20))
    }

    @Test func automaticPlacementUsesTheTargetDisplayAtItsEdges() throws {
        let left = AnnotationDisplay(frame: CGRect(x: -1920, y: -60, width: 1920, height: 1080), primaryMaxY: 900)
        let arrow = try AnnotationRequest.arrow(id: "e2").resolve(in: [left]) { _ in
            CGRect(x: -1910, y: -110, width: 60, height: 20)
        }
        #expect(arrow == .arrow(from: CGPoint(x: -1786, y: -42), to: CGPoint(x: -1880, y: -100)))
        let badge = try AnnotationRequest.label(id: "e2", text: "Next").resolve(in: [left]) { _ in
            CGRect(x: -130, y: 930, width: 60, height: 20)
        }
        #expect(badge == .label(at: CGPoint(x: -100, y: 898), text: "Next"))
        #expect(left.shows(badge))
    }

    @Test @MainActor func readOnlyMarksNeverCountAsADesktopChange() async {
        let actions: [Action] = [.annotate([.positioned(ring)]), .clearAnnotations]
        for action in actions {
            #expect(Settings().permits(action.name))
            #expect(!action.requiresApproval && !action.checksChanges)
            #expect(Policy.reason(for: action, context: "Delete") == nil)
            #expect(Policy.changeDisclosure(for: action, settings: Settings()) == nil)
        }
        let fixture = Fixture(actions + [.done("Clicked")])
        fixture.expectsExecution = true
        let finished = await fixture.run { _, _, _ in Issue.record("Unexpected review"); return false }
        #expect(!finished)
        #expect(fixture.actions == actions)
        #expect(fixture.reason == "The requested desktop action was not attempted.")
    }
}
