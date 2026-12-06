import Foundation
import OSLog

enum ScanDirectory {
    private static let logger = Logger(subsystem: "local.macsweep", category: "Scan")

    static func children(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]? = nil,
        options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles]
    ) -> [URL]? {
        do {
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: options)
        } catch {
            reportFailure(at: url, error: error)
            return nil
        }
    }

    static func descendants(in root: URL, includingPropertiesForKeys keys: [URLResourceKey]) -> FileManager.DirectoryEnumerator? {
        FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) { url, error in
            reportFailure(at: url, error: error)
            return true
        }
    }

    private static func reportFailure(at url: URL, error: Error) {
        let failure = error as NSError
        // Optional app and Library directories often do not exist on a healthy installation.
        if (failure.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(failure.code))
            || (failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOENT)) {
            return
        }
        logger.warning("Could not enumerate \(url.path, privacy: .private): \(failure.domain, privacy: .public) \(failure.code)")
    }
}
