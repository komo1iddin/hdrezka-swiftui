#if os(iOS)
import Combine
import Defaults
import FactoryKit
import Foundation
import SwiftData
import SwiftUI
import UserNotifications

/// iOS Downloader skeleton — full implementation lands in the next sequence.
///
/// Design intent:
/// - One `URLSessionDownloadTask` per download using a background configuration
///   (`URLSessionConfiguration.background(withIdentifier:)`), so downloads keep
///   going when the app is suspended and resume after relaunch.
/// - Files land in the app's Documents directory; enable Files.app visibility
///   via `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace` in Info.plist.
/// - Progress + completion delivered via `URLSessionDownloadDelegate`.
/// - Local notifications via `UNUserNotificationCenter` on completion/failure.
/// - Public API mirrors `MacDownloader` so views can stay platform-agnostic.
@Observable
final class IOSDownloader: NSObject {
    @ObservationIgnored static let shared = IOSDownloader()

    // MARK: - Cross-platform surface (matches MacDownloader)

    var isRunning: Bool = false
    var downloads: [Download] = []

    // MARK: - Init

    override init() {
        super.init()
        registerNotificationCategories()
    }

    // MARK: - API (matches MacDownloader signatures)

    func download(_ data: DownloadData) {
        // TODO: Sequence 3 — start a URLSessionDownloadTask on the background session.
        // 1. Resolve the movie video URL (Combine → async chain to getMovieVideoUseCase)
        // 2. Compute destination in Documents/HDrezka/<name>.mp4
        // 3. session.downloadTask(with:) → resume()
        // 4. Track gid → task mapping in a private dict
        // 5. Append to `downloads` for UI observation
        _ = data
    }

    func remove(_ gid: String) {
        // TODO: find and cancel the URLSessionDownloadTask; drop from `downloads`.
        _ = gid
    }

    func pause(_ gid: String) {
        // TODO: cancel(byProducingResumeData:) and store resumeData for later.
        _ = gid
    }

    func unpause(_ gid: String) {
        // TODO: session.downloadTask(withResumeData:) → resume().
        _ = gid
    }

    func maxConcurrentDownloadsChange() {
        // URLSession honors HTTPMaximumConnectionsPerHost. Recreate the session
        // if the limit needs to change at runtime.
    }

    func terminate() {
        // TODO: invalidate and cancel the background session.
    }

    // MARK: - Private

    private func registerNotificationCategories() {
        let open = UNNotificationAction(identifier: "open", title: String(localized: "key.open"))
        let openCategory = UNNotificationCategory(identifier: "open", actions: [open], intentIdentifiers: [])

        let cancel = UNNotificationAction(identifier: "cancel", title: String(localized: "key.cancel"))
        let cancelCategory = UNNotificationCategory(identifier: "cancel", actions: [cancel], intentIdentifiers: [])

        let retry = UNNotificationAction(identifier: "retry", title: String(localized: "key.retry"))
        let retryCategory = UNNotificationCategory(identifier: "retry", actions: [retry], intentIdentifiers: [])

        let needPremium = UNNotificationAction(identifier: "need_premium", title: String(localized: "key.buy"))
        let needPremiumCategory = UNNotificationCategory(identifier: "need_premium", actions: [needPremium], intentIdentifiers: [])

        UNUserNotificationCenter.current().setNotificationCategories([openCategory, cancelCategory, retryCategory, needPremiumCategory])
    }
}
#endif
