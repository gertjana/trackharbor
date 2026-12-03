import Foundation
import Testing
@testable import TrackHarbor

@MainActor
struct DownloadViewModelTests {
    @Test(.timeLimit(.minutes(1))) func runtimeProgressAppearsInTerminalDuringSetup() async throws {
        let model = DownloadViewModel(ensureRuntime: { report in
            report("Checking FFmpeg…")
            try await Task.sleep(nanoseconds: 300_000_000)
            report("FFmpeg is already installed.")
            throw NSError(domain: "test", code: 1)
        })
        model.terminalView.getTerminal().resize(cols: 100, rows: 24)
        model.spotifyURL = "https://open.spotify.com/playlist/example"
        model.startDownload()
        try await Task.sleep(nanoseconds: 100_000_000)

        #expect(model.progressMessage == "Checking FFmpeg…")
        let terminal = model.terminalView.getTerminal()
        let visibleText = (0..<terminal.rows).compactMap { terminal.getLine(row: $0)?.translateToString() }.joined()
        #expect(visibleText.contains("Checking FFmpeg"))
        while model.isRunning {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let finishedText = (0..<terminal.rows).compactMap { terminal.getLine(row: $0)?.translateToString() }.joined()
        #expect(finishedText.contains("FFmpeg is already installed."))
    }

    @Test func audioProvidersDefaultToYouTubeMusic() {
        #expect(DownloadViewModel().selectedAudioProviders == [.youtubeMusic])
    }

    @Test func startDownloadRequiresAnAudioProvider() {
        let model = DownloadViewModel()
        model.spotifyURL = "https://open.spotify.com/playlist/example"
        model.selectedAudioProviders = []

        model.startDownload()

        #expect(!model.isRunning)
        #expect(model.errorMessage == "Select at least one audio provider.")
    }

    @Test func startDownloadRejectsInvalidURL() {
        let model = DownloadViewModel()

        model.spotifyURL = "https://example.com/playlist/123"
        model.startDownload()

        #expect(model.statusTitle == "Check the playlist URL")
        #expect(model.statusIcon == "exclamationmark.triangle")
        #expect(model.errorMessage == "Paste a Spotify playlist or album URL beginning with https://open.spotify.com/.")
        #expect(model.isRunning == false)
    }

    @Test func startDownloadRejectsEmptyDirectory() {
        let model = DownloadViewModel()

        model.spotifyURL = "https://open.spotify.com/playlist/123"
        model.outputDirectory = "   "
        model.startDownload()

        #expect(model.statusTitle == "Choose a download folder")
        #expect(model.errorMessage == "The download folder cannot be empty.")
        #expect(model.isRunning == false)
    }

    @Test func resetForNewURLRestoresIdleState() async {
        let model = DownloadViewModel()

        await model.testConsume(line: "[1/2] Failed to download Song")
        model.startDownload()
        model.resetForNewURL()

        #expect(model.tracks.isEmpty)
        #expect(model.progress == 0)
        #expect(model.progressMessage == "Ready to download.")
        #expect(model.statusTitle == "Ready")
        #expect(model.statusIcon == "checkmark.circle")
        #expect(model.errorMessage == nil)
    }

    @Test func expandedDirectoryTrimsAndExpandsTilde() {
        let model = DownloadViewModel()

        model.outputDirectory = " ~/Music/Test Folder  "

        #expect(model.testExpandedDirectory == (NSHomeDirectory() as NSString).appendingPathComponent("Music/Test Folder"))
    }

    @Test func validURLAcceptsPlaylistAndAlbumOnly() {
        let model = DownloadViewModel()

        model.spotifyURL = "https://open.spotify.com/playlist/abc"
        #expect(model.testIsValidURL)

        model.spotifyURL = "https://open.spotify.com/album/abc"
        #expect(model.testIsValidURL)

        model.spotifyURL = "https://open.spotify.com/track/abc"
        #expect(model.testIsValidURL == false)
    }

    @Test func folderOrganizationIsEnabledByDefault() {
        #expect(DownloadViewModel().usePlaylistSubdirectory)
    }

    @Test func consumeParsesProgressAndDownloadingState() async {
        let model = DownloadViewModel()

        await model.testConsume(line: "[1/3] Downloading Artist - Song")

        #expect(model.tracks.count == 1)
        #expect(model.tracks[0].title == "Artist - Song")
        #expect(model.tracks[0].state == .downloading)
        #expect(model.progress == 1.0 / 3.0)
        #expect(model.progressMessage == "[1/3] Downloading Artist - Song")
    }

    @Test func consumeParsesUnbracketedProgress() async {
        let model = DownloadViewModel()
        await model.testConsume(line: "2/3 Downloading Second Song")
        #expect(model.tracks.count == 2)
        #expect(model.tracks[1].state == .downloading)
        #expect(model.progress == 2.0 / 3.0)
    }

    @Test func consumeMarksSucceededForSavedLine() async {
        let model = DownloadViewModel()

        await model.testConsume(line: "[1/2] Downloading Artist - Song")
        await model.testConsume(line: "Saved Artist - Song")

        #expect(model.tracks[0].state == .succeeded)
        #expect(model.tracks[0].detail == "Saved Artist - Song")
    }

    @Test func consumeMarksUnavailableForNoResultsLine() async {
        let model = DownloadViewModel()

        await model.testConsume(line: "[1/1] Searching for Artist - Missing Song")
        await model.testConsume(line: "No results found for \"Artist - Missing Song\"")

        #expect(model.tracks[0].state == .unavailable)
        #expect(model.tracks[0].detail.contains("No results"))
    }

    @Test func consumeMarksDownloadFailure() async {
        let model = DownloadViewModel()

        await model.testConsume(line: "[1/1] Downloading Artist - Song")
        await model.testConsume(line: "Failed to download Artist - Song")

        #expect(model.tracks[0].state == .downloadFailed)
    }

    @Test func consumeMarksConversionFailure() async {
        let model = DownloadViewModel()

        await model.testConsume(line: "[1/1] Downloading Artist - Song")
        await model.testConsume(line: "Failed to convert Artist - Song")

        #expect(model.tracks[0].state == .conversionFailed)
    }

    @Test func consumeMatchesQuotedTrackTitle() async {
        let model = DownloadViewModel()

        await model.testConsume(line: "[1/2] Downloading Artist - Song")
        await model.testConsume(line: "[2/2] Downloading Another Song")
        await model.testConsume(line: "No results found for \"Artist - Song\"")

        #expect(model.tracks[0].state == .unavailable)
        #expect(model.tracks[1].state == .downloading)
    }

    @Test func finalizeUnfinishedTracksMarksWaitingAndDownloadingFailed() async {
        let model = DownloadViewModel()

        await model.testConsume(line: "[3/3] Downloading C")
        await model.testConsume(line: "Saved C")
        await model.testConsume(line: "[1/3] Downloading A")
        model.testFinalizeUnfinishedTracks()

        #expect(model.tracks[0].state == .downloadFailed)
        #expect(model.tracks[1].state == .downloadFailed)
        #expect(model.tracks[2].state == .succeeded)
    }

    @Test func trackSummaryCountsSucceededUnavailableAndFailed() async {
        let model = DownloadViewModel()

        await model.testConsume(line: "[1/5] Saved A")
        await model.testConsume(line: "[2/5] Saved B")
        await model.testConsume(line: "[3/5] No results found")
        await model.testConsume(line: "[4/5] Failed to download D")
        await model.testConsume(line: "[5/5] Failed to convert E")

        #expect(model.testTrackSummary == "2 succeeded, 1 not found, 2 failed.")
    }

    @Test func canRetryRequiresFailedTrackAndNotRunning() async {
        let model = DownloadViewModel()

        await model.testConsume(line: "[1/2] Saved A")
        #expect(model.canRetry == false)

        await model.testConsume(line: "[2/2] Failed to download B")
        #expect(model.canRetry)
    }

    @Test func cancelDownloadRestoresCancelledState() {
        let model = DownloadViewModel()

        model.cancelDownload()

        #expect(model.isRunning == false)
        #expect(model.statusTitle == "Cancelled")
        #expect(model.statusIcon == "xmark.circle")
        #expect(model.progressMessage == "The download was cancelled.")
        #expect(model.errorMessage == nil)
        #expect(model.progress == 1)
    }

    @Test func sanitizeDirectoryNameReplacesInvalidCharactersAndTrimsDots() {
        let model = DownloadViewModel()

        let value = model.testSanitizeDirectoryName(" ../AC/DC: Greatest Hits?*<>")

        #expect(value == "-AC-DC- Greatest Hits----")
    }

    @Test func sanitizeDirectoryNameIsLimitedTo80Characters() {
        let model = DownloadViewModel()

        let value = model.testSanitizeDirectoryName(String(repeating: "a", count: 100))

        #expect(value.count == 80)
    }

    @Test func albumMetadataUsesAlbumArtistInsteadOfTrackArtist() throws {
        let data = Data(#"[{"name":"Song","artist":"Guest Singer","album_artist":"Album Artist","album_name":"Album Title"}]"#.utf8)
        let extracted = try #require(ExtractedTracks(data: data))
        let directory = try DownloadViewModel().albumDirectory(
            baseDirectory: "/Music", artist: extracted.albumArtist, title: extracted.albumTitle
        )
        #expect(extracted.tracks.map(\.title) == ["Guest Singer - Song"])
        #expect(directory == "/Music/Album Artist/Album Title")
    }

    @Test func albumFolderComponentsAreSanitizedSeparately() throws {
        let directory = try DownloadViewModel().albumDirectory(
            baseDirectory: "/Music", artist: " ../AC/DC ", title: " .Best: Hits? "
        )
        #expect(directory == "/Music/-AC-DC/Best- Hits-")
    }

    @Test func albumFolderRequiresUsableArtistAndTitle() {
        let model = DownloadViewModel()
        #expect(throws: (any Error).self) {
            try model.albumDirectory(baseDirectory: "/Music", artist: nil, title: "Album")
        }
        #expect(throws: (any Error).self) {
            try model.albumDirectory(baseDirectory: "/Music", artist: "Artist", title: " ... ")
        }
    }

