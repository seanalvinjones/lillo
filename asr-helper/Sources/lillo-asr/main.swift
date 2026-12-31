import Darwin
import CoreML
import FluidAudio
import Foundation

private struct Request: Decodable {
    let operation: String
    let audioPath: String?
    let language: String?

    enum CodingKeys: String, CodingKey {
        case operation, language
        case audioPath = "audio_path"
    }
}

private struct Response: Encodable {
    let ready: Bool?
    let text: String?
    let error: String?
    var turns: [SpeakerTurn]? = nil
    var progress: PreparationProgress? = nil
}

private struct PreparationProgress: Encodable, Equatable {
    let phase: String
    var completed: Int? = nil
    var total: Int? = nil
}

private struct SpeakerTurn: Encodable {
    let speaker: String
    let start: Double
    let end: Double
    let quality: Double
}

private final class ResponseWriter: @unchecked Sendable {
    static let shared = ResponseWriter()
    private let lock = NSLock()
    private let output: FileHandle
    private init() {
        // Reserve the protocol pipe before Core ML can emit diagnostics to stdout.
        // Redirect its C/C++ writes as well as Swift print calls to stderr.
        let protocolFD = dup(STDOUT_FILENO)
        guard protocolFD >= 0 else { exit(1) }
        output = FileHandle(fileDescriptor: protocolFD, closeOnDealloc: true)
        guard dup2(STDERR_FILENO, STDOUT_FILENO) >= 0 else { exit(1) }
    }
    private var lastProgress: PreparationProgress?
    func send(_ response: Response) {
        lock.lock()
        defer { lock.unlock() }
        if let progress = response.progress {
            guard progress != lastProgress else { return }
            lastProgress = progress
        } else { lastProgress = nil }
        guard let data = try? JSONEncoder().encode(response) else { return }
        do { try output.write(contentsOf: data + Data([0x0A])) }
        catch { exit(1) }
    }
}

private func send(_ response: Response) { ResponseWriter.shared.send(response) }

