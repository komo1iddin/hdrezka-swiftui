#if os(iOS)
import Combine
import Defaults
import FactoryKit
import Foundation
import SwiftData
import SwiftUI
import UserNotifications

/// iOS Downloader — URLSession-based replacement for the aria2c subprocess
/// used on macOS. Public API surface matches `MacDownloader` so views can
/// treat both platforms identically via `typealias Downloader`.
///
/// Design notes (see /macos-expert audit for background):
/// - One background `URLSession` shared across all downloads. Uses a fixed
///   identifier so the system can hand back in-flight tasks after relaunch.
/// - Per download we generate a UUID `gid` (mirrors aria2's gid) and stash it
///   on the task's `taskDescription` so the delegate can look it up after
///   relaunch even if in-memory maps are empty.
/// - `PersistedDownload` in SwiftData holds `DownloadData` + destination path
///   per gid; a task without a matching record is orphaned and cancelled.
/// - Progress is bridged into `StatusResult` so `Download.progress` and the
///   pause/play button in `DownloadsView` keep working unchanged.
/// - Multi-URL fallback (HDrezka gives several mirror URLs) — on retryable
///   error we advance `attempts[gid].index` and start a fresh task on the
///   next URL. Non-retryable errors surface to the notification.
@Observable
final class IOSDownloader: NSObject {
    @ObservationIgnored static let shared = IOSDownloader()

    // MARK: - Cross-platform surface (matches MacDownloader)

    var isRunning: Bool = false
    var downloads: [Download] = []

    // MARK: - DI

