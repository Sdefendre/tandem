import Foundation

/// Offline, two-operand arithmetic and unit conversions. Never evaluate arbitrary expressions.
enum QuickMath {
    static func evaluate(_ text: String) -> String? {
        guard text.count <= 100 else { return nil }
        var input = text.replacingOccurrences(of: "\u{2019}", with: "'")
        for prefix in ["what is ", "what's ", "calculate ", "convert "] where input.hasPrefix(prefix) {
            input.removeFirst(prefix.count)
            break
        }
        let expression = /(-?\d+(?:\.\d+)?) *(plus|minus|times|multiplied by|divided by|[+×*÷\/−-]) *(-?\d+(?:\.\d+)?)/
        if let match = input.wholeMatch(of: expression), let a = Double(match.1), let b = Double(match.3) {
            let result: Double
            switch match.2 {
            case "+", "plus": result = a + b
            case "-", "−", "minus": result = a - b
            case "*", "×", "times", "multiplied by": result = a * b
            default:
                guard b != 0 else { return "Cannot divide by zero." }
                result = a / b
            }
            return result.isFinite ? format(result) : "Result out of range."
        }
        guard let match = input.wholeMatch(of: /(-?\d+(?:\.\d+)?) *([a-z]+) (?:to|in) ([a-z]+)/),
              let value = Double(match.1),
              let from = units[String(match.2)], let to = units[String(match.3)], from.group == to.group else { return nil }
        return "\(format((value * from.scale + from.offset - to.offset) / to.scale)) \(match.3)"
    }

    private static func format(_ value: Double) -> String {
        // Twelve digits hide binary rounding noise, but would silently round larger
        // results. Fifteen always fit in a Double. Adding zero clears a negative zero.
        String(format: abs(value) < 1e11 ? "%.12g" : "%.15g", value + 0)
    }

    private struct Unit {
        let group: String
        let scale: Double
        let offset: Double
    }
    private static let units: [String: Unit] = {
        var result: [String: Unit] = [:]
        func add(_ names: String, _ group: String, _ scale: Double, _ offset: Double = 0) {
            for alias in names.split(separator: " ") {
                result[String(alias)] = Unit(group: group, scale: scale, offset: offset)
            }
        }
        add("kg kilogram kilograms", "mass", 1)
        add("lb lbs pound pounds", "mass", 0.45359237)
        add("g gram grams", "mass", 0.001)
        add("m meter meters", "length", 1)
        add("cm centimeter centimeters", "length", 0.01)
        add("km kilometer kilometers", "length", 1000)
        add("mi mile miles", "length", 1609.344)
        add("ft feet foot", "length", 0.3048)
        add("inch inches in", "length", 0.0254)
        add("c celsius", "temperature", 1)
        add("f fahrenheit", "temperature", 5/9, -32 * 5/9)
        return result
    }()
}
