import AVFoundation
import Foundation
import Testing
@testable import RecordingCore

@Suite(.serialized)
@MainActor
struct RecordingWatcherTests {
    private let russianName = "Запись экрана — 2026-11-22 в 19.55.39.mov"
    private let englishName = "Screen Recording 2026-11-22 at 7.55.39 PM.mov"

    // Ломается при публикации исходной выборки или повторной обработке метаданных
    @Test
    func testStartupAndMetadataNeverPublish() async throws {
        let rig = try await WatcherRig()
        defer { rig.close() }
        let url = try rig.addVideo(russianName)
        try rig.watcher.start()
        await rig.watcher.scan()
        rig.clock.seconds = 1
        await rig.watcher.checkPending()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: url.path)
        await rig.watcher.scan()
        rig.clock.seconds = 2
        await rig.watcher.checkPending()
        #expect(rig.probe.copies.isEmpty)
        #expect(rig.probe.errors.isEmpty)
    }

    // Ломается, если идентичность временного файла навсегда подавляет итоговое имя
    @Test
    func testFinalRussianRenamePublishesOriginalPathOnce() async throws {
        let rig = try await WatcherRig()
        defer { rig.close() }
        try rig.watcher.start()
        await rig.watcher.scan()
        let temporary = try rig.addVideo("unfinished.tmp")
        await rig.watcher.scan()
        let final = rig.folder.appendingPathComponent(russianName)
        try FileManager.default.moveItem(at: temporary, to: final)
        await rig.watcher.scan()
        rig.clock.seconds = 0.1
        await rig.watcher.checkPending()
        await rig.watcher.scan()
        rig.clock.seconds = 0.3
        await rig.watcher.checkPending()
        #expect(rig.probe.copies == [final])
    }

    // Ломается при усечённом EN/RU-шаблоне, потере суффикса или нормализации пути
    @Test
    func testLanguageSpacesMeridiemAndDuplicateSuffixes() async throws {
        let names = [
            "Screen Recording 2026-11-22 at 7.55.39 PM 2.mov",
            "Screen Recording 2026-11-22 at 19.55.39.mov",
            "Screen Recording 2026-11-22 at 7.55.39 AM.mov",
            "Screen\u{00a0}Recording\u{00a0}2026-11-22\u{00a0}at\u{00a0}7.55.39\u{202f}PM\u{00a0}2.mov",
            "Запись\u{00a0}экрана\u{00a0}—\u{00a0}2026-11-22\u{00a0}в\u{00a0}19.55.39\u{00a0}2.mov"
        ]
        for name in names {
            let rig = try await WatcherRig()
            defer { rig.close() }
            try rig.watcher.start()
            await rig.watcher.scan()
            let url = try rig.addVideo(name)
            await rig.watcher.scan()
            rig.clock.seconds = 0.1
            await rig.watcher.checkPending()
            #expect(rig.probe.copies == [url], "\(name)")
        }
    }

    // Ломается при поиске по части имени, рекурсии или переходе по симлинку
    @Test
    func testUnrelatedDirectoriesNestedFilesAndSymlinksNeverPublish() async throws {
        let rig = try await WatcherRig()
        defer { rig.close() }
        try rig.watcher.start()
        await rig.watcher.scan()
        for name in ["movie.mov", "Screenshot 2026-11-22 at 7.55.39 PM.png", "prefix " + russianName, russianName + ".bak", englishName + "\n"] {
            _ = try rig.addVideo(name)
        }
        let directory = rig.folder.appendingPathComponent(russianName)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: rig.source, to: directory.appendingPathComponent(englishName))
        let link = rig.folder.appendingPathComponent(englishName)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: rig.source)
        await rig.watcher.scan()
        rig.clock.seconds = 0.2
        await rig.watcher.checkPending()
        #expect(rig.probe.copies.isEmpty)
    }

    // Ломается при публикации раньше 100 мс и при утрате поколения буфера
    @Test
    func testStabilityBoundaryAndDetectionClipboardVersion() async throws {
        let rig = try await WatcherRig()
        defer { rig.close() }
        try rig.watcher.start()
        await rig.watcher.scan()
        rig.probe.version = 7
        let url = try rig.addVideo(russianName)
        await rig.watcher.scan()
        rig.probe.version = 8
        rig.clock.seconds = 0.099
        await rig.watcher.checkPending()
        #expect(rig.probe.copies.isEmpty)
        rig.clock.seconds = 0.1
        await rig.watcher.checkPending()
        #expect(rig.probe.copies == [url])
        #expect(rig.probe.detectedVersions == [7])
    }

    // Ломается, если изменение размера или mtime не перезапускает стабилизацию
    @Test
    func testGrowingVideoMustBecomeStableAgain() async throws {
        let rig = try await WatcherRig()
        defer { rig.close() }
        try rig.watcher.start()
        await rig.watcher.scan()
        let url = try rig.addVideo(russianName)
        await rig.watcher.scan()
        rig.clock.seconds = 0.09
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0, 0, 0, 0]))
        try handle.close()
        await rig.watcher.checkPending()
        rig.clock.seconds = 0.189
        await rig.watcher.checkPending()
        #expect(rig.probe.copies.isEmpty)
        rig.clock.seconds = 0.2
        await rig.watcher.checkPending()
        #expect(rig.probe.copies == [url])
    }

    // Ломается при публикации пустого/невалидного файла, исчезнувшего пути или позднего завершения
    @Test
    func testInvalidRemovedAndExpiredCandidatesNeverPublish() async throws {
        let rig = try await WatcherRig()
        defer { rig.close() }
        try rig.watcher.start()
        await rig.watcher.scan()
        let empty = rig.folder.appendingPathComponent(russianName)
        try Data().write(to: empty)
        let invalid = rig.folder.appendingPathComponent(englishName)
        try Data("not a movie".utf8).write(to: invalid)
        let removed = try rig.addVideo("Screen Recording 2026-11-22 at 8.55.39 PM.mov")
        await rig.watcher.scan()
        try FileManager.default.removeItem(at: removed)
        rig.clock.seconds = 0.1
        await rig.watcher.checkPending()
        rig.clock.seconds = 5
        await rig.watcher.checkPending()
        try FileManager.default.removeItem(at: empty)
        try FileManager.default.copyItem(at: rig.source, to: empty)
        rig.clock.seconds = 6
        await rig.watcher.checkPending()
        #expect(rig.probe.copies.isEmpty)
    }

    // Ломается, если после AVFoundation не сверять идентичность, размер и mtime
    @Test
    func testReplacementDuringVideoInspectionNeverPublishes() async throws {
        for replacement in ["symlink", "differentFile", "modified", "removed"] {
            let gate = VideoInspectionGate()
            let rig = try await WatcherRig(inspectVideo: { url in await gate.inspect(url) })
            defer { rig.close() }
            try rig.watcher.start()
            await rig.watcher.scan()
            let url = try rig.addVideo(russianName)
            await rig.watcher.scan()
            rig.clock.seconds = 0.1
            let checking = Task { await rig.watcher.checkPending() }
            await gate.waitForEntry()
            if replacement == "modified" {
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: url.path)
            } else {
                try FileManager.default.removeItem(at: url)
                if replacement == "symlink" {
                    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: rig.source)
                } else if replacement == "differentFile" {
                    try FileManager.default.copyItem(at: rig.source, to: url)
                }
            }
            await gate.release()
            await checking.value
            #expect(rig.probe.copies.isEmpty, "\(replacement)")
            if replacement == "modified" {
                rig.clock.seconds = 0.199
                await rig.watcher.checkPending()
                #expect(rig.probe.copies.isEmpty)
                rig.clock.seconds = 0.2
                await rig.watcher.checkPending()
                #expect(rig.probe.copies == [url])
            }
        }
    }

    // Ломается, если ограничение 5 с проверяется лишь до асинхронного чтения
    @Test
    func testInspectionCompletingAtDeadlineNeverPublishes() async throws {
        let gate = VideoInspectionGate()
        let rig = try await WatcherRig(inspectVideo: { url in await gate.inspect(url) })
        defer { rig.close() }
        try rig.watcher.start()
        await rig.watcher.scan()
        _ = try rig.addVideo(russianName)
        await rig.watcher.scan()
        rig.clock.seconds = 0.1
        let checking = Task { await rig.watcher.checkPending() }
        await gate.waitForEntry()
        rig.clock.seconds = 5
        await gate.release()
        await checking.value
        #expect(rig.probe.copies.isEmpty)
    }

    // Ломается при публикации позднего старого результата поверх нового успешного
    @Test
    func testOlderVideoCompletingLastCannotOverwriteNewerSuccess() async throws {
        let gate = VideoInspectionGate()
        let rig = try await WatcherRig(inspectVideo: { url in
            if url.lastPathComponent.hasPrefix("Запись") { return await gate.inspect(url) }
            return await WatcherRig.hasVideo(url)
        })
        defer { rig.close() }
        try rig.watcher.start()
        await rig.watcher.scan()
        _ = try rig.addVideo(russianName)
        await rig.watcher.scan()
        rig.clock.seconds = 0.1
        let older = Task { await rig.watcher.checkPending() }
        await gate.waitForEntry()
        let newer = try rig.addVideo(englishName)
        await rig.watcher.scan()
        rig.clock.seconds = 0.2
        await rig.watcher.checkPending()
        await gate.release()
        await older.value
        #expect(rig.probe.copies == [newer])
    }

    // Ломается, если готовое видео одной группы ждёт медленного соседа до общего deadline
    @Test
    func testReadyVideoPublishesWhileSameSnapshotInspectionIsHeld() async throws {
        let gate = VideoInspectionGate()
        let rig = try await WatcherRig(inspectVideo: { url in
            if url.lastPathComponent.hasPrefix("Screen") { return await gate.inspect(url) }
            return await WatcherRig.hasVideo(url)
        })
        defer { rig.close() }
        try rig.watcher.start()
        await rig.watcher.scan()
        _ = try rig.addVideo(englishName)
        let ready = try rig.addVideo(russianName)
        await rig.watcher.scan()
        let published = BoundedSignal()
        rig.probe.onCopy = { published.signal() }
        rig.clock.seconds = 0.1
        let checking = Task { await rig.watcher.checkPending() }
        await gate.waitForEntry()
        let completedBeforeRelease = await published.wait(timeout: 0.5)
        #expect(completedBeforeRelease)
        #expect(rig.probe.copies == [ready])
        await gate.release()
        await checking.value
        #expect(rig.probe.copies == [ready])
    }

    // Ломается, если внутри одного снимка имя вытесняет фактическое время добавления
    @Test
    func testSameSnapshotUsesDirectoryAdditionTimeBeforeName() async throws {
        let rig = try await WatcherRig()
        defer { rig.close() }
        try rig.watcher.start()
        await rig.watcher.scan()
        let older = try rig.addVideo(russianName)
        let newer = try rig.addVideo(englishName)
        try (older as NSURL).setResourceValue(Date(timeIntervalSince1970: 100), forKey: .addedToDirectoryDateKey)
        try (newer as NSURL).setResourceValue(Date(timeIntervalSince1970: 200), forKey: .addedToDirectoryDateKey)
        await rig.watcher.scan()
        rig.clock.seconds = 0.1
        await rig.watcher.checkPending()
        #expect(rig.probe.copies == [newer])
    }

    // Ломается при потере нового файла до базовой выборки или публикации старого файла
    @Test
    func testAutomaticDirectoryEventsAndTimerPublishRealVideo() async throws {
        let rig = try await WatcherRig()
        defer { rig.close() }
        let published = BoundedSignal()
        let errors = rig.probe
        var copies: [URL] = []
        let watcher = RecordingWatcher(
            folder: rig.folder,
            clipboardVersion: { 17 },
            publish: { url, version in
                #expect(version == 17)
                copies.append(url)
                published.signal()
                return true
            },
            onError: { errors.errors.append($0); published.signal() }
        )
        defer { watcher.stop() }
        let old = try rig.addVideo(englishName)
        try (old as NSURL).setResourceValue(Date(timeIntervalSince1970: 100), forKey: .addedToDirectoryDateKey)
        let staged = rig.root.appendingPathComponent("staged.mov")
        try FileManager.default.copyItem(at: rig.source, to: staged)
        let final = rig.folder.appendingPathComponent(russianName)
        try watcher.start()
        // Перенос до первого await не даёт базовой выборке начаться раньше события
        try FileManager.default.moveItem(at: staged, to: final)
        let completed = await published.wait(timeout: 1)
        #expect(completed)
        #expect(copies == [final])
        #expect(errors.errors.isEmpty)
    }

    // Ломается, если из одной готовой группы публикуется больше одного пути
    @Test
    func testSameSnapshotChoosesLastNameDeterministically() async throws {
        let rig = try await WatcherRig()
        defer { rig.close() }
        try rig.watcher.start()
        await rig.watcher.scan()
        let english = try rig.addVideo(englishName)
        let expected = try rig.addVideo(russianName)
        let sameAddition = Date(timeIntervalSince1970: 100)
        try (english as NSURL).setResourceValue(sameAddition, forKey: .addedToDirectoryDateKey)
        try (expected as NSURL).setResourceValue(sameAddition, forKey: .addedToDirectoryDateKey)
        await rig.watcher.scan()
        rig.clock.seconds = 0.1
        await rig.watcher.checkPending()
        #expect(rig.probe.copies == [expected])
    }

    // Ломается, если отказ publish учитывается как успешный порядок или вызывает повторы
    @Test
    func testRejectedPublicationIsNotRetried() async throws {
        let rig = try await WatcherRig()
        defer { rig.close() }
        try rig.watcher.start()
        await rig.watcher.scan()
        rig.probe.accept = false
        _ = try rig.addVideo(russianName)
        await rig.watcher.scan()
        rig.clock.seconds = 0.1
        await rig.watcher.checkPending()
        rig.probe.accept = true
        rig.clock.seconds = 0.3
        await rig.watcher.scan()
        await rig.watcher.checkPending()
        #expect(rig.probe.copies.isEmpty)
        #expect(rig.probe.detectedVersions.count == 1)
    }

    // Ломается при доставке результата после stop или копировании прежних файлов после restart
    @Test
    func testStopCancelsInFlightPublicationAndRestartBaselinesExistingFiles() async throws {
        let gate = VideoInspectionGate()
        let rig = try await WatcherRig(inspectVideo: { url in await gate.inspect(url) })
        defer { rig.close() }
        try rig.watcher.start()
        await rig.watcher.scan()
        _ = try rig.addVideo(russianName)
        await rig.watcher.scan()
        rig.clock.seconds = 0.1
        let checking = Task { await rig.watcher.checkPending() }
        await gate.waitForEntry()
        rig.watcher.stop()
        await gate.release()
        await checking.value
        try rig.watcher.start()
        await rig.watcher.scan()
        rig.clock.seconds = 1
        await rig.watcher.checkPending()
        #expect(rig.probe.copies.isEmpty)
    }
}

