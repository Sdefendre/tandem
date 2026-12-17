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
// Keep at most 8192 bytes. The app redacts secrets in this output, so a cut must not leave part of
// one behind: end at the last line break, or else at the last space without a trailing digit group.
var output = Array(value.utf8)
if output.count > 8192 {
    output = Array(output.prefix(8192))
    if let cut = output.lastIndex(of: 0x0A) {
        output.removeSubrange(cut...)
    } else {
        output.removeSubrange((output.lastIndex(of: 0x20) ?? 0)...)
        while let last = output.last, (0x30...0x39).contains(last) || [0x20, 0x2D].contains(last) { output.removeLast() }
    }
    output += Array("\n[output truncated]".utf8)
}
FileHandle.standardOutput.write(Data(output))