    @Test func albumMetadataSkipsIncompleteRecords() throws {
        let data = Data(#"[{"name":"First","album_artist":"","album_name":"Album"},{"name":"Second","album_artist":"Artist","album_name":"Album"}]"#.utf8)
        let extracted = try #require(ExtractedTracks(data: data))
        #expect(extracted.tracks.count == 2)
        #expect(extracted.albumArtist == "Artist")
        #expect(extracted.albumTitle == "Album")
    }

    @Test(.timeLimit(.minutes(1))) func commandDrainsLargeOutputWhileRunning() async throws {
        let output = try await DownloadViewModel().testExecuteCommand(
            executable: "/bin/dd",
            arguments: ["if=/dev/zero", "bs=1024", "count=256"],
            environment: ProcessInfo.processInfo.environment
        )
        #expect(output.utf8.count >= 256 * 1024)
    }

    @Test(.timeLimit(.minutes(1))) func failedDownloadRunsOnceAndCanBeRetriedManually() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scriptURL = root.appendingPathComponent("spotdl")
        let script = #"""
        #!/bin/sh
        TEST_LOG="$TEST_ROOT/calls"
        TEST_MARKER="$TEST_ROOT/marker"
        if [ "$1" = save ]; then
          printf 'save\n' >> "$TEST_LOG"
          printf 'Extracting café\n'
          printf '%s' '[{"name":"Song","artist":"Artist","album_artist":"Artist","album_name":"Album"}]' > "$4"
        else
          [ -t 1 ] && [ -t 2 ] || exit 3
          printf 'download %s\n' "$2" >> "$TEST_LOG"
          [ -f "$2" ] || exit 2
          case " $* " in *' --overwrite skip '*) ;; *) exit 4 ;; esac
          if [ ! -f "$TEST_MARKER" ]; then
            touch "$TEST_MARKER"
            printf 'Failed to download Artist - Song\n'
            exit 1
          fi
          printf 'Saved Artist - Song\n'
        fi
        """#.replacingOccurrences(of: "$TEST_ROOT", with: root.path)
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        let model = DownloadViewModel(ensureRuntime: {
            RuntimeTools(spotdl: scriptURL.path, deno: "", ffmpeg: "/usr/bin/true", searchPaths: [])
        })
        model.outputDirectory = root.appendingPathComponent("output").path
        #expect(!model.canDownload)
        model.spotifyURL = "https://open.spotify.com/album/example"
        #expect(model.canDownload)
        model.usePlaylistSubdirectory = true
        model.startDownload()
        #expect(!model.canDownload)
        while model.isRunning {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(model.statusTitle == "Download finished with errors")
        #expect(model.canRetry)
        #expect(model.canDownload)
        let firstCalls = try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        #expect(firstCalls.count == 2)
        #expect(firstCalls.first == "save")
        let first = try #require(firstCalls.last)
        #expect(first.hasSuffix(".spotdl"))
        #expect(!FileManager.default.fileExists(atPath: String(first.dropFirst("download ".count))))

        model.startDownload()
        while model.isRunning {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(model.statusTitle == "Download complete")
        #expect(!model.canDownload)
        model.spotifyURL = "https://open.spotify.com/album/another"
        #expect(model.canDownload)
        model.spotifyURL = "https://open.spotify.com/album/example"
        #expect(!model.canDownload)
        let calls = try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        #expect(calls.count == 4)
        #expect(calls[2] == "save")
        #expect(calls[3].hasPrefix("download "))
        #expect(calls[3].hasSuffix(".spotdl"))
    }

    @Test(.timeLimit(.minutes(1))) func extractionShowsCountBeforeMetadataIsReady() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scriptURL = root.appendingPathComponent("spotdl")
        let script = #"""
        #!/bin/sh
        if [ "$1" = save ]; then
          printf '\033[32mFound 123 songs in Example (Playlist)\033[0m\n'
          sleep 1
          printf '%s' '[{"name":"Song","artist":"Artist","album_artist":"Artist","album_name":"Album"}]' > "$4"
        else
          printf 'Saved Artist - Song\n'
        fi
        """#
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        let model = DownloadViewModel(ensureRuntime: {
            RuntimeTools(spotdl: scriptURL.path, deno: "", ffmpeg: "/usr/bin/true", searchPaths: [])
        })
        model.spotifyURL = "https://open.spotify.com/album/example"
        model.usePlaylistSubdirectory = true
        model.outputDirectory = root.appendingPathComponent("output").path
        model.startDownload()
        for _ in 0..<100 where model.isRunning && !model.progressMessage.contains("123 songs") {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(model.isRunning)
        #expect(model.statusTitle == "Reading album")
        #expect(model.progressMessage == "Found 123 songs. Extracting song details from Spotify…")
        #expect(model.tracks.isEmpty)
        while model.isRunning {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(model.statusTitle == "Download complete")
    }

    @Test(.timeLimit(.minutes(1))) func spotdlErrorsAreReportedWithoutRetryingEvenWithZeroExitStatus() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scriptURL = root.appendingPathComponent("spotdl")
        let script = #"""
        #!/bin/sh
        printf 'call\n' >> "$TEST_ROOT/calls"
        if [ "$1" = save ]; then
          printf '%s' '[{"name":"Song","artist":"Artist"}]' > "$4"
        else
          while [ "$#" -gt 0 ]; do
            if [ "$1" = --save-errors ]; then printf 'Could not download song\n' > "$2"; break; fi
            shift
          done
        fi
        """#.replacingOccurrences(of: "$TEST_ROOT", with: root.path)
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        let model = DownloadViewModel(ensureRuntime: {
            RuntimeTools(spotdl: scriptURL.path, deno: "", ffmpeg: "/usr/bin/true", searchPaths: [])
        })
        model.spotifyURL = "https://open.spotify.com/playlist/example"
        model.usePlaylistSubdirectory = false
        model.outputDirectory = root.appendingPathComponent("output").path
        model.startDownload()
        while model.isRunning {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(model.statusTitle == "Download finished with errors")
        #expect(model.errorMessage?.contains("Could not download song") == true)
        #expect(model.canRetry)
        let calls = try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
        #expect(calls == "call\n")
    }

    @Test(.timeLimit(.minutes(1))) func playlistStartsDownloadDirectlyInTerminal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scriptURL = root.appendingPathComponent("spotdl")
        let script = #"""
        #!/bin/sh
        [ "$1" = download ] || exit 4
        [ -t 1 ] && [ -t 2 ] || exit 5
        printf '%s\n' "$2" > "$TEST_ROOT/query"
        printf '%s\n' "$@" > "$TEST_ROOT/args"
        printf 'Total 0/1989 complete\n'
        """#.replacingOccurrences(of: "$TEST_ROOT", with: root.path)
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        let model = DownloadViewModel(ensureRuntime: {
            RuntimeTools(spotdl: scriptURL.path, deno: "", ffmpeg: "/usr/bin/true", searchPaths: [])
        })
        model.spotifyURL = "https://open.spotify.com/playlist/example"
        model.usePlaylistSubdirectory = false
        model.outputDirectory = root.appendingPathComponent("output").path
        model.startDownload()
        while model.isRunning {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(model.statusTitle == "Download complete")
        #expect(try String(contentsOf: root.appendingPathComponent("query"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == model.spotifyURL)
        let arguments = try String(contentsOf: root.appendingPathComponent("args"), encoding: .utf8)
        #expect(arguments.contains("--audio\nyoutube-music\n--output\n"))

        model.selectedAudioProviders = [.bandcamp, .youtube, .youtubeMusic, .soundcloud, .piped]
        model.startDownload()
        while model.isRunning {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(model.statusTitle == "Download complete")
        let multipleArguments = try String(contentsOf: root.appendingPathComponent("args"), encoding: .utf8)
        #expect(multipleArguments.contains("--audio\nyoutube-music\nyoutube\nsoundcloud\nbandcamp\npiped\n--output\n"))
    }

    @Test(.timeLimit(.minutes(1))) func terminalResizeUpdatesRunningProcessDimensions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scriptURL = root.appendingPathComponent("spotdl")
        let script = #"""
        #!/bin/sh
        stty size < /dev/stdout > "$TEST_ROOT/initial"
        while [ ! -f "$TEST_ROOT/continue" ]; do sleep 0.02; done
        stty size < /dev/stdout > "$TEST_ROOT/resized"
        """#.replacingOccurrences(of: "$TEST_ROOT", with: root.path)
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        let model = DownloadViewModel(ensureRuntime: {
            RuntimeTools(spotdl: scriptURL.path, deno: "", ffmpeg: "/usr/bin/true", searchPaths: [])
        })
        model.spotifyURL = "https://open.spotify.com/playlist/example"
        model.usePlaylistSubdirectory = false
        model.outputDirectory = root.appendingPathComponent("output").path
        model.startDownload()
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: root.appendingPathComponent("initial").path) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("initial").path))
        model.sizeChanged(source: model.terminalView, newCols: 84, newRows: 18)
        try Data().write(to: root.appendingPathComponent("continue"))
        while model.isRunning {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(model.statusTitle == "Download complete")
        let resized = try String(contentsOf: root.appendingPathComponent("resized"), encoding: .utf8)
        #expect(resized.trimmingCharacters(in: .whitespacesAndNewlines) == "18 84")
    }

    @Test func lineTrackTitlePrefersQuotedValue() {
        let model = DownloadViewModel()

        #expect(model.testLineTrackTitle("No results found for \"Artist - Song\"") == "Artist - Song")
    }

    @Test func lineTrackTitleFallsBackToPrefixBeforeColon() {
        let model = DownloadViewModel()

        #expect(model.testLineTrackTitle("Artist - Song: failed to download") == "Artist - Song")
        #expect(model.testLineTrackTitle("https://example.com: failed") == nil)
    }

    @Test func titleFromExtractsTitleAndStripsProgressSuffix() {
        let model = DownloadViewModel()

        #expect(model.testTitleFrom("Downloading Artist - Song [1/3]") == "Artist - Song")
        #expect(model.testTitleFrom("Saved Artist - Song") == "Artist - Song")
        #expect(model.testTitleFrom("Completely unrelated log line") == nil)
    }
}
