import Foundation
import Testing
@testable import LilloCore

struct StreamingResamplerTests {
    @Test func chunkBoundariesDoNotChangeOutput() throws {
        let source = (0..<5000).map { Float($0 % 251) / 251 }
        for rate in [44_100.0, 48_000.0, 16_000.0] {
            let whole = try StreamingResampler(inputRate: rate)
            let expected = try whole.append(source) + whole.finish()
            let chunked = try StreamingResampler(inputRate: rate)
            var actual: [Float] = []
            for start in stride(from: 0, to: source.count, by: 127) {
                actual += try chunked.append(Array(source[start..<min(start + 127, source.count)]))
            }
            actual += try chunked.finish()
            #expect(actual.count == expected.count)
            #expect(zip(actual, expected).allSatisfy { abs($0 - $1) < 0.00001 })
        }
    }
    @Test func removesFrequenciesAboveOutputNyquist() throws {
        let rate = 48_000.0
        let high = (0..<48_000).map { Float(sin(2 * Double.pi * 12_000 * Double($0) / rate)) }
        let low = (0..<48_000).map { Float(sin(2 * Double.pi * 1_000 * Double($0) / rate)) }
        let a = try StreamingResampler(inputRate: rate), b = try StreamingResampler(inputRate: rate)
        let highOut = try a.append(high) + a.finish(), lowOut = try b.append(low) + b.finish()
        func rms(_ values: [Float]) -> Double {
            let middle = values.dropFirst(200).dropLast(200)
            return sqrt(middle.reduce(0) { $0 + Double($1 * $1) } / Double(middle.count))
        }
        #expect(rms(highOut) < rms(lowOut) * 0.02)
    }
    @Test func invalidRatesAreRejected() {
        #expect(throws: RecordingFailure.self) { try StreamingResampler(inputRate: 0) }
        #expect(throws: RecordingFailure.self) { try StreamingResampler(inputRate: .nan) }
    }
}
