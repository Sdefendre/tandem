import Foundation
import Testing
@testable import TandemApp

struct LauncherCatalogTests {
    // These ship with every supported macOS. With no running apps in `extra`, only the scan can find them.
    @Test func scanFindsSafariFinderAndPasswords() {
        let catalog = Destination.scan(extra: [])
        for id in ["com.apple.Safari", "com.apple.finder", "com.apple.Passwords", "com.apple.calculator"] {
            #expect(catalog.filter { $0.bundleID == id }.count == 1, "\(id)")
        }
    }

    @Test func otherBundlesStillNeedTheStandardPackageType() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func bundle(_ name: String, id: String, type: String) throws -> URL {
            let app = root.appending(path: name + ".app")
            let contents = app.appending(path: "Contents")
            try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
            let executable = contents.appending(path: "MacOS/" + name)
            try Data("#!/bin/sh\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            let info = ["CFBundleIdentifier": id, "CFBundleExecutable": name, "CFBundlePackageType": type]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appending(path: "Info.plist"))
            return app
        }
        #expect(Destination.read(try bundle("Standard", id: "test.standard", type: "APPL")) != nil)
        #expect(Destination.read(try bundle("Other", id: "test.other", type: "XPC!")) == nil)
        #expect(Destination.read(try bundle("Copy", id: "com.apple.finder", type: "FNDR")) == nil)
    }
}
