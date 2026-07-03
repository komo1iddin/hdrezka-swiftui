#if os(macOS)
import AVFoundation
import Defaults
import Kingfisher
#if os(macOS)
import Sparkle
#endif
import SwiftData
import SwiftUI

struct SettingsView: View {
    #if os(macOS)
    private let updater: SPUUpdater

    init(updater: SPUUpdater) {
        self.updater = updater
    }
    #else
    init() {}
    #endif

    var body: some View {
        TabView {
            GeneralSettingsTab()
                .tabItem {
                    Label("key.settings.tab.general", systemImage: "gearshape")
                }

            PlaybackSettingsTab()
                .tabItem {
                    Label("key.settings.tab.playback", systemImage: "play.rectangle")
                }

            DownloadsSettingsTab()
                .tabItem {
                    Label("key.settings.tab.downloads", systemImage: "arrow.down.circle")
                }

            StorageSettingsTab()
                .tabItem {
                    Label("key.settings.tab.storage", systemImage: "internaldrive")
                }

            #if os(macOS)
            UpdatesSettingsTab(updater: updater)
                .tabItem {
                    Label("key.settings.tab.updates", systemImage: "arrow.triangle.2.circlepath")
                }
            #endif
        }
    }
}

private extension View {
    func settingsTabFrame() -> some View {
        frame(width: 520)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - General

private struct GeneralSettingsTab: View {
    @Default(.mirror) private var mirror
    @Default(.theme) private var theme
    @Default(.snow) private var snow
    @Default(.forceSnow) private var forceSnow

    @Environment(CookiesManager.self) private var cookiesManager

    @State private var host: String = ""
    @State private var hostValid: Bool?

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    HStack(spacing: 6) {
                        Group {
                            if let currentHost = mirror.host() {
                                TextField("", text: $host, prompt: Text(currentHost))
                            } else {
                                TextField("", text: $host)
                            }
                        }
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .frame(minWidth: 200)

                        if hostValid == true {
                            Button("key.settings.apply", action: applyMirror)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                        }

                        if !_mirror.isDefaultValue {
                            Button {
                                cookiesManager.setMirror(_mirror.defaultValue)
                                hostValid = nil
                                host = ""
                            } label: {
                                Image(systemName: "gobackward")
                            }
                            .buttonStyle(.borderless)
                            .help("key.settings.reset")
                        }
                    }
                } label: {
                    Text("key.mirror")
                }
            } header: {
                Text("key.settings.section.mirror")
            } footer: {
                Text("key.settings.mirror.footer")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("key.settings.section.appearance") {
                Picker("key.theme", selection: $theme) {
                    ForEach(Theme.allCases) { theme in
                        Text(theme.localizedKey).tag(theme)
                    }
                }
            }

            Section {
                Toggle("key.snow", isOn: $snow)

                let weekOfYear = Calendar.current.component(.weekOfYear, from: .now)
                if snow, weekOfYear > 2, weekOfYear < 51 {
                    Toggle("key.forceSnow", isOn: $forceSnow)
                }
            } header: {
                Text("key.settings.section.seasonal")
            } footer: {
                Text("key.settings.seasonal.footer")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped).settingsTabFrame()
        .task(id: host) {
            hostValid = nil
            guard !host.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut) {
                hostValid = host.isValidHost && host != mirror.host()
            }
        }
        .onChange(of: mirror) {
            host = ""
        }
    }

    private func applyMirror() {
        var urlComponents = URLComponents()
        urlComponents.scheme = "https"
        urlComponents.host = host
        urlComponents.path = "/"
        if let newMirror = urlComponents.url {
            cookiesManager.setMirror(newMirror)
        }
        withAnimation(.easeInOut) { hostValid = nil }
    }
}

// MARK: - Playback

private struct PlaybackSettingsTab: View {
    @Default(.playerFullscreen) private var playerFullscreen
    @Default(.hideMainWindow) private var hideMainWindow
    @Default(.defaultQuality) private var defaultQuality
    @Default(.spatialAudio) private var spatialAudio

    var body: some View {
        Form {
            Section("key.settings.section.window") {
                Toggle("key.playerFullscreen", isOn: $playerFullscreen)
                Toggle("key.hideMainWindow", isOn: $hideMainWindow)
            }

            Section("key.settings.section.quality") {
                Picker("key.defaultQuality", selection: $defaultQuality) {
                    ForEach(DefaultQuality.allCases) { quality in
                        Text(quality.localizedKey).tag(quality)
                    }
                }

                Picker("key.spatialAudio", selection: $spatialAudio) {
                    ForEach(SpatialAudio.allCases) { format in
                        Text(format.localizedKey).tag(format)
                    }
                }
            }
        }
        .formStyle(.grouped).settingsTabFrame()
    }
}

// MARK: - Downloads

private struct DownloadsSettingsTab: View {
    @Default(.maxConcurrentDownloads) private var maxConcurrentDownloads
    @Environment(Downloader.self) private var downloader

