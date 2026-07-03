import Foundation

#if os(macOS)
typealias Downloader = MacDownloader
#else
typealias Downloader = IOSDownloader
#endif
