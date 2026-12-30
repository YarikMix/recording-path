import AVFoundation
import Darwin
import Foundation

struct RecordingFile: Sendable, Equatable {
    struct Identity: Sendable, Hashable {
        let device: Int32
        let inode: UInt64
        let generation: UInt32
    }

    let url: URL
    let identity: Identity
    let size: Int64
    let addedToDirectory: Double?
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int

    static func read(_ url: URL) -> RecordingFile? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return make(url, info)
    }

    private static func make(_ url: URL, _ info: stat) -> RecordingFile {
        RecordingFile(
            url: url,
            identity: Identity(
                device: info.st_dev, inode: info.st_ino, generation: info.st_gen
            ),
            size: info.st_size,
            addedToDirectory: additionTime(url),
            modifiedSeconds: info.st_mtimespec.tv_sec,
            modifiedNanoseconds: info.st_mtimespec.tv_nsec
        )
    }

    private static func additionTime(_ url: URL) -> Double? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_ADDEDTIME)
        // getattrlist упаковывает timespec сразу после четырёхбайтовой длины, без выравнивания
        return withUnsafeTemporaryAllocation(
            byteCount: 4 + MemoryLayout<timespec>.size, alignment: MemoryLayout<timespec>.alignment
        ) { bytes in
            guard getattrlist(url.path, &attributes, bytes.baseAddress, bytes.count, UInt32(FSOPT_NOFOLLOW)) == 0 else {
                return nil
            }
            let time = bytes.baseAddress!.loadUnaligned(fromByteOffset: 4, as: timespec.self)
            return Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000
        }
    }

    private static let namePattern: String = {
        let space = #"[ \u00a0\u202f]+"#
        let date = #"\d{4}-\d{2}-\d{2}"#
        let time = #"\d{1,2}\.\d{2}\.\d{2}"#
        let russian = "Запись" + space + "экрана" + space + "—" + space + date + space + "в" + space + time
        let english = "Screen" + space + "Recording" + space + date + space + "at" + space + time + "(?:" + space + "(?:AM|PM))?"
        return "\\A(?:" + russian + "|" + english + ")(?:" + space + #"\d+)?\.mov\z"#
    }()

    var matchesName: Bool {
        url.lastPathComponent.range(of: Self.namePattern, options: .regularExpression) != nil
    }

    static func hasVideo(_ url: URL) async -> Bool {
        // Дескриптор удерживает именно открытый обычный файл даже при замене пути ссылкой
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            close(descriptor)
            return false
        }
        let reader = DescriptorVideoReader(descriptor: descriptor, size: info.st_size)
        let asset = AVURLAsset(url: URL(string: "recording-file:///video.mov")!)
        asset.resourceLoader.setDelegate(reader, queue: reader.queue)
        defer { withExtendedLifetime(reader) {} }
        return await withTaskCancellationHandler {
            do {
                return try await !asset.loadTracks(withMediaType: .video).isEmpty
            } catch {
                return false
            }
        } onCancel: {
            asset.cancelLoading()
        }
    }
}

// AVFoundation не распознаёт /dev/fd как обычный URL видео
// Делегат отдаёт запрошенные диапазоны из O_NOFOLLOW-дескриптора, не открывая путь повторно
private final class DescriptorVideoReader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "RecordingCore.video")
    private let descriptor: Int32
    private let size: Int64

    init(descriptor: Int32, size: Int64) {
        self.descriptor = descriptor
        self.size = size
    }

    deinit { close(descriptor) }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let information = request.contentInformationRequest {
            information.contentType = AVFileType.mov.rawValue
            information.contentLength = size
            information.isByteRangeAccessSupported = true
        }
        if let data = request.dataRequest {
            var offset = max(data.requestedOffset, data.currentOffset)
            let remaining = max(0, size - data.requestedOffset)
            let length = data.requestsAllDataToEndOfResource ? remaining : min(remaining, Int64(data.requestedLength))
            let end = data.requestedOffset + length
            while offset < end, !request.isCancelled {
                var chunk = Data(count: Int(min(65_536, end - offset)))
                let count = chunk.withUnsafeMutableBytes { bytes in
                    pread(descriptor, bytes.baseAddress, bytes.count, offset)
                }
                guard count > 0 else {
                    request.finishLoading(with: POSIXError(.EIO))
                    return true
                }
                chunk.count = count
                data.respond(with: chunk)
                offset += Int64(count)
            }
        }
        if !request.isCancelled { request.finishLoading() }
        return true
    }
}

actor RecordingScanner {
    func snapshot(_ folder: URL) throws -> [RecordingFile] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .compactMap { RecordingFile.read(folder.appendingPathComponent($0)) }
    }

    func file(_ url: URL) -> RecordingFile? {
        RecordingFile.read(url)
    }
}
