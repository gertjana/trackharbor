import AppKit
import Foundation
import SwiftTerm
import Darwin

enum AudioProvider: String, CaseIterable, Identifiable {
    case youtubeMusic = "youtube-music"
    case youtube
    case soundcloud
    case bandcamp
    case piped

    var id: String { rawValue }

    var title: String {
        switch self {
        case .youtubeMusic: "YouTube Music"
        case .youtube: "YouTube"
        case .soundcloud: "SoundCloud"
        case .bandcamp: "Bandcamp"
        case .piped: "Piped"
        }
    }
}

enum TrackState {
    case waiting
    case downloading
    case succeeded
    case unavailable
    case downloadFailed
    case conversionFailed

    var title: String {
        switch self {
        case .waiting: "Waiting"
        case .downloading: "Downloading"
        case .succeeded: "Succeeded"
        case .unavailable: "Not found"
        case .downloadFailed: "Download failed"
        case .conversionFailed: "Conversion failed"
        }
    }

    var icon: String {
        switch self {
        case .waiting: "circle"
        case .downloading: "arrow.down.circle"
        case .succeeded: "checkmark.circle.fill"
        case .unavailable: "questionmark.circle"
        case .downloadFailed, .conversionFailed: "xmark.circle"
        }
    }
}

struct TrackProgress: Identifiable {
    let id = UUID()
    var title: String
    var state: TrackState = .waiting
    var detail = ""
}

struct ExtractedTracks {
    let tracks: [TrackProgress]
    let albumArtist: String?
    let albumTitle: String?

    init?(data: Data) {
        guard let records = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        tracks = records.compactMap { record in
            let name = (record["name"] as? String) ?? (record["title"] as? String)
            guard let name, !name.isEmpty else { return nil }
            let artist = (record["artist"] as? String)
                ?? (record["artists"] as? [String])?.joined(separator: ", ")
                ?? ""
            return TrackProgress(title: artist.isEmpty ? name : "\(artist) - \(name)")
        }
        let album = records.first { record in
            guard let artist = record["album_artist"] as? String,
                  let title = record["album_name"] as? String else { return false }
            return !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        albumArtist = album?["album_artist"] as? String
        albumTitle = album?["album_name"] as? String
    }
}

@MainActor
final class DownloadViewModel: NSObject, ObservableObject, @preconcurrency TerminalViewDelegate {
    @Published var spotifyURL = ""
    @Published var outputDirectory = "~/Music/TrackHarbor"
    @Published var usePlaylistSubdirectory = true
    @Published var selectedAudioProviders: Set<AudioProvider> = [.youtubeMusic]
    @Published private(set) var progress = 0.0
    @Published private(set) var progressMessage = "Ready to download."
    @Published private(set) var statusTitle = "Ready"
    @Published private(set) var statusIcon = "checkmark.circle"
    @Published private(set) var errorMessage: String?
    @Published private(set) var isRunning = false
    @Published private(set) var tracks: [TrackProgress] = []
    @Published private(set) var hasDownloadErrors = false
    @Published private var completedURL: String?

    private var task: Task<Void, Never>?
    private var process: Process?
    private var terminalDescriptor: Int32?
    private var currentTrackIndex: Int?
    private var expectedTrackCount: Int?
    private var outputLines: [String] = []
    let terminalView = TerminalView(frame: .zero)
    private let ensureRuntime: (@escaping @MainActor (String) -> Void) async throws -> RuntimeTools

    init(ensureRuntime: @escaping (@escaping @MainActor (String) -> Void) async throws -> RuntimeTools = { progress in
        try await RuntimeManager.ensure(onProgress: progress)
    }) {
        self.ensureRuntime = ensureRuntime
        super.init()
        terminalView.terminalDelegate = self
        terminalView.configureNativeColors()
    }

