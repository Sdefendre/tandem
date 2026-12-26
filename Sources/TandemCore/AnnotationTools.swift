import Foundation

extension Tool {
    static var annotationProperties: [String: Any] {
        let coordinate: [String: Any] = ["type": "number", "minimum": -Annotation.coordinateLimit,
                                          "maximum": Annotation.coordinateLimit]
        let size: [String: Any] = ["type": "number", "minimum": 1, "maximum": Annotation.sizeLimit]
        func color(_ description: String) -> [String: Any] {
            ["type": "string", "pattern": "^#[0-9A-Fa-f]{3}([0-9A-Fa-f]{3})?$", "description": description]
        }
        let fields: [String: Any] = [
            "kind": ["type": "string", "enum": ["circle", "arrow", "label"]],
            "id": ["type": "string", "pattern": "^e[1-9][0-9]{0,5}$"],
            "x": coordinate, "y": coordinate, "width": size, "height": size,
            "from_x": coordinate, "from_y": coordinate,
            "text_color": color("Hex color #RGB or #RRGGBB for caption text."),
            "background_color": color("Hex color #RGB or #RRGGBB for caption background."),
            "text": ["type": "string", "minLength": 1, "maxLength": Annotation.textLimit]
        ]
        let item: [String: Any] = ["type": "object", "properties": fields, "required": ["kind"],
                                   "additionalProperties": false]
        return [
            "marks": ["type": "array", "minItems": 1, "maxItems": AnnotationStore.limit, "items": item],
            "replace": ["type": "boolean", "default": false]
        ]
    }

    static func annotations(_ object: [String: Any]) throws -> Action {
        guard object.keys.allSatisfy({ $0 == "marks" || $0 == "replace" }),
              let marks = object["marks"] as? [[String: Any]], (1...AnnotationStore.limit).contains(marks.count) else {
            throw InvalidValue("Provide a marks array of 1 to \(AnnotationStore.limit) objects and optional replace.")
        }
        var replace = false
        if let value = object["replace"] {
            guard let flag = value as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
                throw InvalidValue("replace must be true or false.")
            }
            replace = flag.boolValue
        }
        return .annotate(try marks.map(annotation), replace: replace)
    }

    private static func annotation(_ fields: [String: Any]) throws -> AnnotationRequest {
        var remaining = fields
        func number(_ key: String) throws -> CGFloat {
            guard let n = remaining.removeValue(forKey: key) as? NSNumber,
                  CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
                throw InvalidValue("Provide a finite number for \(key).")
            }
            return CGFloat(n.doubleValue)
        }
        func point(_ x: String, _ y: String) throws -> CGPoint {
            let p = try CGPoint(x: number(x), y: number(y))
            try Annotation.validate(p)
            return p
        }
        var text: String?
        if let raw = remaining.removeValue(forKey: "text") {
            guard let value = raw as? String else { throw InvalidValue("text must be a string.") }
            try Annotation.validate(value)
            text = value
        }
        func color(_ key: String) throws -> String? {
            guard let raw = remaining.removeValue(forKey: key) else { return nil }
            guard text != nil, let hex = raw as? String else {
                throw InvalidValue("\(key) requires a text caption and a hex color string.")
            }
            return hex
        }
        let colors = try AnnotationColors(text: color("text_color"), background: color("background_color"))
        var id: String?
        if let raw = remaining.removeValue(forKey: "id") {
            guard let value = raw as? String, value.wholeMatch(of: /e[1-9][0-9]{0,5}/) != nil else {
                throw InvalidValue("Use a recent get_ui_tree element id such as e2.")
            }
            id = value
        }
        let request: AnnotationRequest
        switch remaining.removeValue(forKey: "kind") as? String {
        case "circle":
            if let id { request = .circle(id: id, text: text, colors: colors) }
            else {
                let rect = try CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
                request = .positioned(.circle(rect, text: text, colors: colors))
            }
        case "arrow":
            let start = remaining["from_x"] != nil || remaining["from_y"] != nil
                ? try point("from_x", "from_y") : nil
            if let id { request = .arrow(id: id, from: start, text: text, colors: colors) }
            else {
                guard let start else { throw InvalidValue("Provide from_x and from_y for an arrow to x,y.") }
                request = .positioned(.arrow(from: start, to: try point("x", "y"), text: text, colors: colors))
            }
        case "label":
            guard let text else { throw InvalidValue("A label requires text.") }
            if let id { request = .label(id: id, text: text, colors: colors) }
            else { request = .positioned(.label(at: try point("x", "y"), text: text, colors: colors)) }
        default: throw InvalidValue("Use circle, arrow or label for kind.")
        }
        guard remaining.isEmpty else {
            throw InvalidValue("Use only the fields for this mark and either id or coordinates.")
        }
        if case .positioned(let mark) = request { try mark.validate() }
        return request
    }
}
