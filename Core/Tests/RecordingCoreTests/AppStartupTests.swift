import AppKit
import Testing
@testable import RecordingCore

@Suite(.serialized)
@MainActor
struct AppStartupTests {
    @Test func testLoginRegistrationOnlyOnceAcrossRelaunchAndRepeatedStart() async throws {
        let rig = try StartupRig()
        defer { rig.close() }
        var registrations = 0
        let make = {
            AppStartup(defaults: rig.defaults, desktop: { rig.folder }, requestNotifications: { true },
                       registerLogin: { registrations += 1; return .enabled }, report: { _ in }, publisher: rig.publisher)
        }
        let first = make()
        await first.start()
        await first.start()
        first.stop()
        let second = make()
        await second.start()
        second.stop()
        #expect(registrations == 1)
        #expect(rig.defaults.bool(forKey: "didRequestLoginItem"))
    }

    @Test func testAccessDeniedDoesNotWatchOrRegister() async throws {
        let rig = try StartupRig()
        defer { rig.close() }
        var registrations = 0
        var issues: [String] = []
        let startup = AppStartup(defaults: rig.defaults, desktop: { throw StartupFailure.denied },
                                 requestNotifications: { true }, registerLogin: { registrations += 1; return .enabled },
                                 report: { issues.append($0) }, publisher: rig.publisher)
        await startup.start()
        #expect(!startup.isWatching)
        #expect(registrations == 0)
        #expect(issues.count == 1)
        startup.stop()
    }

    @Test func testNotificationAndLoginDenialKeepWatcherRunningWithoutRetry() async throws {
        let rig = try StartupRig()
        defer { rig.close() }
        var registrations = 0
        var issues: [String] = []
        let make = {
            AppStartup(defaults: rig.defaults, desktop: { rig.folder }, requestNotifications: { false },
                       registerLogin: { registrations += 1; throw StartupFailure.denied },
                       report: { issues.append($0) }, publisher: rig.publisher)
        }
        let first = make()
        await first.start()
        #expect(first.isWatching)
        first.stop()
        let second = make()
        await second.start()
        #expect(second.isWatching)
        #expect(registrations == 1)
        #expect(issues.count == 3)
        second.stop()
        #expect(!second.isWatching)
    }

    @Test func testApprovalRequiredIsExplainedWithoutStopping() async throws {
        let rig = try StartupRig()
        defer { rig.close() }
        var issues: [String] = []
        let startup = AppStartup(defaults: rig.defaults, desktop: { rig.folder }, requestNotifications: { true },
                                 registerLogin: { .requiresApproval }, report: { issues.append($0) }, publisher: rig.publisher)
        await startup.start()
        #expect(startup.isWatching)
        #expect(issues.count == 1)
        startup.stop()
    }

    @Test func testDirectoryLossStopsAndReports() async throws {
        let rig = try StartupRig()
        defer { rig.close() }
        let events = AsyncStream<Void>.makeStream()
        let startup = AppStartup(defaults: rig.defaults, desktop: { rig.folder }, requestNotifications: { true },
                                 registerLogin: { .enabled }, report: { _ in events.continuation.yield(()) }, publisher: rig.publisher)
        await startup.start()
        try FileManager.default.removeItem(at: rig.folder)
        try await awaitEvent(events.stream)
        #expect(!startup.isWatching)
        startup.stop()
    }
}

@MainActor
private final class StartupRig {
    let folder: URL
    let suite = "RecordingPathTests-\(UUID())"
    let defaults: UserDefaults
    let board: NSPasteboard
    let publisher: PathPublisher
    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: suite)!
        board = NSPasteboard(name: .init(suite))
        publisher = PathPublisher(board: board, notify: {})
    }
    func close() {
        board.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
}

private enum StartupFailure: Error { case denied }

func awaitEvent(_ stream: AsyncStream<Void>) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
            for await _ in stream { return }
            throw EventTimeout.expired
        }
        group.addTask {
            try await Task.sleep(for: .seconds(5))
            throw EventTimeout.expired
        }
        defer { group.cancelAll() }
        try await group.next()
    }
}
private enum EventTimeout: Error { case expired }
