import Combine
import Defaults
import FactoryKit
import FirebaseAnalytics
import FirebaseCore
import FirebaseCrashlytics
import Kingfisher
#if os(macOS)
import Sparkle
#endif
import SwiftData
import SwiftUI
import UserNotifications

private func configureFirebaseIfAvailable() {
    if Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist") != nil,
       let appID = Bundle.main.object(forInfoDictionaryKey: "GOOGLE_APP_ID") as? String ?? readGoogleAppID(),
       !appID.hasPrefix("1:000000000000")
    {
        FirebaseApp.configure()
        Crashlytics.crashlytics().setUserID(Const.deviceUUID)
        Analytics.setUserID(Const.deviceUUID)

        #if DEBUG
            Crashlytics.crashlytics().setCrashlyticsCollectionEnabled(false)
            FirebaseConfiguration.shared.setLoggerLevel(.min)
            Analytics.setAnalyticsCollectionEnabled(false)
        #endif
    }
}

private func readGoogleAppID() -> String? {
    guard let url = Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist"),
          let data = try? Data(contentsOf: url),
          let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    else { return nil }
    return dict["GOOGLE_APP_ID"] as? String
}

#if os(macOS)
class AppDelegate: NSObject, NSApplicationDelegate {
    let updateNotificationIdentifier = "UpdateCheck".base64Decoded
    var updaterController: SPUStandardUpdaterController!

    override init() {
        super.init()
        updaterController = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
    }

    func applicationDidFinishLaunching(_: Notification) {
        UNUserNotificationCenter.current().delegate = self
        UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])
        configureFirebaseIfAvailable()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        Downloader.shared.downloads.isEmpty
    }

    func applicationWillTerminate(_: Notification) {
        if !Downloader.shared.downloads.isEmpty {
            let notificationCenter = UNUserNotificationCenter.current()

            notificationCenter.getPendingNotificationRequests { requests in
                notificationCenter.removePendingNotificationRequests(withIdentifiers: requests.filter { $0.content.categoryIdentifier == "cancel" }.map(\.identifier))
            }

            notificationCenter.getDeliveredNotifications { notifications in
                notificationCenter.removeDeliveredNotifications(withIdentifiers: notifications.filter { $0.request.content.categoryIdentifier == "cancel" }.map(\.request.identifier))
            }
        }

        Downloader.shared.terminate()
    }
}
#else
import UIKit

class AppDelegate: NSObject, UIApplicationDelegate {
    let updateNotificationIdentifier = "UpdateCheck".base64Decoded

    func application(_: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        configureFirebaseIfAvailable()
        return true
    }

    /// Wire the system-provided completion handler to our background URLSession
    /// so iOS can finalize background downloads and put us back to sleep.
    func application(_: UIApplication, handleEventsForBackgroundURLSession _: String, completionHandler: @escaping () -> Void) {
        IOSDownloader.shared.backgroundCompletionHandler = completionHandler
    }
}
#endif

extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.list, .banner, .sound, .badge])
    }

    func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        #if os(macOS)
        if response.notification.request.identifier == updateNotificationIdentifier,
           response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            updaterController.checkForUpdates(nil)
            completionHandler()
            return
        }
        #endif

        let userInfo = response.notification.request.content.userInfo

        switch response.actionIdentifier {
        case "cancel":
            if let gid = userInfo["gid"] as? String {
                Downloader.shared.remove(gid)
            }
        case "open":
            #if os(macOS)
            if let url = userInfo["url"] as? String, let fileUrl = URL(string: url), fileUrl.isFileURL {
                NSWorkspace.shared.activateFileViewerSelecting([fileUrl])
            }
            #endif
        case "retry":
            if let retryData = userInfo["data"] as? Data, let data = try? JSONDecoder().decode(DownloadData.self, from: retryData) {
                Downloader.shared.download(data)
            }
        case "need_premium":
            #if os(macOS)
            NSWorkspace.shared.open((!Defaults.Keys.mirror.isDefaultValue ? Defaults[.mirror] : Const.redirectMirror).appending(path: "payments", directoryHint: .notDirectory))
            #else
            UIApplication.shared.open((!Defaults.Keys.mirror.isDefaultValue ? Defaults[.mirror] : Const.redirectMirror).appending(path: "payments", directoryHint: .notDirectory))
            #endif
        default:
            break
        }

        completionHandler()
    }
}

