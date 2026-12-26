import Foundation
import IOKit.pwr_mgt
import Testing
@testable import CheContainerMCPCore

/// The program itself, with a stand-in for the `container` CLI that notes each call.
struct ServerProcessTests {
    static var program: URL? {
        let folder = Bundle(for: FakePower.self).bundleURL.deletingLastPathComponent()
        return [folder, folder.deletingLastPathComponent()].map { $0.appendingPathComponent("CheContainerMCP") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func holdsAssertion(_ pid: pid_t) -> Bool {
        var all: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess, let all = all?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
        else { return false }
        return all[NSNumber(value: pid)]?.contains { $0[kIOPMAssertionNameKey] as? String == IOKitPowerAssertion.name } ?? false
    }

    @Test(arguments: [true, false])
    func `A server that starts looks at running jobs only to keep the Mac awake`(keepAwake: Bool) async throws {
        let program = try #require(Self.program)
        let dir = try TempDir()
        let paths = StatePaths(root: URL(fileURLWithPath: try dir.dir("state")))
        let store = JobStore(paths: paths), id = "cj-20261121000000-0000aa"
        var record = sampleRecord(id: id, started: Date())
        (record.launched, record.hostSleepAtStart) = (true, .current())
        try store.save(record)
        let list = #"[{"configuration":{"id":"\#(id)","labels":{"che-container-mcp.job":"\#(id)"}},"status":{"state":"running"}}]"#
        let calls = dir.url.appendingPathComponent("calls")
        let cli = try dir.executable("container", script: """
        echo "$*" >> '\(calls.path)'
        case "$1" in --version) echo 'container CLI version 1.7.1 (build: release, commit: a15b460)' ;; list) echo '\(list)' ;; esac
        """)
        try JSONSerialization.data(withJSONObject: ["container_path": cli, "keep_awake": keepAwake]).write(to: paths.configFile)

        let server = Process(), input = Pipe()
        server.executableURL = program
        server.environment = ["CHE_CONTAINER_MCP_HOME": paths.root.path, "PATH": "/usr/bin:/bin"]
        server.standardInput = input
        server.standardOutput = FileHandle.nullDevice
        try server.run()
        defer { try? input.fileHandleForWriting.close(); server.waitUntilExit() }
        var held = false
        for _ in 0..<(keepAwake ? 100 : 15) where !held {
            try await Task.sleep(for: .milliseconds(100))
            held = holdsAssertion(server.processIdentifier)
        }
        #expect(server.isRunning)
        #expect(held == keepAwake)
        #expect(FileManager.default.fileExists(atPath: calls.path) == keepAwake)
    }
}
