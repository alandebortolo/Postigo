import XCTest
@testable import PostigoCore

final class DiskQuotaTests: XCTestCase {
    func testUnderQuotaKeepsEverything() {
        let files = [
            file("a.mp4", bytes: 100, age: 10, protected: false),
            file("b_motion.mp4", bytes: 100, age: 5, protected: true),
        ]
        let result = DiskQuota.enforce(
            files: files,
            quotaBytes: 1000,
            maxAge: 3600,
            warnPercent: 80,
            now: Date(timeIntervalSince1970: 1000)
        )
        XCTAssertTrue(result.deleted.isEmpty)
        XCTAssertEqual(result.usedBytes, 200)
        XCTAssertFalse(result.stillOverQuota)
        XCTAssertFalse(result.warn)
    }

    func testDeletesOldestNonProtectedFirst() {
        let files = [
            file("old.mp4", bytes: 400, age: 50, protected: false),
            file("mid.mp4", bytes: 400, age: 20, protected: false),
            file("keep_motion.mp4", bytes: 400, age: 5, protected: true),
        ]
        let result = DiskQuota.enforce(
            files: files,
            quotaBytes: 500,
            maxAge: 3600,
            warnPercent: 80,
            now: Date(timeIntervalSince1970: 1000)
        )
        XCTAssertEqual(result.deleted.map(\.lastPathComponent).sorted(), ["mid.mp4", "old.mp4"])
        XCTAssertEqual(result.usedBytes, 400)
        XCTAssertFalse(result.stillOverQuota)
    }

    func testDoesNotDeleteRecentProtectedToFreeQuota() {
        let files = [
            file("a_motion.mp4", bytes: 800, age: 10, protected: true),
            file("b_preroll.mp4", bytes: 800, age: 8, protected: true),
        ]
        let result = DiskQuota.enforce(
            files: files,
            quotaBytes: 500,
            maxAge: 3600,
            warnPercent: 80,
            now: Date(timeIntervalSince1970: 1000)
        )
        XCTAssertTrue(result.deleted.isEmpty)
        XCTAssertTrue(result.stillOverQuota)
        XCTAssertEqual(result.usedBytes, 1600)
    }

    func testRetentionDeletesExpiredProtected() {
        let now = Date(timeIntervalSince1970: 10_000)
        let files = [
            file("old_motion.mp4", bytes: 100, age: 5000, protected: true, now: now),
            file("fresh_motion.mp4", bytes: 100, age: 10, protected: true, now: now),
        ]
        let result = DiskQuota.enforce(
            files: files,
            quotaBytes: 10_000,
            maxAge: 100,
            warnPercent: 80,
            now: now
        )
        XCTAssertEqual(result.deleted.map(\.lastPathComponent), ["old_motion.mp4"])
        XCTAssertEqual(result.usedBytes, 100)
    }