#if os(macOS)
extension AppDelegate: SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    func updater(_: SPUUpdater, willScheduleUpdateCheckAfterDelay _: TimeInterval) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.badge, .alert, .sound]) { _, _ in }
    }

    var supportsGentleScheduledUpdateReminders: Bool {
        true
    }

    func standardUserDriverWillHandleShowingUpdate(_: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !state.userInitiated {
            NSApp.dockTile.badgeLabel = "1"

            let content = UNMutableNotificationContent()
            content.title = String(localized: "key.update")
            content.body = String(localized: "key.update.description-\(update.displayVersionString)")

            let request = UNNotificationRequest(identifier: updateNotificationIdentifier, content: content, trigger: nil)

            UNUserNotificationCenter.current().add(request)
        }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate _: SUAppcastItem) {
        NSApp.dockTile.badgeLabel = ""

        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [updateNotificationIdentifier])
    }
}
#endif

@main
struct HDrezkaApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #else
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #endif
    @State private var appState: AppState = .shared
    @State private var downloader: Downloader = .shared
    @State private var cookiesManager: CookiesManager = .shared
    @Environment(\.openWindow) private var openWindow

    @Default(.theme) private var theme
    @Default(.isFirstLaunch) private var isFirstLaunch
    @Default(.mirror) private var mirror

    @Injected(\.modelContainer) private var modelContainer

    init() {
        switch Defaults[.cache] {
        case .off:
            ImageCache.default.memoryStorage.config.expiration = .expired
            ImageCache.default.diskStorage.config.expiration = .expired
        case .memory:
            ImageCache.default.diskStorage.config.expiration = .expired
        case .disk:
            ImageCache.default.memoryStorage.config.expiration = .expired
        case .all:
            break
        }
    }

    var body: some Scene {
        #if os(macOS)
        WindowGroup {
            ContentView()
                .environment(appState)
                .environment(downloader)
                .environment(cookiesManager)
                .background(WindowAccessor(window: $appState.window))
                .preferredColorScheme(theme.scheme)
                .task(id: theme) {
                    NSApp.appearance = theme.nsAppearance
                }
        }
        .modelContainer(modelContainer)
        .windowResizability(.contentMinSize)
        .defaultPosition(.center)
        .commands(content: customCommands)
        .commands(content: removed)

        WindowGroup("key.player", id: "player", for: PlayerData.self) { $data in
            if let data {
                PlayerView(data: data)
                    .environment(appState)
                    .analyticsScreen(name: "player", class: "PlayerView")
            }
        }
        .modelContainer(modelContainer)
        .defaultPosition(.center)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .commands(content: customCommands)
        .commands(content: removed)

        WindowGroup("key.imageViewer", id: "imageViewer", for: URL.self) { $url in
            if let url {
                ImageView(url: url)
                    .preferredColorScheme(theme.scheme)
                    .analyticsScreen(name: "image", class: "ImageView")
            }
        }
        .defaultPosition(.center)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .commands(content: customCommands)
        .commands(content: removed)

        WindowGroup("key.licenses", id: "licenses") {
            LicensesView()
                .preferredColorScheme(theme.scheme)
                .analyticsScreen(name: "licenses", class: "LicensesView")
        }
        .defaultPosition(.center)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .commands(content: customCommands)
        .commands(content: removed)

        Settings {
            #if os(macOS)
            SettingsView(updater: delegate.updaterController.updater)
                .environment(downloader)
                .environment(cookiesManager)
                .preferredColorScheme(theme.scheme)
                .analyticsScreen(name: "settings", class: "SettingsView")
            #else
            SettingsView()
                .environment(downloader)
                .environment(cookiesManager)
                .preferredColorScheme(theme.scheme)
                .analyticsScreen(name: "settings", class: "SettingsView")
            #endif
        }
        .modelContainer(modelContainer)
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .restorationBehavior(.disabled)
        .commands(content: customCommands)
        .commands(content: removed)

        MenuBarExtra(isInserted: Binding {
            !downloader.downloads.isEmpty
        } set: { _ in }) {
            DownloadsView()
                .environment(downloader)
                .preferredColorScheme(theme.scheme)
                .analyticsScreen(name: "downloads", class: "DownloadsView")
        } label: {
            MenuBarIcon()
        }
        .menuBarExtraStyle(.window)
        .restorationBehavior(.disabled)
        .windowResizability(.contentMinSize)
        .commands(content: customCommands)
        .commands(content: removed)
        #else
        WindowGroup {
            IOSPlaceholderView()
                .environment(appState)
                .environment(downloader)
                .environment(cookiesManager)
                .preferredColorScheme(theme.scheme)
        }
        .modelContainer(modelContainer)
        #endif
    }

    #if os(macOS)
    @CommandsBuilder
    func customCommands() -> some Commands {
        CommandGroup(replacing: .appSettings) {
            SettingsLink {
                Text("key.settings")
            }
            .keyboardShortcut(",", modifiers: .command)

            #if os(macOS)
            UpdateButton(updater: delegate.updaterController.updater)
            #endif

            Button {
                openWindow(id: "licenses")
            } label: {
                Text("key.licenses")
            }
        }

        CommandGroup(replacing: .appInfo) {
            Button {
                let paragraphStyle = NSMutableParagraphStyle()
                paragraphStyle.alignment = NSTextAlignment.center

                let imageAttachment = NSTextAttachment()
                imageAttachment.image = NSImage(resource: .GS).resized(to: CGSize(width: 76, height: 100)).tint(NSColor(Color.accentColor))

                let credits = NSMutableAttributedString(attachment: imageAttachment)
                credits.addAttribute(.link, value: Const.helpUkraine, range: NSRange(location: 0, length: credits.length))
                credits.append(NSAttributedString(string: "\n\n© 2025 "))
                credits.append(NSAttributedString(string: "HDrezka macOS", attributes: [.link: Const.github]))
                credits.append(NSAttributedString(string: "\n\n\(String(localized: "key.id-\(Const.deviceUUID)"))"))
                credits.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: 0, length: credits.length))

                NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
            } label: {
                Text("key.about-\(Bundle.main.infoDictionary?[kCFBundleNameKey as String] as? String ?? "HDrezka")")
            }
        }

        CommandGroup(replacing: .appTermination) {
            Button {
                NSApp.terminate(nil)
            } label: {
                Text("key.close-\(Bundle.main.infoDictionary?[kCFBundleNameKey as String] as? String ?? "HDrezka")")
            }
            .keyboardShortcut("q", modifiers: .command)
        }

        CommandGroup(replacing: .help) {
            Link(destination: Const.github) {
                Text("key.github")
            }

            Link(destination: (!_mirror.isDefaultValue ? mirror : Const.redirectMirror).appending(path: "rules/", directoryHint: .notDirectory)) {
                Text("key.site.rules")
            }

            Button {
                isFirstLaunch = true
            } label: {
                Text("key.disclaimer")
            }
        }
    }

    @CommandsBuilder
    func removed() -> some Commands {
        CommandGroup(replacing: .importExport) {}
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .printItem) {}
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .sidebar) {}
        CommandGroup(replacing: .singleWindowList) {}
        CommandGroup(replacing: .systemServices) {}
        CommandGroup(replacing: .toolbar) {}
        CommandGroup(replacing: .windowList) {}
    }

    private struct MenuBarIcon: View {
        var body: some View {
            Image(nsImage: NSImage(resource: .barIcon).resized(to: CGSize(width: 18, height: 18)))
        }
    }
    #endif
}

#if os(iOS)
struct IOSPlaceholderView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "hourglass")
                .font(.system(size: 60))
                .foregroundStyle(.tint)
            Text(verbatim: "HDrezka")
                .font(.largeTitle.weight(.semibold))
            Text(verbatim: "iOS UI landing in Sequence 5.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}
#endif
