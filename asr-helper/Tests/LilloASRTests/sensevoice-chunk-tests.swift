import Testing
import FluidAudio
@testable import lillo_asr

struct SenseVoiceChunkTests {
    @Test func languageTokensMatchSenseVoiceAndNormalizeChineseScripts() {
        for (code, token) in [("auto", 0), ("zh", 3), ("zh-Hans", 3), ("zh-Hant", 3), ("en", 4), ("yue", 7), ("ja", 11), ("ko", 12)] {
            #expect(SenseVoiceLanguage.token(code) == Int32(token))
        }
        #expect(SenseVoiceLanguage.token(nil) == 0)
        #expect(SenseVoiceLanguage.token("unsupported") == 0)
        #expect(SenseVoiceLanguage.token("EN") == 4)
    }

    @Test func nativeCacheNamesMatchPinnedHelperContract() {
        #expect(Repo.parakeetV3.folderName == "parakeet-tdt-0.6b-v3")
        #expect(Repo.parakeetRedux.folderName == "parakeet-redux")
        #expect(Repo.senseVoiceSmall.folderName == "sensevoice-small")
    }

    @Test func longAudioHasNoGapsOrTruncationAcrossTwentyLengths() {
        for count in 1...20 {
            let length = count * 160_000 + 19
            let ranges = SenseVoiceChunks.ranges(sampleCount: length)
            #expect(ranges.first?.lowerBound == 0)
            #expect(ranges.last?.upperBound == length)
            #expect(ranges.allSatisfy { $0.count <= 448_000 && !$0.isEmpty })
            for pair in zip(ranges, ranges.dropFirst()) {
                #expect(pair.0.upperBound - pair.1.lowerBound == 32_000)
                #expect(pair.1.upperBound > pair.0.upperBound)
            }
        }
        #expect(SenseVoiceChunks.ranges(sampleCount: 0).isEmpty)
        #expect(SenseVoiceChunks.ranges(sampleCount: 5, window: 2, overlap: 2).isEmpty)
    }
    @Test func shortTailsMeetCoreMLPreprocessorMinimumWithoutChangingSpeech() {
        for count in [1, 19, 3199, 3200, 4800] {
            let speech = Array(repeating: Float(0.25), count: count)
            let padded = SenseVoiceChunks.paddedInput(speech)
            #expect(padded.count == max(3200, count))
            #expect(Array(padded.prefix(count)) == speech)
            #expect(padded.dropFirst(count).allSatisfy { $0 == 0 })
        }
        #expect(SenseVoiceChunks.paddedInput([]).isEmpty)
    }
    @Test func overlapBudgetDoesNotEraseIntentionalRepeatedSentences() {
        let sentence = "the blue notebook is on the desk we will review the meeting notes tomorrow morning"
        #expect(SenseVoiceChunks.append(sentence, to: sentence, maximumWords: 8) == sentence + " " + sentence)
        #expect(SenseVoiceChunks.append("tomorrow morning then lunch", to: sentence, maximumWords: 4) == sentence + " then lunch")
        #expect(SenseVoiceChunks.append("repeat", to: "repeat", maximumWords: 0, maximumCharacters: 0) == "repeat repeat")
    }
    @Test func sharedWordsAndUnspacedTextMergeWithoutDroppingNewContent() {
        #expect(SenseVoiceChunks.append("ON the desk. Next sentence.", to: "The notebook is on the desk") == "The notebook is on the desk. Next sentence.")
        #expect(SenseVoiceChunks.append("new words", to: "old words") == "old words new words")
        #expect(SenseVoiceChunks.append("  ", to: "keep") == "keep")
        #expect(SenseVoiceChunks.append("你好世界今天", to: "早上你好世界") == "早上你好世界今天")
        #expect(SenseVoiceChunks.append("hello", to: "") == "hello")
    }
}
