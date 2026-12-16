import Foundation

/// Echo suppression for meeting mode without headphones.
///
/// System audio is captured digitally, so it is exactly what the speakers play
/// (the "far end"). Echo in the microphone is that playback delayed by tens of
/// milliseconds: loudness and high-frequency energy follow the far end. The
/// user's own speech does not. A microphone frame is replaced with silence when
/// its recent loudness envelope correlates strongly with the far end's at some
/// small delay. Using two envelopes helps separate echoes from unrelated voices
/// that happen to share pauses.
///
/// Capture callbacks deliver buffers of whatever size the system picks (an
/// AVAudioEngine tap delivers at least 100 ms). Both streams are therefore cut
/// into `step`-long frames timed by their own samples, so the envelopes are dense
/// and the gate decides every `step` regardless of the callback size.
///
/// Microphone frames are held for `lookahead` so far-end frames that are delivered
/// a little later than the matching echo can still be compared.
final class EchoGate: @unchecked Sendable {
    struct Configuration {
        /// Envelope length compared for each decision. Shorter windows let unrelated
        /// speech correlate by chance (muting the user even with headphones).
        var window: Double = 1.2
        /// Delays between playback and microphone that are searched (far end may be stamped late).
        var minimumLag: Double = -0.2
        var maximumLag: Double = 0.3
        /// Envelope resolution, and the length of each gated microphone frame.
        var step: Double = 0.02
        /// How long microphone audio waits for late far-end frames.
        var lookahead: Double = 0.3
        /// Far-end RMS below this is silence (about -50 dBFS); nothing to echo.
        var farFloor: Float = 0.003
        /// Microphone RMS below this is room noise; passing it is harmless.
        var nearFloor: Float = 0.002
        /// Required correlation to acquire a playback delay.
        var threshold: Double = 0.75
        /// For a known delay, accept weaker matches until the acoustic path goes stale.
        var trackingThreshold: Double = 0.585
        var trackingSeconds: Double = 1.5
        /// Sample rate of the mono Float32 audio both streams deliver.
        var sampleRate: Double = 16000
        /// Arrival jitter, in steps, absorbed by keeping a stream's frames
        /// contiguous; a larger jump (a stall or dropped buffer) re-anchors.
        var continuity = 2
    }