@main
private struct LilloASR {
    static func main() async {
        _ = ResponseWriter.shared
        do {
            guard let modelPath = ProcessInfo.processInfo.environment["LILLO_REDUX_MODEL_DIR"] else {
                throw NSError(domain: "LilloRedux", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "LILLO_REDUX_MODEL_DIR is missing"
                ])
            }
            pinModels(at: URL(fileURLWithPath: modelPath, isDirectory: true))
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .cpuAndGPU
            let variant = ProcessInfo.processInfo.environment["LILLO_ASR_VARIANT"] ?? "redux"
            if variant == "diarizer" {
                // On the GPU, macOS 27.2 returns two rows per voice from this model
                // and every speaker request fails.
                configuration.computeUnits = .cpuAndNeuralEngine
                try await diarize(directory: URL(fileURLWithPath: modelPath, isDirectory: true), configuration: configuration)
                return
            }
            if variant == "sensevoice" {
                try await senseVoice(directory: URL(fileURLWithPath: modelPath, isDirectory: true))
                return
            }
            guard variant == "redux" || variant == "v3" || variant == "v2" else {
                throw NSError(domain: "LilloASR", code: 4, userInfo: [NSLocalizedDescriptionKey: "Unsupported model variant"])
            }
            let version: AsrModelVersion = variant == "v3" ? .v3 : variant == "v2" ? .v2 : .redux
            let progressHandler: ProgressHandler?
            if ProcessInfo.processInfo.environment["LILLO_ASR_PROGRESS"] == "1" {
                progressHandler = { update in
                    let progress: PreparationProgress
                    switch update.phase {
                    case .listing: progress = PreparationProgress(phase: "checking")
                    case .downloading(let completed, let total):
                        progress = PreparationProgress(phase: "downloading", completed: completed, total: total)
                    case .compiling: progress = PreparationProgress(phase: "preparing")
                    }
                    send(Response(ready: nil, text: nil, error: nil, progress: progress))
                }
            } else { progressHandler = nil }
            let models = try await AsrModels.downloadAndLoad(
                to: URL(fileURLWithPath: modelPath, isDirectory: true),
                configuration: configuration,
                version: version,
                encoderComputeUnits: .cpuAndGPU,
                progressHandler: progressHandler
            )
            let manager = AsrManager(models: models)
            send(Response(ready: true, text: nil, error: nil))

            while let line = readLine() {
                do {
                    let request = try JSONDecoder().decode(Request.self, from: Data(line.utf8))
                    if request.operation == "close" { return }
                    guard request.operation == "transcribe", let audioPath = request.audioPath else {
                        throw NSError(domain: "LilloRedux", code: 2, userInfo: [
                            NSLocalizedDescriptionKey: "Invalid helper request"
                        ])
                    }
                    let data = try Data(contentsOf: URL(fileURLWithPath: audioPath))
                    guard data.count.isMultiple(of: MemoryLayout<Float>.size) else {
                        throw NSError(domain: "LilloRedux", code: 3, userInfo: [
                            NSLocalizedDescriptionKey: "Invalid float audio"
                        ])
                    }
                    let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                    var decoderState = TdtDecoderState.make(
                        decoderLayers: await manager.decoderLayerCount
                    )
                    let result = try await manager.transcribe(samples, decoderState: &decoderState)
                    send(Response(ready: nil, text: result.text, error: nil))
                } catch {
                    send(Response(ready: nil, text: nil, error: error.localizedDescription))
                }
            }
        } catch {
            send(Response(ready: false, text: nil, error: error.localizedDescription))
        }
    }

    /// Exact, reviewed model versions: a later change to the public repository
    /// cannot reach this Mac without a new Lillo release. The speaker model is
    /// already pinned by FluidAudio. Models downloaded before pinning carry no
    /// marker and keep working offline, so they are left as they are.
    private static func pinModels(at directory: URL) {
        let files = FileManager.default
        guard !files.fileExists(atPath: directory.path)
            || files.fileExists(atPath: directory.appendingPathComponent(".fluidaudio-revision").path)
            || (try? files.contentsOfDirectory(atPath: directory.path).contains { $0.hasSuffix(".mlmodelc") }) != true else { return }
        ModelRegistry.revisionOverrides = [
            "FluidInference/parakeet-redux-coreml": "8c5ef97a29cd120dc76b354b3f22b7fec3b486f9",
            "FluidInference/parakeet-tdt-0.6b-v2-coreml": "ee09c569f73759e6d44c9bd16766f477b2b36d39",
            "FluidInference/parakeet-tdt-0.6b-v3-coreml": "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe",
            "FluidInference/sensevoice-small-coreml": "74bdbe74b2258f25b5400db72f6cbfbef7c74ded"
        ]
    }

    private static func senseVoice(directory: URL) async throws {
        let requestedPrecision = ProcessInfo.processInfo.environment["LILLO_SENSEVOICE_PRECISION"] ?? "int8"
        guard let precision = SenseVoiceEncoderPrecision(rawValue: requestedPrecision) else { throw CocoaError(.featureUnsupported) }
        // The caller supplies the final model directory, as for Redux and V3.
        guard directory.lastPathComponent == Repo.senseVoiceSmall.folderName else { throw CocoaError(.fileReadInvalidFileName) }
        let cache = directory
        let reportProgress = ProcessInfo.processInfo.environment["LILLO_ASR_PROGRESS"] == "1"
        if reportProgress { send(Response(ready: nil, text: nil, error: nil, progress: PreparationProgress(phase: "checking"))) }
        if !SenseVoiceModels.modelsExist(at: cache, precision: precision) {
            let handler: ProgressHandler?
            if reportProgress { handler = { update in
                let progress: PreparationProgress
                switch update.phase {
                case .listing: progress = PreparationProgress(phase: "checking")
                case .downloading(let completed, let total): progress = PreparationProgress(phase: "downloading", completed: completed, total: total)
                case .compiling: progress = PreparationProgress(phase: "preparing")
                }
                send(Response(ready: nil, text: nil, error: nil, progress: progress))
            } } else { handler = nil }
            try await ModelHub.download(.senseVoiceSmall, to: cache.deletingLastPathComponent(), variant: precision.rawValue, progressHandler: handler)
        }
        if reportProgress { send(Response(ready: nil, text: nil, error: nil, progress: PreparationProgress(phase: "preparing"))) }
        // Explicit CPU/GPU loading avoids the observed Neural Engine preparation stall.
        // Do not use loadWithRecovery: it can purge an existing user cache.
        let models = try loadSenseVoiceGPU(from: cache, precision: precision)
        send(Response(ready: true, text: nil, error: nil))
        while let line = readLine() {
            do {
                let request = try JSONDecoder().decode(Request.self, from: Data(line.utf8))
                if request.operation == "close" { return }
                guard request.operation == "transcribe", let path = request.audioPath else { throw CocoaError(.fileReadCorruptFile) }
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                guard !data.isEmpty, data.count.isMultiple(of: MemoryLayout<Float>.size) else { throw CocoaError(.fileReadCorruptFile) }
                let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                guard samples.allSatisfy({ $0.isFinite }) else { throw CocoaError(.fileReadCorruptFile) }
                let manager = SenseVoiceManager(models: models, language: SenseVoiceLanguage.token(request.language))
                var text = ""
                var previousEnd = 0
                for range in SenseVoiceChunks.ranges(sampleCount: samples.count) {
                    try Task.checkCancellation()
                    let part = try await manager.transcribe(audio: SenseVoiceChunks.paddedInput(Array(samples[range])))
                    // Recognize only the shared audio to bound removal. A fixed large
                    // suffix can otherwise erase intentional repeated sentences.
                    if range.lowerBound < previousEnd {
                        let shared = try await manager.transcribe(audio: SenseVoiceChunks.paddedInput(Array(samples[range.lowerBound..<previousEnd])))
                        let fraction = Double(previousEnd - range.lowerBound) / Double(range.count)
                        // Short standalone overlap recognition may be empty. Use the
                        // chunk's observed speech rate as a bounded fallback, never
                        // an arbitrary whole-sentence suffix.
                        let estimatedWords = Int(ceil(Double(part.split(whereSeparator: \.isWhitespace).count) * fraction))
                        let estimatedCharacters = Int(ceil(Double(part.count) * fraction))
                        let wordLimit = max(shared.split(whereSeparator: \.isWhitespace).count, estimatedWords) + 2
                        text = SenseVoiceChunks.append(part, to: text, maximumWords: wordLimit, maximumCharacters: max(shared.count, estimatedCharacters) + 2)
                    } else { text = SenseVoiceChunks.append(part, to: text, maximumWords: 0, maximumCharacters: 0) }
                    previousEnd = range.upperBound
                }
                send(Response(ready: nil, text: text, error: nil))
            } catch { send(Response(ready: nil, text: nil, error: error.localizedDescription)) }
        }
    }

    // Explicitly exclude ANE: the upstream fp32 fallback uses .all.
    private static func loadSenseVoiceGPU(from cache: URL, precision: SenseVoiceEncoderPrecision) throws -> SenseVoiceModels {
        let cpu = MLModelConfiguration()
        cpu.computeUnits = .cpuOnly
        let gpu = MLModelConfiguration()
        gpu.computeUnits = .cpuAndGPU
        let vocabularyData = try Data(contentsOf: cache.appendingPathComponent("vocab.json"))
        let vocabulary: [Int: String]
        if let tokens = try? JSONDecoder().decode([String].self, from: vocabularyData) {
            vocabulary = Dictionary(uniqueKeysWithValues: tokens.enumerated().map { ($0.offset, $0.element) })
        } else {
            let tokens = try JSONDecoder().decode([String: String].self, from: vocabularyData)
            var parsed: [Int: String] = [:]
            for (key, token) in tokens {
                guard let index = Int(key), index >= 0, parsed[index] == nil else { throw CocoaError(.fileReadCorruptFile) }
                parsed[index] = token
            }
            vocabulary = parsed
        }
        guard !vocabulary.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return try SenseVoiceModels(
            preprocessor: MLModel(contentsOf: cache.appendingPathComponent("SenseVoicePreprocessor.mlmodelc"), configuration: cpu),
            encoder: MLModel(contentsOf: cache.appendingPathComponent(precision == .fp16 ? "SenseVoiceSmall.mlmodelc" : "SenseVoiceSmall_\(precision.rawValue).mlmodelc"), configuration: gpu),
            vocabulary: vocabulary
        )
    }

    private static func diarize(directory: URL, configuration: MLModelConfiguration) async throws {
        // Load directly: prepareModels' automatic purge/retry must never erase
        // an existing user cache after a transient loading failure.
        let installed = ["Segmentation", "Embedding", "FBank", "PldaRho"].allSatisfy {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent("speaker-diarization/\($0).mlmodelc/coremldata.bin").path)
        }
        if installed { ModelHub.offlineMode = true }
        let models = try await OfflineDiarizerModels.load(from: directory, configuration: configuration)
        let manager = OfflineDiarizerManager()
        manager.initialize(models: models)
        send(Response(ready: true, text: nil, error: nil))
        while let line = readLine() {
            do {
                let request = try JSONDecoder().decode(Request.self, from: Data(line.utf8))
                if request.operation == "close" { return }
                guard request.operation == "diarize", let path = request.audioPath else {
                    throw NSError(domain: "LilloDiarizer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid diarization request"])
                }
                let result = try await manager.process(URL(fileURLWithPath: path))
                let turns = result.segments.map {
                    SpeakerTurn(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds), quality: Double($0.qualityScore))
                }
                guard turns.count <= 100_000, turns.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.quality.isFinite }) else {
                    throw NSError(domain: "LilloDiarizer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid diarization timing"])
                }
                // Anonymous clusters only: do not emit embeddings or guess identities.
                send(Response(ready: nil, text: nil, error: nil, turns: turns))
            } catch {
                send(Response(ready: nil, text: nil, error: error.localizedDescription))
            }
        }
    }
}

