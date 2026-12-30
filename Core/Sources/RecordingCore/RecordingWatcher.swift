import Darwin
import Dispatch
import Foundation
import OSLog

@MainActor
public final class RecordingWatcher {
    private static let logger = Logger(subsystem: "com.yarikmix.RecordingPath", category: "RecordingWatcher")

    private struct Key: Hashable {
        let url: URL
        let identity: RecordingFile.Identity
        init(_ file: RecordingFile) { url = file.url; identity = file.identity }
    }

    private struct PublicationOrder {
        let addedAt: Double
        let name: String
    }

    private struct Candidate {
        var file: RecordingFile
        let discovered: Double
        var stableSince: Double
        let order: PublicationOrder
        let clipboardVersion: Int
        var inspecting = false
    }

    private let folder: URL
    private let clipboardVersion: @MainActor () -> Int
    private let publish: @MainActor (URL, Int) -> Bool
    private let onError: @MainActor (Error) -> Void
    private let now: @MainActor () -> Double
    private let inspectVideo: @Sendable (URL) async -> Bool
    private let scanner = RecordingScanner()
    private var source: (any DispatchSourceFileSystemObject)?
    private var startup: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var publication: Task<Void, Never>?
    private var ready: [Key: Candidate] = [:]
    private var wallTimeOffset: Double = 0
    private var checks: [UUID: (deadline: Double, task: Task<Void, Never>)] = [:]
    private var seen: Set<Key> = []
    private var consumed: Set<RecordingFile.Identity> = []
    private var pending: [Key: Candidate] = [:]
    private var generation: UInt64 = 0
    private var scanNumber: UInt64 = 0
    private var appliedScan: UInt64 = 0
    private var lastSuccess: PublicationOrder?
    private var running = false

    public convenience init(
        folder: URL,
        clipboardVersion: @escaping @MainActor () -> Int,
        publish: @escaping @MainActor (URL, Int) -> Bool,
        onError: @escaping @MainActor (Error) -> Void
    ) {
        self.init(
            folder: folder, clipboardVersion: clipboardVersion, publish: publish, onError: onError,
            now: { ProcessInfo.processInfo.systemUptime }, inspectVideo: RecordingFile.hasVideo
        )
    }

    init(
        folder: URL,
        clipboardVersion: @escaping @MainActor () -> Int,
        publish: @escaping @MainActor (URL, Int) -> Bool,
        onError: @escaping @MainActor (Error) -> Void,
        now: @escaping @MainActor () -> Double,
        inspectVideo: @escaping @Sendable (URL) async -> Bool
    ) {
        self.folder = folder
        self.clipboardVersion = clipboardVersion
        self.publish = publish
        self.onError = onError
        self.now = now
        self.inspectVideo = inspectVideo
    }

