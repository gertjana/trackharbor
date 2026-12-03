import Foundation
import Testing
@testable import TrackHarbor

struct RuntimeManagerTests {
    @Test(.timeLimit(.minutes(1))) func validatesArchiveWithLargeListing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "python-runtime-file-with-a-long-name"
        try Data().write(to: root.appendingPathComponent(name))
        let archive = root.appendingPathComponent("python.tar.gz")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-czf", archive.path, "-C", root.path] + Array(repeating: name, count: 3000)
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        try await RuntimeManager.validateTarArchive(at: archive.path)
    }
}