    let configuration: Configuration
    private let lock = NSLock()
    private let frameBytes: Int
    private let bytesPerSecond: Double
    private let windowSteps: Int
    private let lags: ClosedRange<Int>
    private let forwardSteps: Int
    private var firstNear: Int?
    private var lastMatch: (bin: Int, lag: Int)?
    private var far: Envelope
    private var near: Envelope
    private var farFramer = Framer()
    private var nearFramer = Framer()
    private var pending: [(bin: Int, time: Double, data: Data)] = []
    private var latestNear = -Double.infinity
    // A bounded record in the capture clock domain, consulted only on an exact text match.
    private var mutedFrames = Envelope(capacity: 4096)
    private var mutedSeconds: Double = 0
    private var passedSeconds: Double = 0
    private var nearScratch: [SIMD2<Float>]
    private var farScratch: [SIMD2<Float>]

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        bytesPerSecond = configuration.sampleRate * Double(MemoryLayout<Float>.size)
        frameBytes = max(1, Int((configuration.step * configuration.sampleRate).rounded())) * MemoryLayout<Float>.size
        windowSteps = max(3, Int((configuration.window / configuration.step).rounded()))
        // Use part of the existing mic buffer to see a local interruption sooner.
        forwardSteps = min(windowSteps / 4, Int(min(0.16, configuration.lookahead) / configuration.step))
        lags = Int((configuration.minimumLag / configuration.step).rounded())...Int((configuration.maximumLag / configuration.step).rounded())
        // Enough history for the window, every lag, the lookahead and a few seconds of skew.
        let span = windowSteps + lags.count + Int((configuration.lookahead / configuration.step).rounded()) + 256
        far = Envelope(capacity: span); near = Envelope(capacity: span)
        nearScratch = Array(repeating: .zero, count: windowSteps)
        farScratch = Array(repeating: .zero, count: windowSteps)
    }

    /// RMS of both the signal and its first difference. Differencing emphasizes
    /// consonants and other fast variations even when mic gain compresses peaks.
    private static func features(_ data: Data) -> SIMD2<Float> {
        let count = data.count / MemoryLayout<Float>.size
        guard count > 0 else { return .zero }
        return data.withUnsafeBytes { raw in
            var power = SIMD2<Float>.zero
            var previous: Float = 0
            for index in 0..<count {
                let sample = raw.loadUnaligned(fromByteOffset: index * 4, as: Float.self)
                guard sample.isFinite else { continue }
                let pair = SIMD2(sample, index == 0 ? 0 : sample - previous)
                power += pair * pair
                previous = sample
            }
            return (power / Float(count)).squareRoot()
        }
    }

    static func rms(_ data: Data) -> Float { features(data).x }

    /// Pearson correlation per band. Ignore unused scratch space at startup.
    private static func similarity(_ a: [SIMD2<Float>], _ b: [SIMD2<Float>], count: Int) -> Double {
        guard count > 2 else { return 0 }
        var sa = SIMD2<Double>.zero, sb = sa, aa = sa, bb = sa, ab = sa
        for index in 0..<count {
            let x = SIMD2<Double>(a[index]), y = SIMD2<Double>(b[index])
            sa += x; sb += y
            aa += x*x; bb += y*y; ab += x*y
        }
        let n = Double(count)
        let cov = ab - sa*sb/n, va = aa - sa*sa/n, vb = bb - sb*sb/n
        func score(_ i: Int) -> Double {
            guard va[i] > 1e-12, vb[i] > 1e-12 else { return 0 }
            return cov[i] / (va[i] * vb[i]).squareRoot()
        }
        return (score(0) + score(1)) * 0.5
    }

    static func correlation(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count else { return 0 }
        return similarity(a.map { SIMD2(repeating: $0) }, b.map { SIMD2(repeating: $0) }, count: a.count)
    }

    /// Far end: 16 kHz mono Float32 just captured from system audio.
    func noteFar(_ data: Data, at time: Double) {
        lock.withLock {
            for frame in farFramer.frames(data, arrival: time, frameBytes: frameBytes, bytesPerSecond: bytesPerSecond) {
                _ = far.add(Self.features(frame.data), at: bin(frame.time), continuity: configuration.continuity)
            }
        }
    }

    /// Near end (microphone). Returns the audio that is now ready, in order, with
    /// every echo frame replaced by silence of the same length.
    func filterNear(_ data: Data, at time: Double) -> [Data] {
        lock.withLock {
            latestNear = max(latestNear, time)
            for frame in nearFramer.frames(data, arrival: time, frameBytes: frameBytes, bytesPerSecond: bytesPerSecond) {
                let placed = near.add(Self.features(frame.data), at: bin(frame.time), continuity: configuration.continuity)
                pending.append((placed, frame.time, frame.data))
            }
            return drain(upTo: latestNear - configuration.lookahead)
        }
    }

    /// Seconds of microphone audio muted as echo, and passed while the far end was active.
    func stats() -> (muted: Double, passed: Double) { lock.withLock { (mutedSeconds, passedSeconds) } }

    func hasEcho(during range: ClosedRange<Double>) -> Bool {
        lock.withLock {
            let last = bin(range.upperBound)
            let first = max(bin(range.lowerBound), last - 4095)
            var count = 0
            for step in first...last where mutedFrames.level(step).x > 0 {
                count += 1
                if Double(count) * configuration.step >= 0.2 { return true }
            }
            return false
        }
    }

    /// Releases everything still held, including a final partial frame, e.g. when capture stops.
    func flush() -> [Data] {
        lock.withLock {
            let tail = nearFramer.remainder()
            if !tail.isEmpty {
                let placed = near.add(Self.features(tail), at: bin(latestNear), continuity: configuration.continuity)
                pending.append((placed, latestNear, tail))
            }
            return drain(upTo: .infinity)
        }
    }

    private func bin(_ time: Double) -> Int { Int((time / configuration.step).rounded()) }

    /// Decides every held frame up to `limit` and returns them as one contiguous buffer.
    private func drain(upTo limit: Double) -> [Data] {
        var ready = 0
        while ready < pending.count, pending[ready].time <= limit { ready += 1 }
        guard ready > 0 else { return [] }
        var output = Data(capacity: pending[..<ready].reduce(0) { $0 + $1.data.count })
        for frame in pending[..<ready] {
            if isEcho(at: frame.bin, seconds: Double(frame.data.count) / bytesPerSecond) {
                _ = mutedFrames.add(SIMD2(1, 0), at: bin(frame.time), continuity: 0)
                output.append(Data(count: frame.data.count))
            } else {
                output.append(frame.data)
            }
        }
        pending.removeFirst(ready)
        return [output]
    }

    /// A firm match can bridge brief dips from reflections or gain control,
    /// but only near the same acoustic delay. Weak matches cannot renew it.
    private func isEcho(at bin: Int, seconds: Double) -> Bool {
        let start = firstNear ?? bin
        firstNear = start
        let last = min(bin + forwardSteps, near.latest ?? bin)
        let first = max(start, last - windowSteps + 1)
        let count = last - first + 1
        guard count >= 3 else { return false }
        var loudest: Float = 0
        for index in 0..<count {
            let level = near.level(first + index)
            nearScratch[index] = level
            loudest = max(loudest, level.x)
        }
        guard loudest >= configuration.nearFloor else { return false }
        let range = (first - lags.upperBound)...(last - lags.lowerBound)
        guard range.contains(where: { far.level($0).x >= configuration.farFloor }) else { return false }
        var best = 0.0, bestLag = 0, tracked = 0.0
        for lag in lags {
            for index in 0..<count { farScratch[index] = far.level(first + index - lag) }
            let score = Self.similarity(nearScratch, farScratch, count: count)
            if score > best { best = score; bestLag = lag }
            if let lastMatch, abs(lastMatch.lag - lag) <= 1 { tracked = max(tracked, score) }
        }
        let strong = best >= configuration.threshold
        if strong && Double(count) * configuration.step >= 0.2 { lastMatch = (bin, bestLag) }
        let recent = lastMatch.map {
            (0...configuration.trackingSeconds).contains(Double(bin - $0.bin) * configuration.step)
        } ?? false
        if strong || (recent && tracked >= configuration.trackingThreshold) {
            mutedSeconds += seconds
            return true
        }
        passedSeconds += seconds
        return false
    }
}

