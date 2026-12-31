import Foundation

/// The shipped Core ML preprocessor accepts 3,200...480,000 samples.
/// Keep windows at 28 seconds, below its 30-second ceiling.
/// Two seconds of shared audio lets each side decode words at a boundary.
enum SenseVoiceChunks {
    static func ranges(sampleCount: Int, window: Int = 448_000, overlap: Int = 32_000) -> [Range<Int>] {
        guard sampleCount > 0, window > overlap, overlap >= 0 else { return [] }
        var result: [Range<Int>] = [], start = 0
        while start < sampleCount {
            let end = min(sampleCount, start + window)
            result.append(start..<end)
            if end == sampleCount { break }
            start = end - overlap
        }
        return result
    }

    static func paddedInput(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty, samples.count < 3_200 else { return samples }
        return samples + Array(repeating: 0, count: 3_200 - samples.count)
    }

    static func append(_ next: String, to previous: String, maximumWords: Int = 30, maximumCharacters: Int = 80) -> String {
        let next = next.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.isEmpty else { return previous }
        guard !previous.isEmpty else { return next }
        let oldWords = previous.split(whereSeparator: \.isWhitespace)
        let newWords = next.split(whereSeparator: \.isWhitespace)
        func normalized(_ value: Substring) -> String {
            String(value).trimmingCharacters(in: .punctuationCharacters).lowercased()
        }
        let limit = min(max(0, maximumWords), oldWords.count, newWords.count)
        if limit > 0 {
            for count in stride(from: limit, through: 1, by: -1) {
                let suffix = oldWords.suffix(count).map(normalized)
                if !suffix.contains(""), suffix == newWords.prefix(count).map(normalized) {
                    let rest = newWords.dropFirst(count).joined(separator: " ")
                    let punctuation = String(newWords[count - 1].reversed().prefix { $0.unicodeScalars.allSatisfy(CharacterSet.punctuationCharacters.contains) }.reversed())
                    let endsWithPunctuation = previous.last?.unicodeScalars.allSatisfy(CharacterSet.punctuationCharacters.contains) ?? false
                    let joined = previous + (endsWithPunctuation ? "" : punctuation)
                    return rest.isEmpty ? joined : joined + " " + rest
                }
            }
        }
        // Scripts without spaces need character overlap instead of word overlap.
        // An earlier join may already have added a space, so look at the edge itself.
        let unspaced: (Character?) -> Bool = { $0?.unicodeScalars.first.map { (0x0E00...0x0EFF).contains($0.value) || (0x3040...0x9FFF).contains($0.value) } ?? false }
        if oldWords.count == 1 && newWords.count == 1 || unspaced(previous.last) && unspaced(next.first) {
            let old = Array(previous), new = Array(next), limit = min(max(0, maximumCharacters), previous.count, next.count)
            if limit >= 2 {
                for count in stride(from: limit, through: 2, by: -1) {
                    if old.suffix(count).elementsEqual(new.prefix(count)) { return previous + String(new.dropFirst(count)) }
                }
            }
        }
        return previous + " " + next
    }
}

/// SenseVoice language embeddings, matching transcribe-rs 0.3.8's SenseVoice
/// metadata fallback (src/onnx/sense_voice/mod.rs). Script variants share zh.
enum SenseVoiceLanguage {
    static func token(_ code: String?) -> Int32 {
        switch code?.lowercased() {
        case "zh", "zh-hans", "zh-hant": 3
        case "en": 4
        case "yue": 7
        case "ja": 11
        case "ko": 12
        default: 0
        }
    }
}
