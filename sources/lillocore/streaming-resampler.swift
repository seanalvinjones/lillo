import AVFoundation
import Foundation

/// One converter per recording, used serially by its streaming task. Apple's
/// band-limited converter preserves filter state across feeds and flushes the
/// delayed tail at the end; no independent per-chunk conversions or aliasing.
public final class StreamingResampler: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private var finished = false

    public init(inputRate: Double, outputRate: Double = 16_000) throws {
        guard inputRate.isFinite, outputRate.isFinite, (8_000...192_000).contains(inputRate),
              (8_000...192_000).contains(outputRate),
              let source = AVAudioFormat(standardFormatWithSampleRate: inputRate, channels: 1),
              let destination = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 1),
              let converter = AVAudioConverter(from: source, to: destination) else {
            throw RecordingFailure.invalidFormat
        }
        self.converter = converter; inputFormat = source; outputFormat = destination
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
    }

    public func append(_ samples: [Float]) throws -> [Float] {
        guard !finished, samples.allSatisfy({ $0.isFinite }) else { throw RecordingFailure.invalidFormat }
        guard !samples.isEmpty else { return [] }
        return try convert(samples, final: false)
    }

    public func finish() throws -> [Float] {
        guard !finished else { return [] }
        finished = true
        return try convert([], final: true)
    }

    private final class Input: @unchecked Sendable {
        let samples: [Float]
        let format: AVAudioFormat
        var offset = 0
        var held: AVAudioPCMBuffer?
        init(_ samples: [Float], _ format: AVAudioFormat) { self.samples = samples; self.format = format }
        func read(_ requested: AVAudioPacketCount, status: UnsafeMutablePointer<AVAudioConverterInputStatus>, final: Bool) -> AVAudioBuffer? {
            guard offset < samples.count else { status.pointee = final ? .endOfStream : .noDataNow; return nil }
            let count = min(Int(requested), samples.count - offset)
            guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(count)),
                  let data = buffer.floatChannelData?[0] else { status.pointee = .noDataNow; return nil }
            buffer.frameLength = UInt32(count)
            for index in 0..<count { data[index] = samples[offset + index] }
            offset += count; held = buffer; status.pointee = .haveData
            return buffer
        }
    }

    private func convert(_ samples: [Float], final: Bool) throws -> [Float] {
        let input = Input(samples, inputFormat)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 4096) else { throw RecordingFailure.invalidFormat }
        var result: [Float] = []
        while true {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { requested, state in
                input.read(requested, status: state, final: final)
            }
            if let error { throw error }
            if let data = output.floatChannelData?[0], output.frameLength > 0 {
                result.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
            }
            switch status {
            case .endOfStream, .inputRanDry: return result
            case .error: throw RecordingFailure.invalidFormat
            case .haveData:
                if output.frameLength == 0 { throw RecordingFailure.invalidFormat }
            @unknown default: throw RecordingFailure.invalidFormat
            }
        }
    }
}
