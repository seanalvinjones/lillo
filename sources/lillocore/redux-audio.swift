import AVFoundation
import Foundation

/// Streams a preserved recording into Redux's 16 kHz mono Float32 format.
/// Memory use is bounded regardless of meeting length; original audio is untouched.
public enum ReduxAudio {
    public struct EmptyRecording: LocalizedError {
        public var errorDescription: String? { "No audio recorded." }
    }

    // AVAudioConverter invokes this input callback synchronously. The context
    // never escapes a single conversion and has no concurrent users.
    private final class InputContext: @unchecked Sendable {
        let source: AVAudioFile
        let buffer: AVAudioPCMBuffer
        let endFrame: AVAudioFramePosition
        var failure: (any Error)?
        init(source: AVAudioFile, buffer: AVAudioPCMBuffer, endFrame: AVAudioFramePosition) {
            self.source = source; self.buffer = buffer; self.endFrame = endFrame
        }
    }
    public static func prepare(recording: URL, destination: URL, startTime: Double = 0, duration: Double? = nil) throws -> Int {
        let source = try AVAudioFile(forReading: recording)
        guard startTime.isFinite, startTime >= 0, duration.map({ $0.isFinite && $0 > 0 }) ?? true else { throw RecordingFailure.invalidFormat }
        let rate = source.processingFormat.sampleRate
        let start = AVAudioFramePosition(min(Double(source.length), startTime * rate))
        let end = duration.map { AVAudioFramePosition(min(Double(source.length), Double(start) + $0 * rate)) } ?? source.length
        guard end > start else { throw EmptyRecording() }
        source.framePosition = start
        guard let target = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let converter = AVAudioConverter(from: source.processingFormat, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 8192),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4096) else {
            throw RecordingFailure.invalidFormat
        }
        // Exclusive creation prevents accidentally truncating any existing recording.
        let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        let context = InputContext(source: source, buffer: input, endFrame: end)
        var count = 0
        while true {
            try Task.checkCancellation()
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { requested, state in
                do {
                    guard context.source.framePosition < context.endFrame else {
                        state.pointee = .endOfStream
                        return nil
                    }
                    let remaining = AVAudioFrameCount(min(Int64(UInt32.max), context.endFrame - context.source.framePosition))
                    try context.source.read(into: context.buffer, frameCount: min(requested, context.buffer.frameCapacity, remaining))
                    state.pointee = context.buffer.frameLength == 0 ? .endOfStream : .haveData
                    return context.buffer.frameLength == 0 ? nil : context.buffer
                } catch {
                    context.failure = error
                    state.pointee = .endOfStream
                    return nil
                }
            }
            if let failure = context.failure { throw failure }
            if let conversionError { throw conversionError }
            if output.frameLength > 0, let samples = output.floatChannelData?[0] {
                try handle.write(contentsOf: Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Float>.size))
                count += Int(output.frameLength)
            }
            if status == .endOfStream { break }
            if status == .error || (output.frameLength == 0 && status != .inputRanDry) {
                throw RecordingFailure.invalidFormat
            }
        }
        guard count > 0 else { throw EmptyRecording() }
        // ASR requires 300 ms at 16 kHz. Preserve short utterances; pad only
        // the inference copy, never the original recording or capture duration.
        if count < 4800 {
            try handle.write(contentsOf: Data(count: (4800 - count) * MemoryLayout<Float>.size))
            count = 4800
        }
        try handle.synchronize()
        return count
    }
}
