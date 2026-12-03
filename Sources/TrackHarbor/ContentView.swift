import SwiftUI
import AppKit
import SwiftTerm

struct ContentView: View {
    @ObservedObject var model: DownloadViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            header
            form
            terminal
            footer
        }
        .padding(32)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
        .onSubmit { model.startDownload() }
        .onChange(of: model.spotifyURL) { _ in
            model.resetForNewURL()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                if let iconURL = Bundle.main.url(forResource: "TrackHarbor", withExtension: "icns"),
                   let icon = NSImage(contentsOf: iconURL) {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                Text("TrackHarbor")
                    .font(.largeTitle.bold())
            }
            Text("Copy Spotify playlists to your music player")
                .foregroundStyle(.secondary)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Spotify playlist or album URL")
                    .font(.headline)
                HStack {
                    Button("Paste") {
                        model.pasteSpotifyURL()
                    }
                    .disabled(model.isRunning)
                    TextField("https://open.spotify.com/playlist/...", text: $model.spotifyURL)
                        .textFieldStyle(.roundedBorder)
                        .disabled(model.isRunning)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                Text("Download folder")
                    .font(.headline)
                HStack {
                    TextField("~/Music/TrackHarbor", text: $model.outputDirectory)
                        .textFieldStyle(.roundedBorder)
                        .disabled(model.isRunning)
                    Button("Choose…") { model.chooseOutputDirectory() }
                        .disabled(model.isRunning)
                }
            }

            Toggle("Organize into playlist or artist/album folders", isOn: $model.usePlaylistSubdirectory)
                .disabled(model.isRunning)

            VStack(alignment: .leading, spacing: 7) {
                Text("Audio providers (searched left to right)")
                    .font(.headline)
                HStack(spacing: 12) {
                    ForEach(AudioProvider.allCases) { provider in
                        Toggle(provider.title, isOn: Binding(
                            get: { model.selectedAudioProviders.contains(provider) },
                            set: { selected in
                                if selected {
                                    model.selectedAudioProviders.insert(provider)
                                } else {
                                    model.selectedAudioProviders.remove(provider)
                                }
                            }
                        ))
                        .toggleStyle(.checkbox)
                    }
                }
                .disabled(model.isRunning)
            }

            HStack {
                Button {
                    model.startDownload()
                } label: {
                    Label(model.isRunning ? "Downloading…" : "Download music", systemImage: model.isRunning ? "arrow.down.circle" : "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.isRunning)

                if model.canRetry {
                    Button {
                        model.startDownload()
                    } label: {
                        Label("Retry failed songs", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.large)
                }

                if model.isRunning {
                    Button("Cancel") { model.cancelDownload() }
                        .controlSize(.large)
                }
            }
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var footer: some View {
        Text("First launch sets up Python, spotdl, Deno, and FFmpeg automatically.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var terminal: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("spotDL progress").font(.headline)
            if let error = model.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            SpotdlTerminal(view: model.terminalView)
                .frame(minHeight: 180, maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
    }
}

struct SpotdlTerminal: NSViewRepresentable {
    let view: SwiftTerm.TerminalView

    func makeNSView(context: Context) -> SwiftTerm.TerminalView { view }
    func updateNSView(_ nsView: SwiftTerm.TerminalView, context: Context) {}
}