    convenience init(ensureRuntime: @escaping () async throws -> RuntimeTools) {
        self.init(ensureRuntime: { _ in try await ensureRuntime() })
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard let descriptor = terminalDescriptor, newCols > 0, newRows > 0 else { return }
        var size = winsize(ws_row: UInt16(clamping: newRows), ws_col: UInt16(clamping: newCols), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(descriptor, TIOCSWINSZ, &size)
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func send(source: TerminalView, data: ArraySlice<UInt8>) {}
    func scrolled(source: TerminalView, position: Double) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    var canRetry: Bool {
        !isRunning && (hasDownloadErrors || tracks.contains {
            $0.state == .unavailable || $0.state == .downloadFailed || $0.state == .conversionFailed
        })
    }

    var canDownload: Bool {
        let url = spotifyURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return !isRunning && !url.isEmpty && url != completedURL
    }

    deinit {
        task?.cancel()
        process?.terminate()
    }

    func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            outputDirectory = url.path
        }
    }

    func pasteSpotifyURL() {
        if let clipboardText = NSPasteboard.general.string(forType: .string) {
            spotifyURL = clipboardText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func resetForNewURL() {
        guard !isRunning else { return }
        tracks = []
        progress = 0
        progressMessage = "Ready to download."
        statusTitle = "Ready"
        statusIcon = "checkmark.circle"
        errorMessage = nil
        currentTrackIndex = nil
        expectedTrackCount = nil
        hasDownloadErrors = false
        terminalView.feed(text: "\u{1B}c")
    }

    func startDownload() {
        guard !isRunning else { return }
        errorMessage = nil
        guard isValidURL else {
            statusTitle = "Check the playlist URL"
            statusIcon = "exclamationmark.triangle"
            errorMessage = "Paste a Spotify playlist or album URL beginning with https://open.spotify.com/."
            return
        }
        let directory = expandedDirectory
        guard !directory.isEmpty else {
            statusTitle = "Choose a download folder"
            statusIcon = "exclamationmark.triangle"
            errorMessage = "The download folder cannot be empty."
            return
        }
        let audioProviders = AudioProvider.allCases.filter { selectedAudioProviders.contains($0) }
        guard !audioProviders.isEmpty else {
            statusTitle = "Choose an audio provider"
            statusIcon = "exclamationmark.triangle"
            errorMessage = "Select at least one audio provider."
            return
        }

        isRunning = true
        statusTitle = "Preparing download"
        statusIcon = "arrow.down.circle"
        progress = 0
        progressMessage = "Checking spotdl and creating the download folder…"
        tracks = []
        currentTrackIndex = nil
        expectedTrackCount = nil
        hasDownloadErrors = false
        terminalView.feed(text: "\u{1B}c")
        task = Task { [weak self] in
            guard let self else { return }
            await self.run(url: spotifyURL.trimmingCharacters(in: .whitespacesAndNewlines), directory: directory, audioProviders: audioProviders)
        }
    }

    func cancelDownload() {
        process?.terminate()
        task?.cancel()
        finish(title: "Cancelled", icon: "xmark.circle", message: "The download was cancelled.", error: nil)
    }

    private func run(url: String, directory: String, audioProviders: [AudioProvider]) async {
        let metadataURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("spotdl-\(UUID().uuidString).spotdl")
        defer { try? FileManager.default.removeItem(at: metadataURL) }
        do {
            update(title: "Setting up TrackHarbor", icon: "gearshape", message: "Preparing the managed downloader environment…", progress: 0)
            let tools = try await ensureRuntime { [weak self] message in
                guard let self, self.isRunning, !Task.isCancelled else { return }
                self.progressMessage = message
                self.terminalView.feed(text: message + "\r\n")
            }
            try Task.checkCancellation()
            let isAlbum = URL(string: url)?.path.hasPrefix("/album/") == true
            var extracted: ExtractedTracks?
            if isAlbum && usePlaylistSubdirectory {
                update(title: "Reading album", icon: "music.note.list", message: "Reading album details from Spotify…", progress: 0)
                extracted = try await extractTracks(executable: tools.spotdl, environment: tools.environment, url: url, metadataURL: metadataURL)
                try Task.checkCancellation()
                tracks = extracted?.tracks ?? []
                guard !tracks.isEmpty else {
                    throw DownloadError.processFailed("No songs were found in this album.")
                }
            }
            let destination = try await destinationDirectory(baseDirectory: directory, url: url, extracted: extracted)
            try FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)

            try Task.checkCancellation()
            update(title: "Downloading playlist", icon: "arrow.down.circle", message: "Downloading music…", progress: 0)
            do {
                outputLines = []
                _ = try await executeSpotdl(executable: tools.spotdl, environment: tools.environment, ffmpeg: tools.ffmpeg, query: extracted == nil ? url : metadataURL.path, directory: destination, audioProviders: audioProviders)
                completedURL = url
                finish(title: "Download complete", icon: "checkmark.circle.fill", message: "Your music is ready in \(destination)", error: nil)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                hasDownloadErrors = true
                finish(title: "Download finished with errors", icon: "exclamationmark.triangle", message: "Some songs could not be downloaded.", error: error.localizedDescription)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            finish(title: "Could not start download", icon: "xmark.circle", message: "Fix the issue below and try again.", error: error.localizedDescription)
        }
    }

    private func executeSpotdl(executable: String, environment: [String: String], ffmpeg: String, query: String, directory: String, audioProviders: [AudioProvider]) async throws -> String {
        let process = Process()
        let errorsURL = FileManager.default.temporaryDirectory.appendingPathComponent("spotdl-errors-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: errorsURL) }
        var master: Int32 = -1
        var slave: Int32 = -1
        let columns = max(1, min(500, terminalView.getTerminal().cols))
        let rows = max(1, min(500, terminalView.getTerminal().rows))
        var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(columns), ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &size) == 0 else {
            throw DownloadError.processFailed("Could not create the spotDL terminal.")
        }
        let reader = FileHandle(fileDescriptor: master, closeOnDealloc: true)
        let writer = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["download", query, "--audio"] + audioProviders.map(\.rawValue)
            + ["--output", directory, "--format", "mp3", "--bitrate", "320k", "--ffmpeg", ffmpeg, "--overwrite", "skip", "--print-errors", "--save-errors", errorsURL.path]
        process.standardOutput = writer
        process.standardError = writer
        var terminalEnvironment = environment
        terminalEnvironment["TERM"] = "xterm-256color"
        terminalEnvironment.removeValue(forKey: "COLUMNS")
        terminalEnvironment.removeValue(forKey: "LINES")
        process.environment = terminalEnvironment
        self.process = process

        do { try process.run() } catch {
            try? reader.close()
            try? writer.close()
            self.process = nil
            throw error
        }
        terminalDescriptor = master
        try? writer.close()
        let outputTask = Task.detached { [weak self] in
            while true {
                let data = (try? reader.read(upToCount: 8192)) ?? Data()
                if data.isEmpty { break }
                await self?.consumeTerminal(data)
            }
        }
        let terminationStatus = await withCheckedContinuation { continuation in
            process.terminationHandler = { process in
                continuation.resume(returning: process.terminationStatus)
            }
        }
        await outputTask.value
        terminalDescriptor = nil
        try? reader.close()
        self.process = nil
        try Task.checkCancellation()
        let output = outputLines.joined(separator: "\n")
        guard terminationStatus == 0 else {
            throw DownloadError.processFailed(output.isEmpty ? "spotdl exited with code \(terminationStatus)." : output.suffix(1200).description)
        }
        if let errors = try? String(contentsOf: errorsURL, encoding: .utf8), !errors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw DownloadError.processFailed(String(errors.suffix(1200)))
        }
        return output
    }

    private func extractTracks(executable: String, environment: [String: String], url: String, metadataURL: URL) async throws -> ExtractedTracks {
        let output = try await executeCommand(
            executable: executable,
            arguments: ["save", url, "--save-file", metadataURL.path],
            environment: environment,
            onLine: { [weak self] line in
                self?.consumeExtraction(line: line)
            }
        )
        guard let data = try? Data(contentsOf: metadataURL),
              let extracted = ExtractedTracks(data: data) else {
            throw DownloadError.processFailed(output.isEmpty ? "spotdl did not return playlist metadata." : output)
        }
        return extracted
    }

    private func destinationDirectory(baseDirectory: String, url: String, extracted: ExtractedTracks?) async throws -> String {
        guard usePlaylistSubdirectory else { return baseDirectory }
        update(title: "Preparing destination", icon: "folder", message: "Reading the playlist or album title…", progress: 0)
        if URL(string: url)?.path.hasPrefix("/album/") == true {
            return try albumDirectory(baseDirectory: baseDirectory, artist: extracted?.albumArtist, title: extracted?.albumTitle)
        }
        guard let title = try await spotifyFolderTitle(for: url) else {
            throw DownloadError.processFailed("Spotify did not provide a playlist or album title.")
        }
        let safeTitle = sanitizeDirectoryName(title)
        guard !safeTitle.isEmpty else {
            throw DownloadError.processFailed("The Spotify title cannot be used as a folder name.")
        }
        return (baseDirectory as NSString).appendingPathComponent(safeTitle)
    }

    func albumDirectory(baseDirectory: String, artist: String?, title: String?) throws -> String {
        guard let artist, let title else {
            throw DownloadError.processFailed("spotdl did not provide the album artist and title.")
        }
        let safeArtist = sanitizeDirectoryName(artist)
        let safeTitle = sanitizeDirectoryName(title)
        guard !safeArtist.isEmpty, !safeTitle.isEmpty else {
            throw DownloadError.processFailed("The album artist or title cannot be used as a folder name.")
        }
        let artistDirectory = (baseDirectory as NSString).appendingPathComponent(safeArtist)
        return (artistDirectory as NSString).appendingPathComponent(safeTitle)
    }

    private func spotifyFolderTitle(for url: String) async throws -> String? {
        var components = URLComponents(string: "https://open.spotify.com/oembed")
        components?.queryItems = [URLQueryItem(name: "url", value: url)]
        guard let metadataURL = components?.url else {
            throw DownloadError.processFailed("The Spotify URL could not be prepared for metadata lookup.")
        }
        let (data, response) = try await URLSession.shared.data(from: metadataURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw DownloadError.processFailed("Spotify metadata could not be retrieved for this URL.")
        }
        let metadata = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let title = metadata?["title"] as? String else { return nil }
        return title
    }

    private func sanitizeDirectoryName(_ value: String) -> String {
        let invalidCharacters = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let sanitized = value.unicodeScalars.map {
            invalidCharacters.contains($0) ? "-" : Character($0)
        }
        return String(sanitized)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".")))
            .prefix(80)
            .description
    }

    private func executeCommand(executable: String, arguments: [String], environment: [String: String], onLine: (@MainActor (String) -> Void)? = nil) async throws -> String {
        let command = Process()
        let pipe = Pipe()
        command.executableURL = URL(fileURLWithPath: executable)
        command.arguments = arguments
        command.environment = environment
        command.standardOutput = pipe
        command.standardError = pipe
        process = command
        try command.run()
        let outputTask = Task.detached {
            var output = Data()
            var line = Data()
            for try await byte in pipe.fileHandleForReading.bytes {
                output.append(byte)
                if byte == 10 || byte == 13 {
                    if !line.isEmpty, let onLine {
                        let text = String(decoding: line, as: UTF8.self)
                        await onLine(text)
                    }
                    line.removeAll(keepingCapacity: true)
                } else if onLine != nil {
                    line.append(byte)
                }
            }
            if !line.isEmpty, let onLine {
                let text = String(decoding: line, as: UTF8.self)
                await onLine(text)
            }
            return output
        }
        let status = await withCheckedContinuation { continuation in
            command.terminationHandler = { process in
                continuation.resume(returning: process.terminationStatus)
            }
        }
        process = nil
        let output = String(data: try await outputTask.value, encoding: .utf8) ?? ""
        try Task.checkCancellation()
        guard status == 0 else {
            throw DownloadError.processFailed(output.isEmpty ? "spotdl exited with code \(status)." : output.suffix(1200).description)
        }
        return output
    }

    private func consumeExtraction(line: String) {
        guard isRunning, statusTitle == "Reading album" else { return }
        let text = line.replacingOccurrences(of: #"\x1B\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
        let display = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !display.isEmpty { terminalView.feed(text: display + "\r\n") }
        guard let range = text.range(of: #"Found\s+\d+\s+songs?\s+in\s+"#, options: [.regularExpression, .caseInsensitive]) else { return }
        let count = text[range].split(whereSeparator: { !$0.isNumber }).first.flatMap { Int($0) }
        guard let count else { return }
        progressMessage = "Found \(count) songs. Extracting song details from Spotify…"
    }

    private func consumeTerminal(_ data: Data) {
        terminalView.feed(byteArray: Array(data)[...])
    }

    private func consume(line: String) async {
        let text = line.replacingOccurrences(of: #"\x1B\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        outputLines.append(text)
        let pattern = #"\[?(\d+)\s*/\s*(\d+)\]?"#
        if let match = text.range(of: pattern, options: .regularExpression) {
            let values = text[match].split(separator: "/").compactMap {
                Double($0.trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "[]"))))
            }
            if values.count == 2, values[1] > 0 {
                let index = max(0, Int(values[0]) - 1)
                expectedTrackCount = Int(values[1])
                currentTrackIndex = index
                ensureTrack(index: index, title: titleFrom(text) ?? "Track \(index + 1)")
                progress = min(1, values[0] / values[1])
            }
        }
        let lowercased = text.lowercased()
        if lowercased.contains("failed to convert") || lowercased.contains("ffmpegerror") || lowercased.contains("conversion failed") {
            updateTrack(state: .conversionFailed, detail: text, title: lineTrackTitle(text))
        } else if lowercased.contains("no results") || lowercased.contains("not found") || lowercased.contains("could not find") || lowercased.contains("no song") {
            updateTrack(state: .unavailable, detail: text, title: lineTrackTitle(text))
        } else if lowercased.contains("failed to download") || lowercased.contains("could not download") || lowercased.contains("unable to download") {
            updateTrack(state: .downloadFailed, detail: text, title: lineTrackTitle(text))
        } else if lowercased.contains("downloaded") || lowercased.contains("download complete") || lowercased.contains("saved") || lowercased.contains("skipped") || lowercased.contains("skipping") {
            updateTrack(state: .succeeded, detail: text, title: lineTrackTitle(text))
        } else if lowercased.contains("searching") || lowercased.contains("downloading") || lowercased.contains("converting") {
            updateTrack(state: .downloading, detail: text, title: lineTrackTitle(text))
        }
        if lowercased.contains("download") || lowercased.contains("convert") || lowercased.contains("save") || lowercased.contains("search") {
            progressMessage = text
        }
    }

    private func ensureTrack(index: Int, title: String) {
        while tracks.count <= index {
            let number = tracks.count + 1
            tracks.append(TrackProgress(title: expectedTrackCount == nil ? title : "Track \(number)"))
        }
        if tracks[index].title.hasPrefix("Track "), !title.hasPrefix("Track ") {
            tracks[index].title = title
        }
    }

    private func updateTrack(state: TrackState, detail: String, title: String?) {
        let parsedTitle = title ?? titleFrom(detail)
        let index: Int
        if let parsedTitle,
           let matchingIndex = tracks.firstIndex(where: {
                       guard !$0.title.hasPrefix("Track ") else { return false }
                       let existing = $0.title.lowercased()
                      let parsed = parsedTitle.lowercased()
                      return existing.contains(parsed) || parsed.contains(existing)
                  }) {
            index = matchingIndex
        } else if let currentTrackIndex {
            index = currentTrackIndex
        } else if expectedTrackCount != nil {
            index = tracks.firstIndex(where: { $0.state == .waiting }) ?? max(0, tracks.count - 1)
        } else if let parsedTitle, tracks.last?.title != parsedTitle {
            index = tracks.count
        } else {
            index = max(0, tracks.count - 1)
        }
        ensureTrack(index: index, title: titleFrom(detail) ?? "Track \(index + 1)")
        tracks[index].state = state
        tracks[index].detail = detail
    }

    private func lineTrackTitle(_ text: String) -> String? {
        if let firstQuote = text.firstIndex(of: "\""),
           let lastQuote = text[text.index(after: firstQuote)...].firstIndex(of: "\"") {
            let quoted = String(text[text.index(after: firstQuote)..<lastQuote])
            if !quoted.isEmpty { return quoted }
        }

        guard !text.contains("://"), let separator = text.firstIndex(of: ":") else { return nil }
        let candidate = String(text[..<separator])
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !candidate.isEmpty, !candidate.contains("://") else { return nil }
        return candidate
    }

    private func finalizeUnfinishedTracks() {
        for index in tracks.indices where tracks[index].state == .downloading || tracks[index].state == .waiting {
            tracks[index].state = .downloadFailed
            tracks[index].detail = "spotdl did not complete this song"
        }
    }

    private var trackSummary: String {
        let succeeded = tracks.filter { $0.state == .succeeded }.count
        let unavailable = tracks.filter { $0.state == .unavailable }.count
        let failed = tracks.filter { $0.state == .downloadFailed || $0.state == .conversionFailed }.count
        return "\(succeeded) succeeded, \(unavailable) not found, \(failed) failed."
    }

    private func titleFrom(_ text: String) -> String? {
        let keywords = ["failed to convert", "failed to download", "downloading", "searching for", "downloaded", "saved", "skipping", "skipped"]
        let lowercased = text.lowercased()
        guard let keyword = keywords.first(where: { lowercased.contains($0) }),
              let range = lowercased.range(of: keyword) else { return nil }
        var title = String(text[range.upperBound...])
        if let bracket = title.range(of: #"\s*\[\d+\s*/\s*\d+\]"#, options: .regularExpression) {
            title.removeSubrange(bracket)
        }
        title = title.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return title.isEmpty ? nil : title
    }

    private func update(title: String, icon: String, message: String, progress: Double) {
        statusTitle = title
        statusIcon = icon
        progressMessage = message
        self.progress = progress
    }

    private func finish(title: String, icon: String, message: String, error: String?) {
        isRunning = false
        task = nil
        statusTitle = title
        statusIcon = icon
        progressMessage = message
        errorMessage = error
        if error == nil { progress = 1 }
    }

    private var isValidURL: Bool {
        let value = spotifyURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.hasPrefix("https://open.spotify.com/playlist/") || value.hasPrefix("https://open.spotify.com/album/")
    }

    private var expandedDirectory: String {
        (outputDirectory.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
    }
}

extension DownloadViewModel {
    var testIsValidURL: Bool { isValidURL }
    var testExpandedDirectory: String { expandedDirectory }
    var testTrackSummary: String { trackSummary }

    func testExecuteCommand(executable: String, arguments: [String], environment: [String: String]) async throws -> String {
        try await executeCommand(executable: executable, arguments: arguments, environment: environment)
    }

    func testConsume(line: String) async {
        await consume(line: line)
    }

    func testSanitizeDirectoryName(_ value: String) -> String {
        sanitizeDirectoryName(value)
    }

    func testFinalizeUnfinishedTracks() {
        finalizeUnfinishedTracks()
    }

    func testLineTrackTitle(_ text: String) -> String? {
        lineTrackTitle(text)
    }

    func testTitleFrom(_ text: String) -> String? {
        titleFrom(text)
    }
}

private enum DownloadError: LocalizedError {
    case missingTool(String)
    case processFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingTool(let message), .processFailed(let message): message
        }
    }
}
