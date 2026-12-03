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
        .onSubmit {
            if model.canDownload { model.startDownload() }
        }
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
        HStack(alignment: .top, spacing: 24) {
            downloadSteps
            settings
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var downloadSteps: some View {
        VStack(spacing: 4) {
            Button {
                model.pasteSpotifyURL()
            } label: {
                stepLabel(number: "1", title: "Paste URL", icon: "doc.on.clipboard")
            }
            .buttonStyle(.plain)
            .disabled(model.isRunning)

            Image(systemName: "arrow.down")
                .font(.headline)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Button {
                model.startDownload()
            } label: {
                stepLabel(number: "2", title: model.isRunning ? "Downloading…" : "Download", icon: "arrow.down.circle.fill")
                    .opacity(model.canDownload ? 1 : 0.4)
            }
            .buttonStyle(.plain)
            .disabled(!model.canDownload)
        }
        .opacity(model.isRunning ? 0.6 : 1)
    }

    private func stepLabel(number: String, title: String, icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 28))
            Text("\(number). \(title)")
                .font(.headline)
                .multilineTextAlignment(.center)
        }
        .frame(width: 112, height: 112)
        .foregroundStyle(.white)
        .background(SwiftUI.Color.accentColor, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Spotify playlist or album URL")
                    .font(.headline)
                TextField("https://open.spotify.com/playlist/...", text: $model.spotifyURL)
                    .textFieldStyle(.roundedBorder)
                    .disabled(model.isRunning)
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
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 12) {
                        ForEach(Array(AudioProvider.allCases.prefix(3))) { provider in
                            providerToggle(provider)
                        }
                    }
                    HStack(spacing: 12) {
                        ForEach(Array(AudioProvider.allCases.dropFirst(3))) { provider in
                            providerToggle(provider)
                        }
                    }
                }
                .disabled(model.isRunning)
            }

            HStack {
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
    }

    private func providerToggle(_ provider: AudioProvider) -> some View {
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

    private var footer: some View {
        Text("First launch sets up Python, spotdl, Deno, and FFmpeg automatically.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var terminal: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Setup and download progress").font(.headline)
            if let error = model.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            SpotdlTerminal(view: model.terminalView)
                .frame(minHeight: 180, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct SpotdlTerminal: NSViewRepresentable {
    let view: SwiftTerm.TerminalView

    func makeNSView(context: Context) -> SwiftTerm.TerminalView { view }
    func updateNSView(_ nsView: SwiftTerm.TerminalView, context: Context) {}
}
