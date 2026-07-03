import Foundation
import SwiftData

/// Persistent record for an in-flight iOS download so it can be restored on relaunch.
///
/// Background `URLSession` outlives the app process — on relaunch we recreate the
/// session with the same identifier, the system hands the running/completed tasks
/// back, and this record lets us match a task's `taskDescription` (the gid)
/// against the `DownloadData` needed to rebuild the `Download` UI entry.
@Model
final class PersistedDownload {
    @Attribute(.unique) var gid: String
    var dataJSON: Data
    var destinationPath: String
    var createdAt: Date

    init(gid: String, dataJSON: Data, destinationPath: String, createdAt: Date = .init()) {
        self.gid = gid
        self.dataJSON = dataJSON
        self.destinationPath = destinationPath
        self.createdAt = createdAt
    }
}