    func testScanIgnoresFilesPostigoDidNotWrite() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let layout = StorageLayout(root: dir)
        try layout.ensureFolders()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ours = [
            layout.recordings.appendingPathComponent("2026-01-02T030405.mp4"),
            layout.recordings.appendingPathComponent("2026-01-02T030405_motion.mp4"),
            layout.recordings.appendingPathComponent("2026-01-02T030405_preroll.mp4"),
            layout.snapshots.appendingPathComponent("2026-01-02T030405.jpg"),
            layout.temp.appendingPathComponent("seg-\(UUID().uuidString).mp4"),
        ]
        let foreign = [
            layout.recordings.appendingPathComponent("reuniao-cliente.mov"),
            layout.recordings.appendingPathComponent("ferias.mp4"),
            layout.snapshots.appendingPathComponent("contrato.pdf"),
        ]
        for url in ours + foreign { try Data([1]).write(to: url) }
        let names = Set(DiskQuota.scan(root: dir).map(\.url.lastPathComponent))
        XCTAssertEqual(names, Set(ours.map(\.lastPathComponent)))
    }

    func testRetentionNeverDeletesThroughLinkedSubfolders() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }
        let root = sandbox.appendingPathComponent("chosen", isDirectory: true)
        let outside = sandbox.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let fixture = outside.appendingPathComponent("2026-01-02T030405.mp4")
        let original = Data("unrelated recording outside the chosen folder".utf8)
        try original.write(to: fixture)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: fixture.path)
        for name in ["Recordings", "Snapshots", "Temp"] {
            let link = root.appendingPathComponent(name)
            try fm.createSymbolicLink(at: link, withDestinationURL: outside)
            let files = DiskQuota.scan(root: root)
            XCTAssertTrue(files.isEmpty, "Must not scan linked \(name)")
            let result = DiskQuota.enforce(files: files, quotaBytes: 0, maxAge: 1, warnPercent: 80)
            // Exercise the deletion loop used by both the menu timer and recorder.
            for url in result.deleted { try fm.removeItem(at: url) }
            XCTAssertEqual(try? Data(contentsOf: fixture), original, "Must preserve external \(name) files")
            try fm.removeItem(at: link)
            // Restore only our disposable fixture so every folder is independently tested.
            try original.write(to: fixture)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: fixture.path)
        }
    }

    func testUserChosenLinkedRootStillScansRealSubfolders() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }
        let actual = sandbox.appendingPathComponent("actual", isDirectory: true)
        let layout = StorageLayout(root: actual)
        try layout.ensureFolders()
        let file = layout.recordings.appendingPathComponent("2026-01-02T030405.mp4")
        try Data([1, 2, 3]).write(to: file)
        let chosen = sandbox.appendingPathComponent("chosen")
        try fm.createSymbolicLink(at: chosen, withDestinationURL: actual)
        try StorageLayout(root: chosen).ensureFolders()
        let files = DiskQuota.scan(root: chosen)
        XCTAssertEqual(files.map(\.url.lastPathComponent), [file.lastPathComponent])
        XCTAssertEqual(files.first?.bytes, 3)
    }

    func testRecordingFoldersArePrivateInsideSharedRoot() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.path)
        let layout = StorageLayout(root: sandbox)
        try layout.ensureFolders()
        for folder in [layout.recordings, layout.snapshots, layout.temp] {
            let mode = try XCTUnwrap(fm.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber).intValue
            XCTAssertEqual(mode & 0o777, 0o700, "Private camera data: \(folder.lastPathComponent)")
        }
        let rootMode = try XCTUnwrap(fm.attributesOfItem(atPath: sandbox.path)[.posixPermissions] as? NSNumber).intValue
        XCTAssertEqual(rootMode & 0o777, 0o755, "Do not change permissions of the user's shared root")
    }

    func testRecordingFoldersRepairPreviouslyPublicPermissions() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }
        let layout = StorageLayout(root: sandbox)
        try layout.ensureFolders()
        for folder in [layout.recordings, layout.snapshots, layout.temp] {
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        }
        let existing = layout.recordings.appendingPathComponent("2026-01-02T030405.mp4")
        try Data([1, 2, 3]).write(to: existing)
        try layout.ensureFolders()
        for folder in [layout.recordings, layout.snapshots, layout.temp] {
            let mode = try XCTUnwrap(fm.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber).intValue
            XCTAssertEqual(mode & 0o777, 0o700)
        }
        XCTAssertEqual(try Data(contentsOf: existing), Data([1, 2, 3]))
    }

    func testPrivateFoldersRejectSymlinksWithoutChangingTheirTarget() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: sandbox) }
        let outside = sandbox.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outside.path)
        for name in ["Recordings", "Snapshots", "Temp"] {
            let root = sandbox.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: root.appendingPathComponent(name), withDestinationURL: outside)
            XCTAssertThrowsError(try StorageLayout(root: root).ensureFolders())
            let mode = try XCTUnwrap(fm.attributesOfItem(atPath: outside.path)[.posixPermissions] as? NSNumber).intValue
            XCTAssertEqual(mode & 0o777, 0o755, "Never chmod the target of a linked subfolder")
        }
    }

    func testWarnAtEightyPercent() {


        let files = [file("a.mp4", bytes: 81, age: 1, protected: false)]
        let result = DiskQuota.enforce(
            files: files,
            quotaBytes: 100,
            maxAge: 3600,
            warnPercent: 80,
            now: Date(timeIntervalSince1970: 50)
        )
        XCTAssertTrue(result.warn)
        XCTAssertFalse(result.stillOverQuota)
    }

    func testNamerMarksProtected() {
        XCTAssertTrue(RecordingNamer.isProtected(fileName: "x_motion.mp4"))
        XCTAssertTrue(RecordingNamer.isProtected(fileName: "x_preroll.mp4"))
        XCTAssertTrue(RecordingNamer.isProtected(fileName: "x.jpg"))
        XCTAssertFalse(RecordingNamer.isProtected(fileName: "x.mp4"))
    }

    func testFileNameFormat() {
        let date = Date(timeIntervalSince1970: 0)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let name = RecordingNamer.fileName(date: date, kind: .motion)
        XCTAssertTrue(name.hasSuffix("_motion.mp4"))
        XCTAssertEqual(name.count, "yyyy-MM-ddTHHmmss_motion.mp4".count)
    }

    func testPowerStopOnlyOnBattery() {
        XCTAssertFalse(PowerState(isAC: true, percent: 5).shouldStop(thresholdPercent: 10))
        XCTAssertTrue(PowerState(isAC: false, percent: 9).shouldStop(thresholdPercent: 10))
        XCTAssertFalse(PowerState(isAC: false, percent: 11).shouldStop(thresholdPercent: 10))
        XCTAssertFalse(PowerState(isAC: false, percent: nil).shouldStop(thresholdPercent: 10))
    }

    func testBrandName() {
        XCTAssertEqual(Brand.name, "Postigo")
        XCTAssertEqual(Brand.folderName, "Postigo")
        XCTAssertEqual(Brand.bundleID, "br.com.designmaster.postigo")
        XCTAssertTrue(Brand.defaultRoot().path.hasSuffix("/Movies/Postigo"))
    }

    func testPreferencesPINSanitizes() {
        var p = Preferences(pin: "12ab")
        XCTAssertEqual(p.sanitizedPIN, "1234")
        p.pin = "9876"
        XCTAssertEqual(p.sanitizedPIN, "9876")
    }

    func testDefaultQuotaIsTenGB() {
        XCTAssertEqual(Preferences().quotaBytes, 10_000_000_000)
    }

    func testStoreMigratesOldFiveGBDefaultOnce() {
        let defaults = UserDefaults(suiteName: "postigo.test.\(UUID().uuidString)")!
        let store = PreferencesStore(defaults: defaults)
        store.save(Preferences(quotaBytes: 5_000_000_000, pin: "1234"))
        XCTAssertEqual(store.load().quotaBytes, 10_000_000_000)
        store.save(Preferences(quotaBytes: 5_000_000_000, pin: "1234"))
        XCTAssertEqual(store.load().quotaBytes, 5_000_000_000)
    }

    func testStoreKeepsPINUntilFourDigits() {
        let defaults = UserDefaults(suiteName: "postigo.test.\(UUID().uuidString)")!
        let store = PreferencesStore(defaults: defaults)
        store.save(Preferences(pin: "1234"))
        store.save(Preferences(pin: "9"))
        XCTAssertEqual(store.load().pin, "1234")
        store.save(Preferences(pin: "9876"))
        XCTAssertEqual(store.load().pin, "9876")
    }

    func testEventLogRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = EventLog(root: dir)
        log.append(LogEvent(kind: .recordStart, detail: "keepAll"))
        log.append(LogEvent(kind: .motion, detail: "score=0.2"))
        let text = log.formatted()
        XCTAssertTrue(text.contains("recordStart"))
        XCTAssertTrue(text.contains("motion"))
    }

    private func file(
        _ name: String,
        bytes: Int64,
        age: TimeInterval,
        protected: Bool,
        now: Date = Date(timeIntervalSince1970: 1000)
    ) -> RecordingFile {
        RecordingFile(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            bytes: bytes,
            modified: now.addingTimeInterval(-age),
            protected: protected
        )
    }
}
