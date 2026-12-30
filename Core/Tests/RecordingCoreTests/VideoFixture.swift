import AVFoundation
import CoreVideo
import Foundation

// Небольшой настоящий MOV без звуковой дорожки, пригодный для общих тестов библиотеки
// Каждый вызов пишет только в явно переданный тестом временный URL
enum VideoFixture {
    static func write(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 16,
            AVVideoHeightKey: 16
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                kCVPixelBufferWidthKey as String: 16,
                kCVPixelBufferHeightKey as String: 16
            ]
        )
        guard writer.canAdd(input) else { throw FixtureError.cannotAddVideo }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? FixtureError.cannotStart }
        writer.startSession(atSourceTime: .zero)

        var buffer: CVPixelBuffer?
        let result = CVPixelBufferCreate(
            kCFAllocatorDefault, 16, 16, kCVPixelFormatType_32ARGB, nil, &buffer
        )
        guard result == kCVReturnSuccess, let buffer else { throw FixtureError.cannotCreateFrame }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, 0, CVPixelBufferGetDataSize(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        // На время отправки кадра объекты переданы одной очереди, после continuation отправка завершена
        let submission = FrameSubmission(buffer: buffer, writer: writer, input: input, adaptor: adaptor)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let queue = DispatchQueue(label: "RecordingCoreTests.video")
            input.requestMediaDataWhenReady(on: queue) {
                guard !submission.finished, submission.input.isReadyForMoreMediaData else { return }
                submission.finished = true
                guard submission.adaptor.append(submission.buffer, withPresentationTime: .zero) else {
                    submission.input.markAsFinished()
                    continuation.resume(throwing: submission.writer.error ?? FixtureError.cannotAppend)
                    return
                }
                submission.input.markAsFinished()
                continuation.resume()
            }
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? FixtureError.cannotFinish
        }
    }

    private final class FrameSubmission: @unchecked Sendable {
        let buffer: CVPixelBuffer
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        var finished = false

        init(buffer: CVPixelBuffer, writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor) {
            self.buffer = buffer
            self.writer = writer
            self.input = input
            self.adaptor = adaptor
        }
    }

    private enum FixtureError: Error {
        case cannotAddVideo, cannotStart, cannotCreateFrame, cannotAppend, cannotFinish
    }
}
