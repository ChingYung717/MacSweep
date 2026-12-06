import Foundation

public struct CleanupRecord: Identifiable, Codable, Sendable, Hashable {
    public static let maxRecordedPaths = 256

    public let id: UUID
    public let date: Date
    public let actionTitle: String
    public let mode: RemovalMode
    public let itemCount: Int
    public let freedBytes: Int64
    public let removedPaths: [String]

    public init(
        id: UUID = UUID(),
        date: Date = Date(),
        actionTitle: String,
        mode: RemovalMode,
        itemCount: Int,
        freedBytes: Int64,
        removedPaths: [String]
    ) {
        self.id = id
        self.date = date
        self.actionTitle = actionTitle
        self.mode = mode
        self.itemCount = itemCount
        self.freedBytes = freedBytes
        self.removedPaths = removedPaths
    }
}

public final class CleanupHistoryStore: @unchecked Sendable {
    public static let maxBytes: Int = 4 * 1024 * 1024

    private let fileURL: URL
    private let lock = NSLock()
    private enum ExistingHistory: Equatable {
        case readable, oversized, corrupt, unavailable
    }

    private var existingHistory: ExistingHistory = .readable

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            self.fileURL = base.appendingPathComponent("MacSweep/history.json")
        }
    }

    public var isWriteBlockedDueToLoadError: Bool {
        lock.withLock { existingHistory != .readable }
    }

    public var canResetUnreadableHistory: Bool {
        lock.withLock { existingHistory == .oversized || existingHistory == .corrupt }
    }

    public func load() -> [CleanupRecord] {
        lock.withLock {
            let (records, status) = loadDetailedUnlocked()
            existingHistory = status
            return records
        }
    }

    @discardableResult
    public func append(_ record: CleanupRecord) -> Bool {
        lock.withLock {
            let (existing, status) = loadDetailedUnlocked()
            existingHistory = status
            guard status == .readable else { return false }
            var pathBytes = 0
            let paths = record.removedPaths.prefix(CleanupRecord.maxRecordedPaths).prefix { path in
                pathBytes += path.utf8.count
                return pathBytes <= 64 * 1024
            }
            let bounded = CleanupRecord(
                id: record.id,
                date: record.date,
                actionTitle: String(record.actionTitle.unicodeScalars.prefix(4_096)),
                mode: record.mode,
                itemCount: record.itemCount,
                freedBytes: record.freedBytes,
                removedPaths: Array(paths)
            )
            return saveUnlocked([bounded] + existing.prefix(99))
        }
    }

    @discardableResult
    public func clear() -> Bool {
        lock.withLock {
            let (_, status) = loadDetailedUnlocked()
            existingHistory = status
            guard status != .unavailable, saveUnlocked([]) else { return false }
            existingHistory = .readable
            return true
        }
    }

    private func loadDetailedUnlocked() -> (records: [CleanupRecord], status: ExistingHistory) {
        switch SafeFileReader.readBoundedRegularFileDetailed(at: fileURL, maxBytes: Self.maxBytes) {
        case .notFound:
            return ([], .readable)
        case let .success(data):
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let decoded = try? decoder.decode([CleanupRecord].self, from: data) {
                return (decoded, .readable)
            }
            return ([], .corrupt)
        case .oversized:
            return ([], .oversized)
        case .notRegularFile, .readError:
            return ([], .unavailable)
        }
    }

    @discardableResult
    private func saveUnlocked(_ records: [CleanupRecord]) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        var data = Data([0x5B]) // [
        for record in records {
            guard let encoded = try? encoder.encode(record) else { return false }
            guard data.count + encoded.count + 2 <= Self.maxBytes else { break }
            if data.count > 1 { data.append(0x2C) } // ,
            data.append(encoded)
        }
        data.append(0x5D) // ]
        return SafeFileReader.writePrivateAtomically(data, to: fileURL)
    }
}
