import AVFoundation
import Foundation

public actor LatestPreviewQueue<Element: Sendable> {
    private var pending: Element?
    public init() {}
    public func submit(_ value: Element) { pending = value }
    public func take() -> Element? {
        defer { pending = nil }
        return pending
    }
    public var count: Int { pending == nil ? 0 : 1 }
}

public struct AudioPreviewSnapshot: Sendable {
    public let samples: [Float]
    public let sampleRate: Double
    public let startFrame: Int64
    public let endFrame: Int64
    public func write(to url: URL) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { throw RecordingFailure.invalidFormat }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { buffer.floatChannelData![0].update(from: base, count: source.count) }
        }
        let archive = try AudioArchive(url: url, format: format)
        archive.append(buffer); _ = try archive.finish()
    }
}

/// A bounded rolling preview, independent from the complete durable recording.
public final class RollingAudioPreview: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Float] = []
    private var rate = 0.0
    private var total: Int64 = 0
    private var lastSpeech: Int64 = 0
    public init() {}
    public func reset(sampleRate: Double, seconds: Double = 8) {
        lock.lock(); defer { lock.unlock() }
        rate = sampleRate; total = 0; lastSpeech = 0
        guard sampleRate.isFinite, sampleRate > 0, seconds.isFinite, seconds > 0 else {
            rate = 0; storage = []; return
        }
        storage = Array(repeating: 0, count: Int(min(2_304_000, max(1, sampleRate * seconds))))
    }
    public func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !storage.isEmpty, let channels = buffer.floatChannelData else { return }
        let channelCount = Int(buffer.format.channelCount)
        for frame in 0..<Int(buffer.frameLength) {
            var value: Float = 0
            for channel in 0..<channelCount {
                value += buffer.format.isInterleaved ? channels[0][frame * channelCount + channel] : channels[channel][frame]
            }
            value /= Float(channelCount)
            storage[Int(total % Int64(storage.count))] = value
            total += 1
            if abs(value) > 0.002 { lastSpeech = total }
        }
    }
    public func snapshot() -> AudioPreviewSnapshot? {
        lock.lock(); defer { lock.unlock() }
        guard rate > 0, lastSpeech > 0, !storage.isEmpty,
              Double(total) >= rate * 0.4, Double(total - lastSpeech) < rate * 1.5 else { return nil }
        let count = min(Int64(storage.count), total), first = total - count
        let offset = Int(first % Int64(storage.count))
        let part = min(Int(count), storage.count - offset)
        var samples = Array(storage[offset..<(offset + part)])
        if part < Int(count) { samples.append(contentsOf: storage[0..<(Int(count) - part)]) }
        return AudioPreviewSnapshot(samples: samples, sampleRate: rate, startFrame: first, endFrame: total)
    }

    /// Return every retained frame since the cursor, including silence. A nil
    /// result means the cursor fell behind the bounded buffer or is invalid;
    /// callers must abandon streaming and use the complete audio archive.
    public func frames(after cursor: Int64) -> AudioPreviewSnapshot? {
        lock.lock(); defer { lock.unlock() }
        guard rate > 0, !storage.isEmpty, cursor >= 0, cursor <= total,
              total - cursor <= Int64(storage.count) else { return nil }
        let count = Int(total - cursor)
        let offset = Int(cursor % Int64(storage.count))
        let first = min(count, storage.count - offset)
        var samples = Array(storage[offset..<(offset + first)])
        if first < count { samples.append(contentsOf: storage[0..<(count - first)]) }
        return AudioPreviewSnapshot(samples: samples, sampleRate: rate, startFrame: cursor, endFrame: total)
    }
}

public struct LiveTranscript: Sendable {
    public static let wordLimit = 256
    public private(set) var text = ""
    private var previousEnd: Int64 = 0
    public init() {}
    public mutating func update(_ recognized: String, startFrame: Int64, endFrame: Int64) -> String {
        guard endFrame >= previousEnd else { return text }
        let next = recognized.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !next.isEmpty else { return text }
        if startFrame == 0 || text.isEmpty {
            text = next.suffix(Self.wordLimit).joined(separator: " "); previousEnd = endFrame; return text
        }
        let old = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let normalize: (String) -> String = { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let limit = min(old.count, next.count)
        if limit >= 2 {
            for size in stride(from: limit, through: 2, by: -1) {
                if old.suffix(size).map(normalize) == next.prefix(size).map(normalize) {
                    text = (old + next.dropFirst(size)).suffix(Self.wordLimit).joined(separator: " ")
                    previousEnd = endFrame; return text
                }
            }
        }
        if startFrame >= previousEnd { text = (old + next).suffix(Self.wordLimit).joined(separator: " "); previousEnd = endFrame }
        return text
    }
}