@MainActor
private final class BoundedSignal {
    private var signaled = false
    private var waiter: CheckedContinuation<Bool, Never>?

    func signal() {
        signaled = true
        waiter?.resume(returning: true)
        waiter = nil
    }

    func wait(timeout: TimeInterval) async -> Bool {
        if signaled { return true }
        return await withCheckedContinuation { continuation in
            waiter = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.waiter?.resume(returning: false)
                self?.waiter = nil
            }
        }
    }
}

@MainActor
private final class TestTime {
    var seconds: Double = 0
}

@MainActor
private final class PublicationProbe {
    var version = 0
    var accept = true
    var copies: [URL] = []
    var detectedVersions: [Int] = []
    var errors: [Error] = []
    var onCopy: (() -> Void)?
}

@MainActor
private final class WatcherRig {
    let root: URL
    let folder: URL
    let source: URL
    let clock = TestTime()
    let probe = PublicationProbe()
    let watcher: RecordingWatcher

    init(inspectVideo: @escaping @Sendable (URL) async -> Bool = WatcherRig.hasVideo) async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        folder = root.appendingPathComponent("watched", isDirectory: true)
        source = root.appendingPathComponent("fixture.mov")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try await VideoFixture.write(to: source)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
        let clock = clock
        let probe = probe
        watcher = RecordingWatcher(
            folder: folder,
            clipboardVersion: { probe.version },
            publish: { url, version in
                probe.detectedVersions.append(version)
                guard probe.accept else { return false }
                probe.copies.append(url)
                probe.onCopy?()
                return true
            },
            onError: { probe.errors.append($0) },
            now: { clock.seconds },
            inspectVideo: inspectVideo
        )
    }

    func addVideo(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: source, to: url)
        return url
    }

    func close() {
        watcher.stop()
        do {
            try FileManager.default.removeItem(at: root)
        } catch {
            Issue.record("Не удалось удалить временные тестовые файлы: \(error)")
        }
    }

    nonisolated static func hasVideo(_ url: URL) async -> Bool {
        await RecordingFile.hasVideo(url)
    }
}

private actor VideoInspectionGate {
    private var entered = false
    private var released = false
    private var entryWaiter: CheckedContinuation<Void, Never>?
    private var completion: CheckedContinuation<Void, Never>?

    func inspect(_ url: URL) async -> Bool {
        let hasVideo = await WatcherRig.hasVideo(url)
        if released { return hasVideo }
        await withCheckedContinuation { continuation in
            completion = continuation
            entered = true
            entryWaiter?.resume()
            entryWaiter = nil
        }
        return hasVideo
    }

    func waitForEntry() async {
        if entered { return }
        await withCheckedContinuation { entryWaiter = $0 }
    }

    func release() {
        released = true
        completion?.resume()
        completion = nil
    }
}
