import AppKit
import Testing
@testable import RecordingCore

@Suite(.serialized)
@MainActor
struct RecordingFlowTests {
    // Проверяет настоящую цепочку событий каталога без ручного scan и без общего буфера
    @Test func testThreeAtomicVideosPublishExactPathsWithNotificationsDenied() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("watched")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("fixture.mov")
        try await VideoFixture.write(to: source)
        let suite = "RecordingPathTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = NSPasteboard(name: .init(suite))
        defer { board.releaseGlobally() }
        let events = AsyncStream<Void>.makeStream()
        var copied: [String] = []
        var intervals: [Double] = []
        var appeared = ContinuousClock.now
        let publisher = PathPublisher(board: board) {
            copied.append(board.string(forType: .string) ?? "")
            let elapsed = appeared.duration(to: .now).components
            intervals.append(Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15)
            events.continuation.yield(())
        }
        var issues: [String] = []
        let startup = AppStartup(defaults: defaults, desktop: { folder }, requestNotifications: { false },
                                 registerLogin: { .enabled }, report: { issues.append($0) }, publisher: publisher)
        await startup.start()
        defer { startup.stop() }
        // Дожидаемся базового снимка перед атомарным добавлением, не заменяя реальные события
        await startup.watcher?.scan()
        var expected: [String] = []
        for index in 1...3 {
            let staged = root.appendingPathComponent("staged-\(index).mov")
            try FileManager.default.copyItem(at: source, to: staged)
            let final = folder.appendingPathComponent("Screen Recording 2026-11-22 at 7.55.39 PM \(index).mov")
            expected.append(final.path)
            appeared = .now
            try FileManager.default.moveItem(at: staged, to: final)
            try await awaitEvent(events.stream)
            #expect(board.string(forType: .string) == final.path)
            #expect(board.string(forType: .fileURL) == nil)
            #expect(copied == expected)
        }
        #expect(copied.count == 3)
        #expect(issues.count == 1)
        // Скорость — диагностическое измерение, не зависящий от нагрузки критерий корректности
        print("RecordingFlow atomic appearance → successful write, ms: \(intervals)")
    }
}
