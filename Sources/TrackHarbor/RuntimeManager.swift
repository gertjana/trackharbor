import Foundation
import CryptoKit

struct RuntimeTools {
    let spotdl: String
    let deno: String
    let ffmpeg: String
    let searchPaths: [String]

    var environment: [String: String] {
        var values = ProcessInfo.processInfo.environment
        values["HOME"] = RuntimeManager.runtimeDirectory.path
        let paths = searchPaths + [values["PATH"] ?? "/usr/bin:/bin"]
        values["PATH"] = paths.joined(separator: ":")
        return values
    }
}

enum RuntimeManager {
    fileprivate static let runtimeDirectory = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/TrackHarbor/runtime", isDirectory: true)

    private static let expectedPythonHashes: [String: String] = [
        "cpython-3.13.18+20261124-aarch64-apple-darwin-install_only.tar.gz": "ae7030747b3daddea6925f4e270918c5d977f0347fe5d03adae94ce3a630ed74",
        "cpython-3.13.18+20261124-x86_64-apple-darwin-install_only.tar.gz": "0c3b06cbceff2c45077eb81718e604893401365a394f16a7ac380e92ce150e41"
    ]

    static func ensure() async throws -> RuntimeTools {
        try FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)

        let python = try await ensurePython()
        let venv = runtimeDirectory.appendingPathComponent("venv", isDirectory: true)
        let venvPython = venv.appendingPathComponent("bin/python").path
        let spotdl = venv.appendingPathComponent("bin/spotdl").path

        if !isRegularExecutableFile(atPath: spotdl) {
            try await run(python, arguments: ["-m", "venv", venv.path])
            try await run(venvPython, arguments: ["-m", "pip", "install", "--disable-pip-version-check", "--quiet", "spotdl==4.6.0"])
        }
        guard isRegularExecutableFile(atPath: spotdl) else {
            throw RuntimeError.setupFailed("spotdl could not be installed in the managed environment.")
        }

        let managedEnvironment = [
            "HOME": runtimeDirectory.path,
            "PATH": [venv.appendingPathComponent("bin").path, "/usr/bin", "/bin"].joined(separator: ":")
        ]
        let spotdlDirectory = runtimeDirectory.appendingPathComponent(".spotdl", isDirectory: true)
        let localFFmpeg = spotdlDirectory.appendingPathComponent("ffmpeg").path
        if !isRegularExecutableFile(atPath: localFFmpeg) {
            try await run(spotdl, arguments: ["--download-ffmpeg"], environment: managedEnvironment)
        }
        guard isRegularExecutableFile(atPath: localFFmpeg) else {
            throw RuntimeError.setupFailed("FFmpeg could not be installed in the managed environment.")
        }

        let deno = spotdlDirectory.appendingPathComponent("deno").path
        if !isRegularExecutableFile(atPath: deno) {
            try await run(spotdl, arguments: ["--download-deno"], environment: managedEnvironment)
        }
        guard isRegularExecutableFile(atPath: deno) else {
            throw RuntimeError.setupFailed("Deno could not be installed in the managed environment.")
        }