    @ObservationIgnored @LazyInjected(\.saveWatchingStateUseCase) private var saveWatchingStateUseCase
    @ObservationIgnored @LazyInjected(\.getMovieVideoUseCase) private var getMovieVideoUseCase
    @ObservationIgnored @LazyInjected(\.modelContainer) private var modelContainer

    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    // MARK: - Session

    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "org.hdrezka.downloads")
        config.httpAdditionalHeaders = ["User-Agent": Const.userAgent]
        config.httpMaximumConnectionsPerHost = Defaults[.maxConcurrentDownloads]
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.allowsCellularAccess = true
        config.httpCookieStorage = .shared
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    // MARK: - In-memory maps (keyed by gid)

    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var resumeStore: [String: Data] = [:]
    @ObservationIgnored private var destinations: [String: URL] = [:]
    @ObservationIgnored private var attempts: [String: MirrorAttempt] = [:]
    @ObservationIgnored private var payload: [String: DownloadData] = [:]
    @ObservationIgnored private var speedTrackers: [String: SpeedTracker] = [:]

    /// Set by the AppDelegate when the system relaunches us to finish background
    /// downloads. Called after `urlSessionDidFinishEvents(forBackgroundURLSession:)`.
    @ObservationIgnored var backgroundCompletionHandler: (() -> Void)?

    // MARK: - Init

    override init() {
        super.init()
        registerNotificationCategories()
        isRunning = true
        // Rehydrate in-flight tasks handed back to us by the system after relaunch.
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            DispatchQueue.main.async { self.rehydrate(existingTasks: tasks) }
        }
    }

    // MARK: - Public API (matches MacDownloader)

    func download(_ data: DownloadData) {
        guard let retryData = data.retryData else {
            notificate(UUID().uuidString, String(localized: "key.download.failed"))
            return
        }

        let paths = buildPaths(for: data)
        guard let movieDestination = paths.folder else {
            notificate(data.notificationId, String(localized: "key.download.failed"),
                       String(localized: "key.download.failed.notification-\(data.name)"),
                       "retry", ["data": retryData])
            return
        }

        // If it's an "all episodes" job with no explicit episode, kick off the first one.
        if data.season != nil, data.episode == nil, let first = data.season?.episodes.first {
            download(data.newEpisede(first))
            return
        }

        getMovieVideoUseCase(voiceActing: data.acting, season: data.season, episode: data.episode, favs: data.details.favs)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] completion in
                guard case let .failure(error) = completion, let self else { return }
                notificate(data.notificationId, String(localized: "key.download.failed"),
                           String(localized: "key.download.failed.notification-\(data.name)-\(error.localizedDescription)"),
                           "retry", ["data": retryData])
            } receiveValue: { [weak self] movie in
                guard let self else { return }
                handleResolvedVideo(movie, data: data, destinationFolder: movieDestination,
                                    fileName: paths.file, retryData: retryData)
            }
            .store(in: &subscriptions)
    }

    func remove(_ gid: String) {
        cancelTask(gid: gid, silent: false)
    }

    func pause(_ gid: String) {
        guard let task = tasks[gid] else { return }
        task.cancel { [weak self] resumeData in
            guard let self else { return }
            DispatchQueue.main.async {
                if let resumeData {
                    self.resumeStore[gid] = resumeData
                }
                self.tasks.removeValue(forKey: gid)
                if let index = self.downloads.firstIndex(where: { $0.gid == gid }) {
                    self.downloads[index].pause()
                }
            }
        }
    }

    func unpause(_ gid: String) {
        guard let resumeData = resumeStore.removeValue(forKey: gid) else { return }
        let task = session.downloadTask(withResumeData: resumeData)
        task.taskDescription = gid
        tasks[gid] = task
        task.resume()
        if let index = downloads.firstIndex(where: { $0.gid == gid }) {
            downloads[index].unpause()
        }
    }

    func maxConcurrentDownloadsChange() {
        // URLSessionConfiguration is captured at session creation. To honor a
        // runtime change we'd need to tear down and rebuild the session. That
        // would drop in-flight tasks; deferred to a session rebuild elsewhere.
    }

    func terminate() {
        // Background sessions intentionally survive termination; nothing to do.
    }

    // MARK: - Private: video resolution → task start

    private func handleResolvedVideo(_ movie: MovieVideo, data: DownloadData, destinationFolder: URL,
                                     fileName: String, retryData: Data)
    {
        if movie.needPremium {
            notificate(data.notificationId, String(localized: "key.download.needPremium"),
                       String(localized: "key.download.needPremium.notification-\(data.name)"),
                       "need_premium")
            return
        }

        if Defaults[.isLoggedIn] {
            saveWatchingStateUseCase(voiceActing: data.acting, season: data.season, episode: data.episode)
                .sink { _ in } receiveValue: { _ in }
                .store(in: &subscriptions)
        }

        Task { @MainActor [weak self] in
            self?.persistSelectPosition(data: data)
        }

        guard let urls = movie.getClosestTo(quality: data.quality), !urls.isEmpty else {
            notificate(data.notificationId, String(localized: "key.download.failed"),
                       String(localized: "key.download.failed.notification-\(data.name)"),
                       "retry", ["data": retryData])
            return
        }

        do {
            try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
        } catch {
            notificate(data.notificationId, String(localized: "key.download.failed"),
                       String(localized: "key.download.failed.notification-\(data.name)-\(Aria2ErrorCode.dirCreateError.description)"),
                       "retry", ["data": retryData])
            return
        }

        let destination = destinationFolder.appending(path: fileName, directoryHint: .notDirectory)
        let gid = UUID().uuidString

        payload[gid] = data
        destinations[gid] = destination
        attempts[gid] = MirrorAttempt(urls: urls, index: 0)
        speedTrackers[gid] = SpeedTracker()

        persistDownloadRecord(gid: gid, data: data, destination: destination)

        downloads.append(Download(gid: gid, data: data, fileURL: destination))
        seedStatus(gid: gid, status: .waiting)

        notificate(data.notificationId, String(localized: "key.download.downloading"),
                   String(localized: "key.download.downloading.notification-\(data.name)"),
                   "cancel", ["gid": gid])

        startTask(gid: gid, url: urls[0])
    }

    private func startTask(gid: String, url: URL) {
        let task = session.downloadTask(with: url)
        task.taskDescription = gid
        tasks[gid] = task
        task.resume()
        seedStatus(gid: gid, status: .active)
    }

    // MARK: - Private: cancellation / cleanup

    private func cancelTask(gid: String, silent: Bool) {
        let data = payload[gid]
        tasks[gid]?.cancel()
        tasks.removeValue(forKey: gid)
        resumeStore.removeValue(forKey: gid)
        destinations.removeValue(forKey: gid)
        attempts.removeValue(forKey: gid)
        speedTrackers.removeValue(forKey: gid)
        payload.removeValue(forKey: gid)
        downloads.removeAll(where: { $0.gid == gid })
        deletePersistedDownload(gid: gid)

        if !silent, let data {
            if let retryData = data.retryData {
                notificate(data.notificationId, String(localized: "key.download.canceled"),
                           String(localized: "key.download.canceled.notification-\(data.name)"),
                           "retry", ["data": retryData])
            } else {
                notificate(data.notificationId, String(localized: "key.download.canceled"),
                           String(localized: "key.download.canceled.notification-\(data.name)"))
            }
        }
    }

    // MARK: - Private: file naming (parity with MacDownloader.download)

    private func buildPaths(for data: DownloadData) -> (folder: URL?, file: String) {
        let name = data.details.nameRussian
        let actingName = data.acting.name.isEmpty ? "" : " [\(data.acting.name)]"
        let qualityName = data.quality.isEmpty ? "" : " [\(data.quality)]"

        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appending(path: "HDrezka", directoryHint: .isDirectory)

        if let season = data.season, let episode = data.episode {
            let seasonName = String(localized: "key.season-\(season.name.contains(/^\d/) ? season.name : season.seasonId)")
            let episodeName = String(localized: "key.episode-\(episode.name.contains(/^\d/) ? episode.name : episode.episodeId)")

            let movieFolder = name.count > 255 - actingName.count - qualityName.count
                ? "\(name.prefix(255 - actingName.count - qualityName.count - 4))... \(qualityName)\(actingName)"
                : "\(name)\(qualityName)\(actingName)"
            let seasonFolder = seasonName.count > 255 ? "\(seasonName.prefix(255 - 3))..." : "\(seasonName)"
            let movieFile = episodeName.count > 255 - 4
                ? "\(episodeName.prefix(255 - 8))... .mp4"
                : "\(episodeName).mp4"

            let folder = base?
                .appending(path: sanitize(movieFolder), directoryHint: .isDirectory)
                .appending(path: sanitize(seasonFolder), directoryHint: .isDirectory)
            return (folder, sanitize(movieFile))
        } else {
            let file = name.count > 255 - 4 - actingName.count - qualityName.count
                ? "\(name.prefix(255 - 8 - actingName.count - qualityName.count))... \(qualityName)\(actingName).mp4"
                : "\(name)\(qualityName)\(actingName).mp4"
            return (base, sanitize(file))
        }
    }

    private func sanitize(_ s: String) -> String {
        s.replacingOccurrences(of: ":", with: ".").replacingOccurrences(of: "/", with: ":")
    }

    // MARK: - Private: status bridging (URLSession → StatusResult)

    fileprivate func updateProgress(gid: String, bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let tracker = speedTrackers[gid] ?? SpeedTracker()
        tracker.observe(delta: bytesWritten)
        speedTrackers[gid] = tracker

        let status = StatusResult(
            gid: gid,
            status: .active,
            totalLength: max(totalBytesExpectedToWrite, 0),
            completedLength: max(totalBytesWritten, 0),
            downloadSpeed: tracker.speed(),
        )
        if let index = downloads.firstIndex(where: { $0.gid == gid }) {
            downloads[index].updateStatus(status)
        }
    }

    fileprivate func seedStatus(gid: String, status: Status) {
        let previous = downloads.first(where: { $0.gid == gid })?.status
        let seeded = StatusResult(
            gid: gid,
            status: status,
            totalLength: previous?.totalLength ?? 0,
            completedLength: previous?.completedLength ?? 0,
            downloadSpeed: 0,
        )
        if let index = downloads.firstIndex(where: { $0.gid == gid }) {
            downloads[index].updateStatus(seeded)
        }
    }

    // MARK: - Private: completion & error handling

    fileprivate func handleFinished(gid: String, tempURL: URL) {
        guard let data = payload[gid], let destination = destinations[gid] else {
            try? FileManager.default.removeItem(at: tempURL)
            return
        }

        do {
            if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: tempURL, to: destination)
        } catch {
            notificate(data.notificationId, String(localized: "key.download.failed"),
                       String(localized: "key.download.failed.notification-\(data.name)-\(Aria2ErrorCode.fileIoError.description)"),
                       "retry", data.retryData.map { ["data": $0] } ?? [:])
            cancelTask(gid: gid, silent: true)
            return
        }

        notificate(data.notificationId, String(localized: "key.download.success"),
                   String(localized: "key.download.success.notification-\(data.name)"),
                   "open", ["url": destination.absoluteString])

        // Auto-advance to next episode if this was an "all episodes" job.
        let shouldAdvance = data.all && data.episode != nil
        let nextEpisode: MovieEpisode? = {
            guard let episode = data.episode else { return nil }
            return data.season?.episodes.element(after: episode)
        }()

        // Cleanup before triggering the next task so gid maps stay tidy.
        tasks.removeValue(forKey: gid)
        destinations.removeValue(forKey: gid)
        attempts.removeValue(forKey: gid)
        speedTrackers.removeValue(forKey: gid)
        payload.removeValue(forKey: gid)
        downloads.removeAll(where: { $0.gid == gid })
        deletePersistedDownload(gid: gid)

        if shouldAdvance, let next = nextEpisode {
            download(data.newEpisede(next))
        }
    }

    fileprivate func handleFailure(gid: String, error: Error?) {
        // The user asked to cancel — silent path, already handled by cancelTask.
        if let urlError = error as? URLError, urlError.code == .cancelled { return }

        guard let data = payload[gid] else {
            cancelTask(gid: gid, silent: true)
            return
        }

        // Multi-URL fallback: retry with the next mirror if we have one.
        if let attempt = attempts[gid], attempt.index + 1 < attempt.urls.count,
           isRetryable(error: error)
        {
            attempts[gid] = MirrorAttempt(urls: attempt.urls, index: attempt.index + 1)
            speedTrackers[gid] = SpeedTracker()
            startTask(gid: gid, url: attempt.urls[attempt.index + 1])
            return
        }

        let code = map(error: error)
        let description = code.description
        if let retryData = data.retryData {
            notificate(data.notificationId, String(localized: "key.download.failed"),
                       String(localized: "key.download.failed.notification-\(data.name)-\(description)"),
                       "retry", ["data": retryData])
        } else {
            notificate(data.notificationId, String(localized: "key.download.failed"),
                       String(localized: "key.download.failed.notification-\(data.name)-\(description)"))
        }

        cancelTask(gid: gid, silent: true)
    }

    private func isRetryable(error: Error?) -> Bool {
        guard let urlError = error as? URLError else { return true }
        switch urlError.code {
        case .timedOut, .cannotConnectToHost, .networkConnectionLost,
             .notConnectedToInternet, .dnsLookupFailed, .badServerResponse,
             .resourceUnavailable, .cannotFindHost:
            return true
        default:
            return false
        }
    }

    private func map(error: Error?) -> Aria2ErrorCode {
        guard let error else { return .unknownError }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return .timeOut
            case .notConnectedToInternet, .networkConnectionLost: return .networkProblem
            case .cannotFindHost, .dnsLookupFailed: return .nameResolveError
            case .cannotConnectToHost: return .networkProblem
            case .badServerResponse: return .httpProtocolError
            case .cancelled: return .removed
            case .cannotWriteToFile: return .fileIoError
            case .cannotCreateFile: return .fileCreateError
            case .cannotOpenFile: return .fileOpenError
            default: return .unknownError
            }
        }
        return .unknownError
    }

    // MARK: - Private: persistence

    @MainActor
    private func persistSelectPosition(data: DownloadData) {
        let modelContext = modelContainer.mainContext
        let existing = try? modelContext.fetch(FetchDescriptor<SelectPosition>(predicate: nil))
            .first(where: { $0.id == data.acting.voiceId })

        if let existing {
            existing.acting = data.acting.translatorId
            existing.season = data.season?.seasonId
            existing.episode = data.episode?.episodeId
            existing.subtitles = data.subtitles?.lang.replacingOccurrences(of: "ua", with: "uk")
        } else {
            let position = SelectPosition(
                id: data.acting.voiceId,
                acting: data.acting.translatorId,
                season: data.season?.seasonId,
                episode: data.episode?.episodeId,
                subtitles: data.subtitles?.lang.replacingOccurrences(of: "ua", with: "uk"),
            )
            modelContext.insert(position)
        }
    }

    private func persistDownloadRecord(gid: String, data: DownloadData, destination: URL) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ctx = modelContainer.mainContext
            guard let json = try? JSONEncoder().encode(data) else { return }
            let record = PersistedDownload(gid: gid, dataJSON: json, destinationPath: destination.path(percentEncoded: false))
            ctx.insert(record)
        }
    }

    private func deletePersistedDownload(gid: String) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ctx = modelContainer.mainContext
            let descriptor = FetchDescriptor<PersistedDownload>()
            if let record = try? ctx.fetch(descriptor).first(where: { $0.gid == gid }) {
                ctx.delete(record)
            }
        }
    }

    @MainActor
    private func rehydrate(existingTasks: [URLSessionTask]) {
        let ctx = modelContainer.mainContext
        guard let records = try? ctx.fetch(FetchDescriptor<PersistedDownload>()) else { return }
        let recordsByGid = Dictionary(uniqueKeysWithValues: records.map { ($0.gid, $0) })

        for task in existingTasks {
            guard let gid = task.taskDescription,
                  let downloadTask = task as? URLSessionDownloadTask,
                  let record = recordsByGid[gid],
                  let data = try? JSONDecoder().decode(DownloadData.self, from: record.dataJSON)
            else {
                task.cancel()
                continue
            }

            payload[gid] = data
            destinations[gid] = URL(fileURLWithPath: record.destinationPath)
            speedTrackers[gid] = SpeedTracker()
            tasks[gid] = downloadTask

            let status: Status = downloadTask.state == .suspended ? .paused : .active
            downloads.append(Download(gid: gid, data: data, fileURL: destinations[gid]!))
            seedStatus(gid: gid, status: status)
        }

        // Any persisted record without a matching task is orphaned — clean it.
        for record in records where tasks[record.gid] == nil && recordsByGid[record.gid] != nil {
            if !existingTasks.contains(where: { $0.taskDescription == record.gid }) {
                ctx.delete(record)
            }
        }
    }

    // MARK: - Notifications (same categories as MacDownloader)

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

    private func notificate(_ id: String, _ title: String, _ subtitle: String? = nil,
                            _ category: String? = nil, _ userInfo: [AnyHashable: Any] = [:])
    {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                let content = UNMutableNotificationContent()
                content.title = title
                if let subtitle, !subtitle.isEmpty { content.subtitle = subtitle }
                content.sound = .default
                if let category, !category.isEmpty { content.categoryIdentifier = category }
                content.userInfo = userInfo
                let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
                UNUserNotificationCenter.current().add(request)
            } else if settings.authorizationStatus == .notDetermined {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
                    if granted { self.notificate(id, title, subtitle, category, userInfo) }
                }
            }
        }
    }
}

