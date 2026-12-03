import Foundation
import Testing
@testable import TrackHarbor

struct RuntimeManagerTests {
    @MainActor
    @Test(.timeLimit(.minutes(1))) func reportsExistingAndInstalledDependencies() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("python/bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("venv/bin"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try executable("#!/bin/sh\nexit 0\n", at: root.appendingPathComponent("python/bin/python3"))
        let spotdl = root.appendingPathComponent("venv/bin/spotdl")
        try executable(#"""
        #!/bin/sh
        mkdir -p "$HOME/.spotdl"
        case "$1" in
          --download-ffmpeg) tool=ffmpeg ;;
          --download-deno) tool=deno ;;
          *) exit 1 ;;
        esac
        /bin/dd if=/dev/zero bs=1024 count=256 2>/dev/null
        touch "$HOME/.spotdl/$tool"
        chmod +x "$HOME/.spotdl/$tool"
        """#, at: spotdl)

        var messages: [String] = []
        let tools = try await RuntimeManager.ensure(in: root) { messages.append($0) }
        #expect(tools.spotdl == spotdl.path)
        #expect(messages == [
            "Checking Python…", "Python is already installed.",
            "Checking spotDL…", "spotDL is already installed.",
            "Checking FFmpeg…", "FFmpeg not found. Downloading and installing FFmpeg…", "FFmpeg installed.",
            "Checking Deno…", "Deno not found. Downloading and installing Deno…", "Deno installed."
        ])

        messages = []
        _ = try await RuntimeManager.ensure(in: root) { messages.append($0) }
        #expect(messages.contains("FFmpeg is already installed."))
        #expect(messages.contains("Deno is already installed."))
    }

    @MainActor
    @Test func reportsSpotdlInstallation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("python/bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".spotdl"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try executable("#!/bin/sh\nexit 0\n", at: root.appendingPathComponent(".spotdl/ffmpeg"))
        try executable("#!/bin/sh\nexit 0\n", at: root.appendingPathComponent(".spotdl/deno"))
        let python = root.appendingPathComponent("python/bin/python3")
        try executable(#"""
        #!/bin/sh
        if [ "$2" = venv ]; then
          mkdir -p "$3/bin"
          printf '#!/bin/sh\nexit 0\n' > "$3/bin/python"
          printf '#!/bin/sh\nexit 0\n' > "$3/bin/spotdl"
          chmod +x "$3/bin/python" "$3/bin/spotdl"
        fi
        """#, at: python)
        var messages: [String] = []
        _ = try await RuntimeManager.ensure(in: root) { messages.append($0) }
        #expect(messages.contains("spotDL not found. Creating Python environment and installing spotDL…"))
        #expect(messages.contains("spotDL installed."))
    }

    @MainActor
    @Test func failedInstallationDoesNotReportSuccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("python/bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("venv/bin"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try executable("#!/bin/sh\nexit 0\n", at: root.appendingPathComponent("python/bin/python3"))
        try executable("#!/bin/sh\nprintf 'installation failed\\n'\nexit 1\n", at: root.appendingPathComponent("venv/bin/spotdl"))
        var messages: [String] = []
        do {
            _ = try await RuntimeManager.ensure(in: root) { messages.append($0) }
            Issue.record("Expected FFmpeg installation to fail")
        } catch {
            #expect(error.localizedDescription.contains("installation failed"))
        }
        #expect(messages.contains("FFmpeg not found. Downloading and installing FFmpeg…"))
        #expect(!messages.contains("FFmpeg installed."))
        #expect(!messages.contains("Checking Deno…"))
    }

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

    private func executable(_ contents: String, at url: URL) throws {
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
