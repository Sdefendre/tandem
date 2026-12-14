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
FileHandle.standardOutput.write(Data(value.utf8.prefix(8192)))
