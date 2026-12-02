import Foundation
import Darwin

public struct StorageLayout: Equatable {
    public var root: URL

    public init(root: URL) {
        self.root = root
    }

    public var recordings: URL { root.appendingPathComponent("Recordings", isDirectory: true) }
    public var snapshots: URL { root.appendingPathComponent("Snapshots", isDirectory: true) }
    public var temp: URL { root.appendingPathComponent("Temp", isDirectory: true) }
    public var awayFlag: URL { root.appendingPathComponent(".away-active.json") }

    public func ensureFolders() throws {
        let fm = FileManager.default
        // A new root is private; never chmod an existing user-selected/shared root.
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for url in [recordings, snapshots, temp] {
            try ensurePrivateFolder(url)
        }
    }

    private func ensurePrivateFolder(_ url: URL) throws {
        // Create privately from the outset, and repair folders made by older releases.
        guard mkdir(url.path, 0o700) == 0 || errno == EEXIST else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
        }
        // A descriptor avoids chmod following a symlink into somebody else's folder.
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
        }
        defer { close(fd) }
        guard fchmod(fd, 0o700) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
        }
    }

    public func newestRecording() -> URL? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: recordings,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return items
            .filter { $0.pathExtension.lowercased() == "mp4" }
            .max { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
    }
}

public enum ByteFormat {
    public static func string(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB]
        formatter.countStyle = .decimal
        formatter.includesUnit = true
        return formatter.string(fromByteCount: bytes)
    }
}

public enum RunMode: String, Equatable {
    case idle
    case recording
    case away
}