    public func start() throws {
        guard !running else { return }
        let observationStarted = Date().timeIntervalSince1970
        let descriptor = open(folder.path, O_EVTONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw WatchError.cannotOpenFolder }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            close(descriptor)
            throw WatchError.cannotOpenFolder
        }
        running = true
        wallTimeOffset = observationStarted - now()
        generation &+= 1
        let currentGeneration = generation
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete, .revoke], queue: .main
        )
        self.source = source
        source.setCancelHandler { close(descriptor) }
        source.setEventHandler { [weak self, weak source] in
            let flags = source?.data ?? []
            Task { @MainActor [weak self] in
                guard let self, self.running, self.generation == currentGeneration else { return }
                if !flags.intersection([.rename, .delete, .revoke]).isEmpty {
                    self.fail(WatchError.observationLost)
                } else {
                    await self.scan()
                }
            }
        }
        // Базовая выборка подавляет только файлы, добавленные до начала наблюдения
        startup = Task { [weak self] in
            guard let self else { return }
            do {
                let baseline = try await self.scanner.snapshot(self.folder)
                guard self.running, self.generation == currentGeneration else { return }
                let existing = baseline.filter { ($0.addedToDirectory ?? -.infinity) < observationStarted }
                self.seen = Set(existing.map(Key.init))
                self.consumed = Set(existing.filter(\.matchesName).map(\.identity))
                source.activate()
            } catch {
                source.activate()
                if self.generation == currentGeneration { self.fail(error) }
            }
        }
        Task { [weak self] in await self?.scan() }
    }

    public func stop() {
        running = false
        generation &+= 1
        startup?.cancel()
        startup = nil
        timer?.cancel()
        timer = nil
        publication?.cancel()
        publication = nil
        ready.removeAll()
        for check in checks.values { check.task.cancel() }
        checks.removeAll()
        // Отменяемый источник должен быть активирован даже при остановке во время базовой выборки
        if let source {
            source.activate()
            source.cancel()
        }
        source = nil
        pending.removeAll()
        seen.removeAll()
        consumed.removeAll()
        lastSuccess = nil
    }

    func scan() async {
        await startup?.value
        guard running else { return }
        let currentGeneration = generation
        scanNumber &+= 1
        let number = scanNumber
        do {
            let files = try await scanner.snapshot(folder)
            guard running, generation == currentGeneration, number > appliedScan else { return }
            appliedScan = number
            let timestamp = now()
            for file in files where file.matchesName {
                let key = Key(file)
                guard seen.insert(key).inserted, consumed.insert(file.identity).inserted else { continue }
                pending[key] = Candidate(
                    file: file, discovered: timestamp, stableSince: timestamp,
                    order: PublicationOrder(
                        addedAt: file.addedToDirectory ?? timestamp + wallTimeOffset,
                        name: file.url.lastPathComponent
                    ),
                    clipboardVersion: clipboardVersion()
                )
            }
            scheduleChecks()
        } catch {
            if running, generation == currentGeneration { fail(error) }
        }
    }

    func checkPending() async {
        guard running else { return }
        let currentGeneration = generation
        var ready: [(Key, Candidate)] = []
        for (key, candidate) in pending {
            if now() - candidate.discovered >= 5 {
                pending.removeValue(forKey: key)
                continue
            }
            guard !candidate.inspecting else { continue }
            let actual = await scanner.file(candidate.file.url)
            guard running, generation == currentGeneration else { return }
            guard let current = pending[key], !current.inspecting else { continue }
            guard let actual, actual.identity == current.file.identity else {
                pending.removeValue(forKey: key)
                continue
            }
            if actual != current.file {
                pending[key]?.file = actual
                pending[key]?.stableSince = now()
                continue
            }
            guard actual.size > 0, now() - current.stableSince >= 0.1 else { continue }
            pending[key]?.inspecting = true
            ready.append((key, current))
        }
        guard !ready.isEmpty else { return }
        let inspectVideo = inspectVideo
        await withTaskGroup(of: (Int, Bool).self) { group in
            for (index, item) in ready.enumerated() {
                group.addTask { (index, await inspectVideo(item.1.file.url)) }
            }
            for await (index, hasVideo) in group {
                guard running, generation == currentGeneration else { group.cancelAll(); return }
                let (key, candidate) = ready[index]
                if await isStillStable(key, candidate, generation: currentGeneration) {
                    if hasVideo {
                        self.ready[key] = candidate
                        schedulePublication()
                    } else {
                        pending[key]?.inspecting = false
                    }
                }
            }
        }
        guard running, generation == currentGeneration else { return }
        await publication?.value
    }

    private func isStillStable(_ key: Key, _ candidate: Candidate, generation expectedGeneration: UInt64) async -> Bool {
        let actual = await scanner.file(candidate.file.url)
        guard running, generation == expectedGeneration, pending[key] != nil else { return false }
        guard now() - candidate.discovered < 5, let actual, actual.identity == candidate.file.identity else {
            pending.removeValue(forKey: key)
            return false
        }
        if actual != candidate.file {
            pending[key]?.file = actual
            pending[key]?.stableSince = now()
            pending[key]?.inspecting = false
            return false
        }
        return true
    }

    private func schedulePublication() {
        guard publication == nil else { return }
        let currentGeneration = generation
        publication = Task { [weak self] in
            // Короткое ограниченное объединение готовых результатов не ждёт медленную инспекцию
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
            guard let self, self.running, self.generation == currentGeneration else { return }
            while !self.ready.isEmpty, self.running, self.generation == currentGeneration {
                await self.publishReady()
            }
            if self.generation == currentGeneration { self.publication = nil }
        }
    }

    private func publishReady() async {
        let currentGeneration = generation
        let completed = ready.sorted { isLater($0.value.order, than: $1.value.order) }
        ready.removeAll(keepingCapacity: true)
        var published = false
        for (key, candidate) in completed {
            guard await isStillStable(key, candidate, generation: currentGeneration) else { continue }
            pending.removeValue(forKey: key)
            if let lastSuccess, !isLater(candidate.order, than: lastSuccess) { continue }
            if !published {
                if publish(candidate.file.url, candidate.clipboardVersion) {
                    lastSuccess = candidate.order
                    let elapsedMilliseconds = (now() - candidate.discovered) * 1_000
                    Self.logger.info("Путь успешно скопирован за \(elapsedMilliseconds, privacy: .public) мс после обнаружения")
                }
                published = true
            }
        }
    }

    private func isLater(_ first: PublicationOrder, than second: PublicationOrder) -> Bool {
        if first.addedAt != second.addedAt { return first.addedAt > second.addedAt }
        return first.name > second.name
    }

    private func scheduleChecks() {
        guard timer == nil, !pending.isEmpty else { return }
        let currentGeneration = generation
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
                guard let self, self.running, self.generation == currentGeneration else { break }
                for (id, check) in self.checks where self.now() >= check.deadline {
                    check.task.cancel()
                    self.checks.removeValue(forKey: id)
                }
                if let deadline = self.pending.values.map({ $0.discovered + 5 }).min() {
                    let id = UUID()
                    let task = Task { [weak self] in
                        await self?.checkPending()
                        self?.checks.removeValue(forKey: id)
                    }
                    self.checks[id] = (deadline, task)
                }
                if self.pending.isEmpty { break }
            }
            if self?.generation == currentGeneration { self?.timer = nil }
        }
    }

    private func fail(_ error: Error) {
        stop()
        onError(error)
    }

    private enum WatchError: LocalizedError {
        case cannotOpenFolder, observationLost
        var errorDescription: String? {
            switch self {
            case .cannotOpenFolder: "Не удалось открыть папку для наблюдения"
            case .observationLost: "Наблюдение за папкой прервано"
            }
        }
    }
}
