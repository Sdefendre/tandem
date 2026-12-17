import Foundation

// NSAppleScript is synchronous and main-thread only. Run it out of process
// so Stop can terminate it even if a target application stops responding.
let input = FileHandle.standardInput.readDataToEndOfFile()
guard let source = String(data: input, encoding: .utf8), let script = NSAppleScript(source: source)
else { exit(1) }
var failure: NSDictionary?
let reply = script.executeAndReturnError(&failure)
if let failure {
    let number = failure[NSAppleScript.errorNumber] as? Int ?? -1
    print("AppleScript error \(number)")
    exit(1)
}
let value = reply.stringValue ?? "Completed"
// The app redacts the helper's output. Never give it half a token or card group.
if value.utf8.count > 8192 {
    let prefix = String(decoding: value.utf8.prefix(8192), as: UTF8.self)
    let cut: String.Index
    if let newline = prefix.lastIndex(where: \.isNewline) {
        cut = newline
    } else {
        let whole = prefix[..<(prefix.lastIndex(where: \.isWhitespace) ?? prefix.startIndex)]
        // Drop whole groups, including "cc=4111", without shaving digits off a key.
        let last = whole.split(whereSeparator: \.isWhitespace).last { token in
            !token.suffix(4).allSatisfy { $0.isNumber || $0 == "-" }
        }
        cut = last?.endIndex ?? prefix.startIndex
    }
    FileHandle.standardOutput.write(Data((prefix[..<cut] + "\n[output truncated]").utf8))
} else {
    FileHandle.standardOutput.write(Data(value.utf8))
}
