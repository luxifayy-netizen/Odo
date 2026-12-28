// INPUT: Deterministic seed, value generators, shrinkers, and property predicates.
// OUTPUT: Zero-dependency Property-Based Testing framework (SplitMix64 PRNG, shrink-to-minimal counterexample, XCTest integration).
// POS: Property-based testing kernel in Tests/TokenMonitorCoreTests/PropertyTesting.swift.

import XCTest

struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let lo = Int64(range.lowerBound)
        let hi = Int64(range.upperBound)
        let span = UInt64(bitPattern: hi &- lo)
        if span == UInt64.max {
            return Int(Int64(bitPattern: nextUInt64()))
        }
        let offset = nextUInt64() % (span &+ 1)
        return Int(lo &+ Int64(bitPattern: offset))
    }

    mutating func nextBool(probabilityTrue: Double = 0.5) -> Bool {
        nextDouble(in: 0.0...1.0) < probabilityTrue
    }

    mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
        let unit = Double(nextUInt64() >> 11) / Double(UInt64(1) << 53)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }

    mutating func pick<T>(_ array: [T]) -> T {
        precondition(!array.isEmpty)
        return array[nextInt(in: 0...(array.count - 1))]
    }

    mutating func shuffled<T>(_ array: [T]) -> [T] {
        var copy = array
        guard copy.count > 1 else { return copy }
        for i in stride(from: copy.count - 1, through: 1, by: -1) {
            let j = nextInt(in: 0...i)
            copy.swapAt(i, j)
        }
        return copy
    }

    mutating func nextASCII(lengthRange: ClosedRange<Int>, alphabet: String = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-.") -> String {
        let chars = Array(alphabet)
        let len = nextInt(in: lengthRange)
        return String((0..<len).map { _ in chars[nextInt(in: 0...(chars.count - 1))] })
    }

    mutating func nextEmail() -> String {
        "\(nextASCII(lengthRange: 3...10, alphabet: "abcdefghijklmnopqrstuvwxyz0123456789"))@\(nextASCII(lengthRange: 3...8, alphabet: "abcdefghijklmnopqrstuvwxyz")).com"
    }

    mutating func nextDayKey(yearRange: ClosedRange<Int> = 2025...2027) -> String {
        let y = nextInt(in: yearRange)
        let m = nextInt(in: 1...12)
        let maxDay: Int
        switch m {
        case 2: maxDay = ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: maxDay = 30
        default: maxDay = 31
        }
        let d = nextInt(in: 1...maxDay)
        return String(format: "%04d-%02d-%02d", y, m, d)
    }
}

enum PropertyShrink {
    static func int(_ value: Int) -> [Int] {
        guard value != 0 else { return [] }
        var out = [0]
        if value < 0 { out.append(value == Int.min ? Int.max : -value) }
        var half = value / 2
        while half != 0 && abs(half) < abs(value) {
            out.append(value - half)
            half /= 2
        }
        return out
    }

    static func array<T>(_ value: [T]) -> [[T]] {
        guard !value.isEmpty else { return [] }
        var out: [[T]] = [[]]
        if value.count > 1 {
            out.append(Array(value.prefix(value.count / 2)))
            out.append(Array(value.suffix(value.count - value.count / 2)))
            for i in value.indices {
                var copy = value
                copy.remove(at: i)
                out.append(copy)
            }
        }
        return out
    }

    static func string(_ value: String) -> [String] {
        guard !value.isEmpty else { return [] }
        var out = [""]
        let chars = Array(value)
        if chars.count > 1 {
            out.append(String(chars.prefix(chars.count / 2)))
            out.append(String(chars.dropFirst()))
            out.append(String(chars.dropLast()))
        }
        return out
    }
}

enum Property {
    /// Runs `trials` deterministic randomized checks and shrinks any counterexample to a minimal witness.
    static func forAll<T>(
        _ label: String,
        trials: Int = 150,
        seed: UInt64 = 0x0D0_F00D_2026,
        file: StaticString = #filePath,
        line: UInt = #line,
        generate: (inout SplitMix64) -> T,
        shrink: (T) -> [T] = { _ in [] },
        check: (T) throws -> Bool
    ) {
        var rng = SplitMix64(seed: seed)
        for trial in 0..<trials {
            let sample = generate(&rng)
            do {
                if try !check(sample) {
                    var minimal = sample
                    var shrinkSteps = 0
                    while shrinkSteps < 40 {
                        var improved = false
                        for candidate in shrink(minimal) {
                            let failed: Bool
                            do {
                                failed = try !check(candidate)
                            } catch {
                                failed = true
                            }
                            if failed {
                                minimal = candidate
                                shrinkSteps += 1
                                improved = true
                                break
                            }
                        }
                        if !improved { break }
                    }
                    XCTFail(
                        "Property '\(label)' falsified on trial \(trial) (seed=\(seed), shrunk \(shrinkSteps)x). Counterexample: \(minimal)",
                        file: file,
                        line: line
                    )
                    return
                }
            } catch {
                XCTFail(
                    "Property '\(label)' threw on trial \(trial) (seed=\(seed)): \(error). Input: \(sample)",
                    file: file,
                    line: line
                )
                return
            }
        }
    }

    /// Async variant for actor/IO properties.
    static func forAllAsync<T>(
        _ label: String,
        trials: Int = 50,
        seed: UInt64 = 0x0D0_A57C_2026,
        file: StaticString = #filePath,
        line: UInt = #line,
        generate: (inout SplitMix64) -> T,
        check: (T) async throws -> Bool
    ) async {
        var rng = SplitMix64(seed: seed)
        for trial in 0..<trials {
            let sample = generate(&rng)
            do {
                if try await !check(sample) {
                    XCTFail(
                        "Async property '\(label)' falsified on trial \(trial) (seed=\(seed)). Counterexample: \(sample)",
                        file: file,
                        line: line
                    )
                    return
                }
            } catch {
                XCTFail(
                    "Async property '\(label)' threw on trial \(trial) (seed=\(seed)): \(error). Input: \(sample)",
                    file: file,
                    line: line
                )
                return
            }
        }
    }
}