// MARK: - URLSessionDownloadDelegate

extension IOSDownloader: URLSessionDownloadDelegate {
    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64)
    {
        guard let gid = downloadTask.taskDescription else { return }
        DispatchQueue.main.async { [weak self] in
            self?.updateProgress(gid: gid,
                                 bytesWritten: bytesWritten,
                                 totalBytesWritten: totalBytesWritten,
                                 totalBytesExpectedToWrite: totalBytesExpectedToWrite)
        }
    }

    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL)
    {
        // The delegate is called on the session's queue; the temp file at
        // `location` is deleted the moment this method returns, so we must move
        // it to a stable path here (before dispatching to main to update state).
        // We use only `gid` for the temp filename so we don't touch any
        // main-owned state (destinations/payload/etc.) from a background queue.
        guard let gid = downloadTask.taskDescription else {
            try? FileManager.default.removeItem(at: location)
            return
        }

        let tempCopy = FileManager.default.temporaryDirectory
            .appending(path: "\(gid).download", directoryHint: .notDirectory)
        do {
            if FileManager.default.fileExists(atPath: tempCopy.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: tempCopy)
            }
            try FileManager.default.moveItem(at: location, to: tempCopy)
        } catch {
            DispatchQueue.main.async { [weak self] in
                self?.handleFailure(gid: gid, error: error)
            }
            return
        }

        DispatchQueue.main.async { [weak self] in
            self?.handleFinished(gid: gid, tempURL: tempCopy)
        }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let gid = task.taskDescription else { return }
        // Success path is already handled by didFinishDownloadingTo. Only route
        // real failures here — including HTTP status codes URLSession treats as
        // success at the transport level (e.g. 404 body written as a "file").
        if let http = task.response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
            let synthetic = URLError(.badServerResponse)
            DispatchQueue.main.async { [weak self] in
                self?.handleFailure(gid: gid, error: synthetic)
            }
            return
        }
        guard let error else { return }
        DispatchQueue.main.async { [weak self] in
            self?.handleFailure(gid: gid, error: error)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        DispatchQueue.main.async { [weak self] in
            self?.backgroundCompletionHandler?()
            self?.backgroundCompletionHandler = nil
        }
    }
}

// MARK: - Helpers

private struct MirrorAttempt {
    let urls: [URL]
    let index: Int
}

/// Sliding-window speed estimator (bytes/s over the last N seconds).
private final class SpeedTracker {
    private struct Sample { let time: TimeInterval; let bytes: Int64 }
    private var samples: [Sample] = []
    private let window: TimeInterval = 2.0

    func observe(delta: Int64) {
        let now = ProcessInfo.processInfo.systemUptime
        samples.append(Sample(time: now, bytes: delta))
        samples.removeAll { now - $0.time > window }
    }

    func speed() -> Int {
        guard let first = samples.first, let last = samples.last else { return 0 }
        let elapsed = max(0.001, last.time - first.time)
        let total = samples.reduce(Int64(0)) { $0 + $1.bytes }
        return Int(Double(total) / elapsed)
    }
}
#endif