/// Cuts arbitrarily sized capture buffers into fixed frames timed by their own
/// samples: a 100 ms buffer becomes five 20 ms frames, the last one ending at
/// the buffer's arrival time. Samples short of a whole frame wait for the next buffer.
private struct Framer {
    private var carry = Data()

    mutating func frames(_ data: Data, arrival: Double, frameBytes: Int, bytesPerSecond: Double) -> [(time: Double, data: Data)] {
        carry.append(data)
        let total = carry.count, count = total / frameBytes
        guard count > 0 else { return [] }
        let base = carry.startIndex
        var result: [(time: Double, data: Data)] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let end = (index + 1) * frameBytes
            result.append((arrival - Double(total - end) / bytesPerSecond, carry.subdata(in: base + end - frameBytes ..< base + end)))
        }
        carry = carry.subdata(in: base + count * frameBytes ..< base + total)
        return result
    }

    /// Samples too few for a whole frame; released when capture stops.
    mutating func remainder() -> Data {
        defer { carry = Data() }
        return carry
    }
}

/// Loudness per envelope step in a fixed ring. Each slot remembers which step it
/// holds, so a stale slot reads as silence instead of another step's level.
private struct Envelope {
    private var steps: [Int]
    private var levels: [SIMD2<Float>]
    private var next: Int?
    var latest: Int? { next.map { $0 - 1 } }

    init(capacity: Int) {
        steps = Array(repeating: .min, count: capacity)
        levels = Array(repeating: .zero, count: capacity)
    }

    /// Places a frame measured at step `bin` and returns where it went. Consecutive
    /// frames of a stream are exactly one step apart in sample time, so jitter of up
    /// to `continuity` steps keeps them contiguous (no holes, no collisions).
    mutating func add(_ level: SIMD2<Float>, at bin: Int, continuity: Int) -> Int {
        var target = bin
        if let next, abs(bin - next) <= continuity { target = next }
        next = target + 1
        let slot = Self.slot(target, steps.count)
        if steps[slot] == target {
            let old = levels[slot]
            levels[slot] = SIMD2(max(old.x, level.x), max(old.y, level.y))
        } else { steps[slot] = target; levels[slot] = level }
        return target
    }

    func level(_ bin: Int) -> SIMD2<Float> {
        let slot = Self.slot(bin, steps.count)
        return steps[slot] == bin ? levels[slot] : .zero
    }

    private static func slot(_ bin: Int, _ count: Int) -> Int {
        let remainder = bin % count
        return remainder < 0 ? remainder + count : remainder
    }
}

/// Settable clock for playing recorded samples through the gate on their own timeline.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0.0
    var now: Double { lock.withLock { value } }
    func set(_ time: Double) { lock.withLock { value = time } }
}

/// Maps the ASR's cumulative audio seconds to the common capture clock for both speakers.
final class CaptureTimebase: @unchecked Sendable {
    private let lock = NSLock()
    private var origin: Double?
    func noteBuffer(bytes: Int, endingAt time: Double) {
        lock.withLock { if origin == nil { origin = time - Double(bytes) / 64_000 } }
    }
    func time(at seconds: Double) -> Double? { lock.withLock { origin.map { $0 + seconds } } }
}