        return RuntimeTools(
            spotdl: spotdl,
            deno: deno,
            ffmpeg: localFFmpeg,
            searchPaths: [venv.appendingPathComponent("bin").path, spotdlDirectory.path]
        )
    }

    private static func ensurePython() async throws -> String {
        let pythonDirectory = runtimeDirectory.appendingPathComponent("python", isDirectory: true)
        if let existing = pythonExecutable(in: pythonDirectory) {
            return existing
        }

        let architecture = currentArchitecture
        let releaseTag = "20261124"
        let requestURL = URL(string: "https://api.github.com/repos/astral-sh/python-build-standalone/releases/tags/\(releaseTag)")!
        var request = URLRequest(url: requestURL)
        request.setValue("TrackHarbor macOS app", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let release = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let assets = release["assets"] as? [[String: Any]] else {
            throw RuntimeError.setupFailed("The portable Python release list could not be retrieved.")
        }

        let architectureToken = architecture == "arm64" ? "aarch64" : "x86_64"
        let candidates = assets.compactMap { asset -> (String, URL)? in
            guard let name = asset["name"] as? String,
                  let downloadURL = asset["browser_download_url"] as? String,
                  name.contains("cpython-3.13"),
                  name.contains("\(architectureToken)-apple-darwin-install_only.tar.gz"),
                  !name.contains("freethreaded"),
                  let url = URL(string: downloadURL) else { return nil }
            return (name, url)
        }
        guard let (assetName, archiveURL) = candidates.first else {
            throw RuntimeError.setupFailed("No compatible portable Python build was found for this Mac.")
        }
        guard let expectedHash = expectedPythonHashes[assetName] else {
            throw RuntimeError.setupFailed("The portable Python release is not on the approved list.")
        }

        let archive = runtimeDirectory.appendingPathComponent("python.tar.gz")
        let (archiveData, archiveResponse) = try await URLSession.shared.data(from: archiveURL)
        guard (archiveResponse as? HTTPURLResponse)?.statusCode == 200 else {
            throw RuntimeError.setupFailed("The portable Python runtime could not be downloaded.")
        }
        let actualHash = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
        guard actualHash == expectedHash else {
            throw RuntimeError.setupFailed("The portable Python archive failed integrity verification.")
        }
        try archiveData.write(to: archive, options: .atomic)
        try await validateTarArchive(at: archive.path)
        try await run("/usr/bin/tar", arguments: ["-xzf", archive.path, "-C", runtimeDirectory.path])
        try? FileManager.default.removeItem(at: archive)
        guard let python = pythonExecutable(in: pythonDirectory) else {
            throw RuntimeError.setupFailed("The portable Python archive did not contain a usable interpreter.")
        }
        return python
    }

    private static func pythonExecutable(in directory: URL) -> String? {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isExecutableKey]) else {
            return nil
        }
        for case let fileURL as URL in enumerator where fileURL.lastPathComponent.hasPrefix("python3") {
            if FileManager.default.isExecutableFile(atPath: fileURL.path) {
                return fileURL.path
            }
        }
        return nil
    }

    private static var currentArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    static func validateTarArchive(at path: String) async throws {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-tzf", path]
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let outputTask = Task.detached {
            pipe.fileHandleForReading.readDataToEndOfFile()
        }
        let status = await withCheckedContinuation { continuation in
            process.terminationHandler = { process in
                continuation.resume(returning: process.terminationStatus)
            }
        }
        let data = await outputTask.value
        guard status == 0, let listing = String(data: data, encoding: .utf8) else {
            throw RuntimeError.setupFailed("The portable Python archive could not be inspected.")
        }
        for rawLine in listing.split(separator: "\n") {
            let entry = String(rawLine)
            guard !entry.isEmpty else { continue }
            if entry.hasPrefix("/") {
                throw RuntimeError.setupFailed("The portable Python archive contains an unsafe path.")
            }
            let components = entry.split(separator: "/")
            if components.contains("..") {
                throw RuntimeError.setupFailed("The portable Python archive contains an unsafe path.")
            }
            if entry.contains("\\") {
                throw RuntimeError.setupFailed("The portable Python archive contains an unsafe path.")
            }
        }
    }

    private static func isRegularExecutableFile(atPath path: String) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: path) else { return false }
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            return attrs[.type] as? FileAttributeType == .typeRegular
        } catch {
            return false
        }
    }

    private static func run(_ executable: String, arguments: [String], environment: [String: String]? = nil) async throws {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let status = await withCheckedContinuation { continuation in
            process.terminationHandler = { process in
                continuation.resume(returning: process.terminationStatus)
            }
        }
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard status == 0 else {
            throw RuntimeError.setupFailed(output.suffix(1200).description.isEmpty ? "\(executable) failed." : output.suffix(1200).description)
        }
    }
}

private enum RuntimeError: LocalizedError {
    case setupFailed(String)

    var errorDescription: String? {
        switch self {
        case .setupFailed(let message): message
        }
    }
}