    var body: some View {
        Form {
            Section("key.settings.section.limits") {
                LabeledContent {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding {
                                Double(maxConcurrentDownloads)
                            } set: { value in
                                maxConcurrentDownloads = Int(value)
                            },
                            in: 1 ... 10,
                            step: 1,
                        ) {
                            Text("key.maxConcurrentDownloads-\(maxConcurrentDownloads)")
                        } minimumValueLabel: {
                            Text(verbatim: "1")
                        } maximumValueLabel: {
                            Text(verbatim: "10")
                        } onEditingChanged: { isEditing in
                            if !isEditing {
                                downloader.maxConcurrentDownloadsChange()
                            }
                        }
                        .labelsHidden()
                        .frame(minWidth: 220)

                        Text(verbatim: "\(maxConcurrentDownloads)")
                            .monospacedDigit()
                            .contentTransition(.numericText(value: Double(maxConcurrentDownloads)))
                            .animation(.easeInOut, value: maxConcurrentDownloads)
                            .frame(minWidth: 24, alignment: .trailing)
                    }
                } label: {
                    Text("key.maxConcurrentDownloads-\(maxConcurrentDownloads)")
                }
            }
        }
        .formStyle(.grouped).settingsTabFrame()
    }
}

// MARK: - Storage

private struct StorageSettingsTab: View {
    @Default(.cache) private var cache
    @Default(.isLoggedIn) private var isLoggedIn

    @Environment(\.modelContext) private var modelContext

    @Query(animation: .easeInOut) private var playerPositions: [PlayerPosition]
    @Query(animation: .easeInOut) private var selectPositions: [SelectPosition]

    var body: some View {
        Form {
            Section("key.settings.section.cache") {
                Picker("key.cache", selection: $cache) {
                    ForEach(Cache.allCases) { cache in
                        Text(cache.localizedKey).tag(cache)
                    }
                }
                .onChange(of: cache) { applyCache(cache) }
            }

            Section("key.settings.section.watchHistory") {
                LabeledContent {
                    Button(role: .destructive) {
                        for position in playerPositions {
                            modelContext.delete(position)
                        }
                    } label: {
                        Text("key.settings.clear")
                    }
                    .disabled(playerPositions.isEmpty)
                } label: {
                    Text("key.playerPositions-\(playerPositions.count)")
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(playerPositions.count)))
                }

                if !isLoggedIn {
                    LabeledContent {
                        Button(role: .destructive) {
                            for position in selectPositions {
                                modelContext.delete(position)
                            }
                        } label: {
                            Text("key.settings.clear")
                        }
                        .disabled(selectPositions.isEmpty)
                    } label: {
                        Text("key.selectPositions-\(selectPositions.count)")
                            .monospacedDigit()
                            .contentTransition(.numericText(value: Double(selectPositions.count)))
                    }
                }
            }
        }
        .formStyle(.grouped).settingsTabFrame()
    }

    private func applyCache(_ cache: Cache) {
        switch cache {
        case .off:
            ImageCache.default.clearCache()
            ImageCache.default.memoryStorage.config.expiration = .expired
            ImageCache.default.diskStorage.config.expiration = .expired
        case .memory:
            ImageCache.default.clearDiskCache()
            ImageCache.default.memoryStorage.config.expiration = .seconds(300)
            ImageCache.default.diskStorage.config.expiration = .expired
        case .disk:
            ImageCache.default.clearMemoryCache()
            ImageCache.default.memoryStorage.config.expiration = .expired
            ImageCache.default.diskStorage.config.expiration = .days(7)
        case .all:
            ImageCache.default.memoryStorage.config.expiration = .seconds(300)
            ImageCache.default.diskStorage.config.expiration = .days(7)
        }
    }
}

// MARK: - Updates

#if os(macOS)
private struct UpdatesSettingsTab: View {
    private let updater: SPUUpdater

    @State private var automaticallyChecksForUpdates: Bool
    @State private var automaticallyDownloadsUpdates: Bool
    @State private var updateCheckInterval: TimeInterval

    init(updater: SPUUpdater) {
        self.updater = updater
        automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        automaticallyDownloadsUpdates = updater.automaticallyDownloadsUpdates
        updateCheckInterval = updater.updateCheckInterval
    }

    var body: some View {
        Form {
            Section("key.settings.section.checking") {
                Toggle("key.autoCheckUpdates", isOn: $automaticallyChecksForUpdates)
                    .onChange(of: automaticallyChecksForUpdates) {
                        updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
                    }

                Toggle("key.autoDownloadUpdates", isOn: $automaticallyDownloadsUpdates)
                    .disabled(!automaticallyChecksForUpdates)
                    .onChange(of: automaticallyDownloadsUpdates) {
                        updater.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates
                    }

                Picker("key.updateCheckInterval", selection: $updateCheckInterval) {
                    ForEach(UpdateInterval.allCases) { interval in
                        Text(interval.localizedKey).tag(TimeInterval(interval.rawValue))
                    }
                }
                .disabled(!automaticallyChecksForUpdates)
                .onChange(of: updateCheckInterval) {
                    updater.updateCheckInterval = updateCheckInterval
                }
            }
        }
        .formStyle(.grouped).settingsTabFrame()
    }
}
#endif

#endif
