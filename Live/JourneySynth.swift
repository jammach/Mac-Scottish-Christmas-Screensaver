import Accelerate
import Foundation

// Sound for the live saver, made entirely in code (no recordings, nothing to license). This is a Swift port of the Windows version's
// `7-audio.js` (Web Audio): same events, same seeds, same levels, so the two savers sound alike. Every sound is placed on the scene's own
// clock, so it lines up with the picture. The synth renders ahead in short blocks and keeps no reference to the display, so the same code
// feeds the live player (LiveAudio.swift) and the offline test tool (Tools/audiorender), which writes a whole journey to a .wav.
//
// Levels: 1 effects only (sleigh bells, landing chimes, robins) | 2 + winter wind and creaking branches | 3 + "Silent Night" on a music box.
// "Silent Night" (Gruber, 1818) is in the public domain.

// MARK: - Silent Night (note names are written pitch; the music box plays an octave above; lengths are in quavers)

private struct Bar { var chords: [String]; var notes: [(String, Double)] }

private enum SilentNight {
    static let quaver = 0.4          // a dotted crotchet at 50 bpm: three quavers per 1.2 s
    static let bars: [Bar] = [
        Bar(chords: ["C"], notes: [("G4", 1.5), ("A4", 0.5), ("G4", 1), ("E4", 3)]),                              // Si-lent night
        Bar(chords: ["C"], notes: [("G4", 1.5), ("A4", 0.5), ("G4", 1), ("E4", 3)]),                              // Ho-ly night
        Bar(chords: ["G"], notes: [("D5", 2), ("D5", 1), ("B4", 3)]),                                             // All is calm
        Bar(chords: ["C"], notes: [("C5", 2), ("C5", 1), ("G4", 3)]),                                             // All is bright
        Bar(chords: ["F"], notes: [("A4", 2), ("A4", 1), ("C5", 1.5), ("B4", 0.5), ("A4", 1)]),                   // Round yon vir-gin
        Bar(chords: ["C"], notes: [("G4", 1.5), ("A4", 0.5), ("G4", 1), ("E4", 3)]),                              // Mo-ther and child
        Bar(chords: ["F"], notes: [("A4", 2), ("A4", 1), ("C5", 1.5), ("B4", 0.5), ("A4", 1)]),                   // Ho-ly in-fant so
        Bar(chords: ["C"], notes: [("G4", 1.5), ("A4", 0.5), ("G4", 1), ("E4", 3)]),                              // ten-der and mild
        Bar(chords: ["G"], notes: [("D5", 2), ("D5", 1), ("F5", 1.5), ("D5", 0.5), ("B4", 1)]),                   // Sleep in hea-ven-ly
        Bar(chords: ["C"], notes: [("C5", 3), ("E5", 3)]),                                                        // peace
        Bar(chords: ["C", "G"], notes: [("C5", 1.5), ("G4", 0.5), ("E4", 1), ("G4", 1.5), ("F4", 0.5), ("D4", 1)]), // Sleep in hea-ven-ly (C, then G)
        Bar(chords: ["C"], notes: [("C4", 6)]),                                                                   // peace
    ]
    static let bass: [String: Double] = ["C": 130.81, "G": 98.0, "F": 87.31]    // chord root, soft, at 25 % of the melody's volume
    static let semis: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]

    static func freq(_ name: String) -> Double {
        let octave = Int(String(name.dropFirst()))!
        let midi = 12 * (octave + 1) + semis[name.first!]!
        return 440 * pow(2, Double(midi - 69) / 12)
    }

    struct Note { var t: Double; var f: Double; var bass: Bool }
    /// The whole verse as a flat list (seconds from the start of the verse), and its length.
    static let verse: (notes: [Note], total: Double) = {
        var out: [Note] = [], t = 0.0
        for bar in bars {
            let barStart = t
            for (i, c) in bar.chords.enumerated() { out.append(Note(t: barStart + Double(i) * 3 * quaver, f: bass[c]!, bass: true)) }
            for (n, len) in bar.notes { out.append(Note(t: t, f: freq(n) * 2, bass: false)); t += len * quaver }
        }
        return (out, t)
    }()
}

// MARK: - Small DSP pieces

/// A biquad with the same maths as Web Audio's BiquadFilterNode (lowpass Q is in dB there, bandpass Q is linear).
private struct Biquad {
    var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

    mutating func lowpass(_ freq: Double, qDb: Double = 1) {
        let w0 = 2 * Double.pi * min(0.499, freq / JourneySynth.sr)
        let alpha = sin(w0) / (2 * pow(10, qDb / 20)), cw = cos(w0)
        let a0 = 1 + alpha
        b0 = (1 - cw) / 2 / a0; b1 = (1 - cw) / a0; b2 = b0
        a1 = -2 * cw / a0; a2 = (1 - alpha) / a0
    }
    mutating func bandpass(_ freq: Double, q: Double) {
        let w0 = 2 * Double.pi * min(0.499, freq / JourneySynth.sr)
        let alpha = sin(w0) / (2 * q), cw = cos(w0)
        let a0 = 1 + alpha
        b0 = alpha / a0; b1 = 0; b2 = -alpha / a0
        a1 = -2 * cw / a0; a2 = (1 - alpha) / a0
    }
    @inline(__always) mutating func run(_ x: Double) -> Double {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x; y2 = y1; y1 = y
        return y
    }
}

/// The same linear congruential noise Web Audio's buffers were filled with in the JS (so both savers hiss alike).
private func lcgNoise(seed: UInt32, count: Int) -> [Float] {
    var s = seed, out = [Float](repeating: 0, count: count)
    for i in 0..<count { s = s &* 1664525 &+ 1013904223; out[i] = Float(Double(s) / 2147483648.0 - 1) }
    return out
}

/// Chrome's DynamicsCompressorNode algorithm (the one the Windows version's mix was balanced against): a detector that follows the static
/// curve, an adaptive attack/release envelope, a 6 ms look-ahead and automatic make-up gain.
private struct Compressor {
    let sr = JourneySynth.sr
    var threshDb = -16.0, kneeDb = 18.0, ratio = 6.0, attack = 0.005, release = 0.25
    var linThresh = 0.0, kneeThresh = 0.0, kneeThreshDb = 0.0, yKneeThreshDb = 0.0, slope = 0.0, k = 0.0
    var makeup = 1.0
    var detector = 1.0, gain = 1.0, maxAttackDiffDb = -1.0
    var delayL: [Float], delayR: [Float], pos = 0

    static func db(_ x: Double) -> Double { x > 0 ? 20 * log10(x) : -1000 }
    static func lin(_ db: Double) -> Double { pow(10, db / 20) }

    func kneeCurve(_ x: Double, _ k: Double) -> Double {
        x < linThresh ? x : linThresh + (1 - exp(-k * (x - linThresh))) / k
    }
    func saturate(_ x: Double, _ k: Double) -> Double {
        if x < kneeThresh { return kneeCurve(x, k) }
        return Compressor.lin(yKneeThreshDb + slope * (Compressor.db(x) - kneeThreshDb))
    }
    func slopeAt(_ x: Double, _ k: Double) -> Double {
        if x < linThresh { return 1 }
        let x2 = x * 1.001
        let xd = Compressor.db(x), x2d = Compressor.db(x2)
        let yd = Compressor.db(kneeCurve(x, k)), y2d = Compressor.db(kneeCurve(x2, k))
        return (y2d - yd) / (x2d - xd)
    }

    init() {
        let pre = Int(0.006 * JourneySynth.sr)
        delayL = [Float](repeating: 0, count: pre); delayR = delayL
        linThresh = Compressor.lin(threshDb)
        slope = 1 / ratio
        kneeThreshDb = threshDb + kneeDb
        kneeThresh = Compressor.lin(kneeThreshDb)
        // find the knee curve's k that gives the wanted slope at the knee
        var minK = 0.1, maxK = 10000.0, kk = 5.0
        let x = kneeThresh
        for _ in 0..<15 {
            if slopeAt(x, kk) < slope { maxK = kk } else { minK = kk }
            kk = (minK * maxK).squareRoot()
        }
        k = kk
        yKneeThreshDb = Compressor.db(kneeCurve(kneeThresh, k))
        makeup = pow(1 / saturate(1, k), 0.6)
    }

    /// Release time in frames for how hard the compressor is working (compressionDiffDb from -12 to 0 dB): faster release when it is working hard.
    func releaseFrames(_ diffDb: Double) -> Double {
        let x = 0.25 * (max(-12, min(0, diffDb)) + 12)          // 0 ... 3
        let ys = [0.09, 0.16, 0.42, 0.98].map { $0 * release * sr }
        let i = min(2, Int(x)), f = x - Double(i)
        return ys[i] + (ys[i + 1] - ys[i]) * f
    }

    mutating func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, frames: Int) {
        let satReleaseFrames = 0.0025 * sr, attackFrames = attack * sr
        var i = 0
        while i < frames {
            let n = min(32, frames - i)
            // envelope rate for this division of 32 frames
            if detector.isNaN || detector.isInfinite { detector = 1 }
            let desired = detector
            let scaledDesired = asin(min(1, desired)) / (0.5 * Double.pi)
            var diffDb = Compressor.db(gain / scaledDesired)
            let releasing = scaledDesired > gain
            var envRate: Double
            if releasing {
                maxAttackDiffDb = -1
                if diffDb.isNaN || diffDb.isInfinite { diffDb = -1 }
                envRate = Compressor.lin(5 / releaseFrames(diffDb))
            } else {
                if diffDb.isNaN || diffDb.isInfinite { diffDb = 1 }
                if maxAttackDiffDb == -1 || maxAttackDiffDb < diffDb { maxAttackDiffDb = diffDb }
                let eff = max(0.5, maxAttackDiffDb)
                envRate = 1 - pow(0.25 / eff, 1 / attackFrames)
            }
            for j in 0..<n {
                let idx = i + j
                let a = Double(max(abs(l[idx]), abs(r[idx])))
                let atten = a <= 0.0001 ? 1.0 : saturate(a, k) / a
                let attenDb = max(2, -Compressor.db(atten))
                let satRate = Compressor.lin(attenDb / satReleaseFrames) - 1
                detector += (atten - detector) * (atten > detector ? satRate : 1)
                detector = min(1, detector)
                if envRate < 1 { gain += (scaledDesired - gain) * envRate } else { gain = min(1, gain * envRate) }
                let g = Float(makeup * sin(0.5 * Double.pi * gain))
                // 6 ms look-ahead: the detector sees the input now, the output is the input from 6 ms ago
                let dl = delayL[pos], dr = delayR[pos]
                delayL[pos] = l[idx]; delayR[pos] = r[idx]
                pos += 1; if pos == delayL.count { pos = 0 }
                l[idx] = dl * g; r[idx] = dr * g
            }
            i += n
        }
    }
}

/// Reverb by convolution with 2.5 s of decaying stereo noise (the Windows version's convolver), done in overlap-add blocks.
private final class Reverb {
    static let block = 16384
    let log2n = 17, n = 1 << 17, irLen: Int
    let setup: FFTSetup
    var irRe: [[Float]] = [], irIm: [[Float]] = []
    var tail: [[Float]]
    var re = [Float](repeating: 0, count: 1 << 17), im = [Float](repeating: 0, count: 1 << 17)

    init() {
        let sr = JourneySynth.sr
        irLen = Int(2.5 * sr)
        precondition(Reverb.block + irLen - 1 <= 1 << 17)
        setup = vDSP_create_fftsetup(vDSP_Length(17), FFTRadix(kFFTRadix2))!
        // impulse: noise shaped by (1 - i/len)^3.2, one LCG running through both channels
        var s: UInt32 = 12345
        var ir = [[Float]](repeating: [Float](repeating: 0, count: irLen), count: 2)
        for ch in 0..<2 {
            for i in 0..<irLen {
                s = s &* 1664525 &+ 1013904223
                ir[ch][i] = Float((Double(s) / 2147483648.0 - 1) * pow(1 - Double(i) / Double(irLen), 3.2))
            }
        }
        // Web Audio normalises a convolver's impulse so it is not louder than the dry signal
        var power = 0.0
        for ch in 0..<2 { for v in ir[ch] { power += Double(v) * Double(v) } }
        power = (power / Double(2 * irLen)).squareRoot()
        if !(power.isFinite) || power < 0.000125 { power = 0.000125 }
        let scale = Float((1 / power) * 0.00125 * (44100 / sr))
        tail = [[Float]](repeating: [Float](repeating: 0, count: irLen), count: 2)
        for ch in 0..<2 {
            var r = [Float](repeating: 0, count: n), m = [Float](repeating: 0, count: n)
            for i in 0..<irLen { r[i] = ir[ch][i] * scale }
            r.withUnsafeMutableBufferPointer { rp in m.withUnsafeMutableBufferPointer { mp in
                var sp = DSPSplitComplex(realp: rp.baseAddress!, imagp: mp.baseAddress!)
                vDSP_fft_zip(setup, &sp, 1, vDSP_Length(17), FFTDirection(FFT_FORWARD))
            } }
            irRe.append(r); irIm.append(m)
        }
    }
    deinit { vDSP_destroy_fftsetup(setup) }

    /// Convolves `input` (block samples) and returns the same number of wet samples, carrying the tail into the next call.
    func process(_ input: UnsafePointer<Float>, channel ch: Int, frames: Int, out: UnsafeMutablePointer<Float>) {
        for i in 0..<n { re[i] = 0; im[i] = 0 }
        for i in 0..<frames { re[i] = input[i] }
        re.withUnsafeMutableBufferPointer { rp in im.withUnsafeMutableBufferPointer { mp in
            var sp = DSPSplitComplex(realp: rp.baseAddress!, imagp: mp.baseAddress!)
            vDSP_fft_zip(setup, &sp, 1, vDSP_Length(log2n), FFTDirection(FFT_FORWARD))
            irRe[ch].withUnsafeMutableBufferPointer { hr in irIm[ch].withUnsafeMutableBufferPointer { hi in
                var hp = DSPSplitComplex(realp: hr.baseAddress!, imagp: hi.baseAddress!)
                var prod = sp
                vDSP_zvmul(&sp, 1, &hp, 1, &prod, 1, vDSP_Length(n), 1)
            } }
            vDSP_fft_zip(setup, &sp, 1, vDSP_Length(log2n), FFTDirection(FFT_INVERSE))
        } }
        let inv = 1 / Float(n)
        // output = this block's head + carried tail; new tail = this block's remainder + the old tail shifted
        for i in 0..<frames { out[i] = re[i] * inv + (i < irLen ? tail[ch][i] : 0) }
        var newTail = [Float](repeating: 0, count: irLen)
        for i in 0..<irLen {
            let src = i + frames
            var v: Float = 0
            if src < irLen { v += tail[ch][src] }
            if src < n { v += re[src] * inv }
            newTail[i] = v
        }
        tail[ch] = newTail
    }
}

// MARK: - The synth

/// Renders the journey's sound in blocks. Scene time `t0` is the scene clock at the first sample.
final class JourneySynth {
    static let sr = 44100.0
    static let journeySeconds = Double(Geo.C) / 150      // 112 s
    static let blockFrames = Reverb.block

    let level: Int
    let volume: Double              // 0 ... 1
    let everyOther: Bool            // Silent Night every other journey (true) or every journey (false)
    let W: Double                   // the scene's design width, for panning
    let t0: Double
    let fadeDelay: Double, fadeLen: Double

    private let sr = JourneySynth.sr
    private let T = JourneySynth.journeySeconds
    private var consumed = 0                  // frames handed out so far
    private var until: Double                 // scene time up to which events have been scheduled
    private var scenes: [Int: ChristmasScene] = [:]
    private var robins: [Int: [(t: Double, h: Double, h2: Double)]] = [:]
    private var creaks: [Int: [(t: Double, h: Double, h2: Double)]] = [:]

    // rolling buses: effects (stereo) and music (mono) before the reverb send; events add into them ahead of time
    private static let ring = 1 << 19
    private let mask = JourneySynth.ring - 1
    private let fxL = UnsafeMutablePointer<Float>.allocate(capacity: JourneySynth.ring)
    private let fxR = UnsafeMutablePointer<Float>.allocate(capacity: JourneySynth.ring)
    private let mus = UnsafeMutablePointer<Float>.allocate(capacity: JourneySynth.ring)

    private let noise6 = lcgNoise(seed: 987654321, count: Int(6 * JourneySynth.sr))      // the first second doubles as the one-shot noise
    private let reverb = Reverb()
    private var comp = Compressor()

    // wind: two filtered noises into a shared lowpass, smoothed towards targets that are set a quarter-second at a time
    private var rumbleLP = Biquad(), whistleBP = Biquad(), windLP = Biquad()
    private var rumbleG = 0.0, whistleG = 0.0, lpFreq = 3000.0, wfFreq = 1100.0
    private var tRumble = 0.0, tWhistle = 0.0, tLp = 3000.0, tWf = 1100.0
    private var windEvents: [(sample: Int, rumble: Double, whistle: Double, lp: Double, wf: Double)] = []
    private var lastWind = -1.0
    private var duck = 1.0, duckTarget = 1.0, duckState = 1.0       // duckState = the smoothed gain applied to the music
    private var duckEvents: [(sample: Int, target: Double)] = []

    private let sendL: UnsafeMutablePointer<Float>, sendR: UnsafeMutablePointer<Float>
    private let wetL: UnsafeMutablePointer<Float>, wetR: UnsafeMutablePointer<Float>

    init(level: Int, volume: Double, everyOtherSilentNight: Bool, designWidth: Double, startScene t0: Double, fadeDelay: Double = 1, fadeLength: Double = 2) {
        self.level = level; self.volume = volume / 100; self.everyOther = everyOtherSilentNight
        self.W = designWidth; self.t0 = t0; until = t0
        self.fadeDelay = fadeDelay; self.fadeLen = max(0.001, fadeLength)
        for p in [fxL, fxR, mus] { p.initialize(repeating: 0, count: JourneySynth.ring) }
        let b = JourneySynth.blockFrames
        sendL = .allocate(capacity: b); sendR = .allocate(capacity: b); wetL = .allocate(capacity: b); wetR = .allocate(capacity: b)
        rumbleLP.lowpass(250); whistleBP.bandpass(1100, q: 5); windLP.lowpass(3000)
    }
    deinit { for p in [fxL, fxR, mus, sendL, sendR, wetL, wetR] { p.deallocate() } }

    // MARK: Scene facts

    private func scene(_ k: Int) -> ChristmasScene {
        if let s = scenes[k] { return s }
        let s = ChristmasScene(journeys: k..<(k + 1))
        if scenes.count > 3 { scenes.removeAll() }
        scenes[k] = s
        return s
    }
    private func journey(_ t: Double) -> Int { Int(floor(t / T)) }
    private func weights(_ t: Double) -> (town: Double, country: Double, forest: Double, village: Double) {
        let w = Geo.weights(F(150 * t + 960))
        return (Double(w.town), Double(w.country), Double(w.forest), Double(w.village))
    }
    private func h(_ a: Int, _ b: Int) -> Double { Double(hashF(a, b)) }
    private func smoothstep(_ x: Double) -> Double { let t = max(0, min(1, x)); return t * t * (3 - 2 * t) }
    private func pan(_ x: Double) -> (Float, Float) {
        let p = max(-0.8, min(0.8, x)), a = (p + 1) / 2 * Double.pi / 2     // equal power, like Web Audio's StereoPanner
        return (Float(cos(a)), Float(sin(a)))
    }

    // MARK: Scheduling (everything in scene time, a short window at a time)

    private func scheduleStep(_ a: Double, _ b: Double) {
        scheduleBells(a, b)
        scheduleLandings(a, b)
        scheduleRobins(a, b)
        if level >= 2 { scheduleCreaks(a, b); updateWind(b) }
        if level >= 3 { scheduleMusic(a, b) }
        updateDuck(a)
    }

    private func sample(_ t: Double) -> Int { Int(((t - t0) * sr).rounded()) }

    /// Adds a mono voice made by `f(time since start)` to a bus from sample `s0` for `n` frames.
    @inline(__always) private func voiceFX(_ s0: Int, _ n: Int, pan p: (Float, Float), _ f: (Int) -> Float) {
        for i in 0..<n { let v = f(i); let m = (s0 + i) & mask; fxL[m] += v * p.0; fxR[m] += v * p.1 }
    }

    /// A gain envelope: 0.0001 up to `amp` linearly over `att`, then exponentially down to 0.0001 at `dur` (like the JS gain automation).
    private struct Env {
        let amp: Double, attN: Int, durN: Int
        var g = 0.0001, up = 0.0, ratio = 1.0
        init(amp: Double, att: Double, dur: Double) {
            self.amp = amp
            attN = max(1, Int(att * JourneySynth.sr)); durN = max(attN + 1, Int(dur * JourneySynth.sr))
            up = (amp - 0.0001) / Double(attN)
            ratio = pow(0.0001 / amp, 1 / Double(durN - attN))
        }
        mutating func next(_ i: Int) -> Double {
            if i < attN { g = 0.0001 + up * Double(i); return g }
            if i == attN { g = amp } else { g *= ratio }
            return g
        }
    }

    /// Sleigh bells: follow Santa's position; one jingle cluster per reindeer stride (their legs run on t * 9).
    private func scheduleBells(_ a: Double, _ b: Double) {
        let sc = scene(journey(a)), step = Double.pi * 2 / 9
        var n = Int(ceil(a / step))
        while Double(n) * step < b {
            defer { n += 1 }
            let t = Double(n) * step
            guard let pose = sc.santaPose(t, width: F(W)) else { continue }
            var g = 1.0, pitch = 1.0
            for v in sc.visits {
                let v0 = Double(v.0), v1 = Double(v.1), v2 = Double(v.2), v3 = Double(v.3)
                if t < v0 || t > v3 { continue }
                if t < v1 { g = 0.15 + 0.85 * smoothstep((t - v0) / (v1 - v0)) }
                else if t > v2 { let u = (t - v2) / (v3 - v2); g = 1 - smoothstep(u); pitch = 1 + 0.12 * u }
            }
            if g < 0.02 { continue }
            let p = pan(Double(pose.x) / W * 2 - 1)
            let bursts = 3 + Int(floor(h(n, 5) * 3))
            for i in 0..<bursts {
                let bt = t + Double(i) * 0.05 + h(n, 7 + i) * 0.03        // jittered, so it never sounds mechanical
                let amp = 0.05 * g * (0.6 + 0.4 * h(n, 20 + i))
                let decay = 0.08 + 0.07 * h(n, 30 + i)
                let s0 = sample(bt)
                if s0 < consumed { continue }
                for (j, f) in [2400.0, 3100, 4700, 6200].enumerated() {
                    let freq = f * pitch * (0.985 + 0.03 * h(n * 7 + i, 40 + j))
                    let dur = decay * (1 - Double(j) * 0.1)
                    var env = Env(amp: amp / (1 + Double(j) * 0.5), att: 0.003, dur: dur)
                    let w = 2 * Double.pi * freq / sr
                    voiceFX(s0, Int(dur * sr), pan: p) { i in Float(sin(w * Double(i)) * env.next(i)) }
                }
                // a short burst of band-passed noise: the "tsss" of the bell
                var bp = Biquad(); bp.bandpass(3500 * pitch, q: 2)
                let off = Int(h(n, 50 + i) * 0.5 * sr), nn = Int(0.04 * sr)
                let a0 = amp * 0.6, r = pow(0.0001 / a0, 1 / Double(nn))
                var gn = a0
                voiceFX(s0, nn, pan: p) { i in let v = Float(bp.run(Double(noise6[off + i])) * gn); gn *= r; return v }
            }
        }
    }

    /// Present landing: a soft low "whoomph", then a rising three-note chime, panned to the chimney.
    private func scheduleLandings(_ a: Double, _ b: Double) {
        let sc = scene(journey(a))
        for d in sc.drops where d.tLand >= a && d.tLand < b {
            let s0 = sample(d.tLand)
            if s0 < consumed { continue }
            let p = pan((Double(d.wxPot) - 150 * d.tLand) / W * 2 - 1)
            // whoomph: low-passed noise whose filter closes from 400 to 120 Hz
            var lp = Biquad()
            let nn = Int(0.4 * sr), swept = Int(0.3 * sr), rise = Int(0.01 * sr), fall = Int(0.35 * sr)
            let r = pow(0.0001 / 0.5, 1 / Double(fall - rise))
            var gn = 0.0001
            voiceFX(s0, nn, pan: p) { i in
                if i % 16 == 0 { lp.lowpass(i < swept ? 400 * pow(120.0 / 400, Double(i) / Double(swept)) : 120) }
                if i < rise { gn = 0.0001 + (0.5 - 0.0001) * Double(i) / Double(rise) } else if i == rise { gn = 0.5 } else if i < fall { gn *= r } else { gn = 0.0001 }
                return Float(lp.run(Double(noise6[i])) * gn)
            }
            let i0 = Int(floor(h(d.seed, 21) * 6))
            let pent = [523.25, 587.33, 659.25, 783.99, 880.0, 1046.5, 1174.66, 1318.51]
            for k in 0..<3 {
                let f = pent[i0 + k], nt = d.tLand + 0.05 + Double(k) * 0.11
                for (ff, amp) in [(f, 0.12), (f * 2.76, 0.025)] {
                    var env = Env(amp: amp, att: 0.005, dur: 0.9)
                    let w = 2 * Double.pi * ff / sr
                    voiceFX(sample(nt), Int(0.95 * sr), pan: p) { i in Float(sin(w * Double(i)) * env.next(i)) }
                }
            }
        }
    }

    /// Per-journey event times, seeded so the same journey always sounds the same.
    private func eventTimes(_ store: inout [Int: [(t: Double, h: Double, h2: Double)]], _ k: Int, seed: Int, lo: Double, hi: Double) -> [(t: Double, h: Double, h2: Double)] {
        if let a = store[k] { return a }
        var rng = RNG(seed + k * 31)
        let start = Double(k) * T
        var a: [(t: Double, h: Double, h2: Double)] = []
        var t = start + Double(rng.r(F(lo), F(hi)))
        while t < start + T {
            let hh = Double(rng.u()), hh2 = Double(rng.u())
            a.append((t, hh, hh2))
            t += Double(rng.r(F(lo), F(hi)))
        }
        store[k] = a
        return a
    }

    /// Robin: occasional two- or three-note chirps over the countryside and the village.
    private func scheduleRobins(_ a: Double, _ b: Double) {
        for k in Set([journey(a), journey(b)]) {
            for e in eventTimes(&robins, k, seed: 900, lo: 8, hi: 20) where e.t >= a && e.t < b {
                let w = weights(e.t)
                if w.country + w.village <= 0.5 { continue }
                let p = pan(e.h2 * 2 - 1)
                let notes = 2 + (e.h < 0.5 ? 0 : 1)
                let keyR = Int(floor(e.t * 10 + 0.5))       // JavaScript's Math.round, for a positive number
                for i in 0..<notes {
                    let bt = e.t + Double(i) * 0.13
                    let f0 = 3000 + 1500 * h(keyR, i), f1 = f0 * (1.3 + 0.3 * h(keyR, i + 9))
                    let s0 = sample(bt)
                    if s0 < consumed { continue }
                    let sweep = Int(0.07 * sr)
                    var env = Env(amp: 0.05, att: 0.01, dur: 0.09)
                    var phase = 0.0
                    voiceFX(s0, Int(0.1 * sr), pan: p) { i in
                        let f = i < sweep ? f0 * pow(f1 / f0, Double(i) / Double(sweep)) : f1
                        phase += 2 * Double.pi * f / sr
                        return Float(sin(phase) * env.next(i))
                    }
                }
            }
        }
    }

    /// A faint creak of branches now and then in the forest.
    private func scheduleCreaks(_ a: Double, _ b: Double) {
        for k in Set([journey(a), journey(b)]) {
            for e in eventTimes(&creaks, k, seed: 1300, lo: 6, hi: 14) where e.t >= a && e.t < b {
                if weights(e.t).forest <= 0.5 { continue }
                let s0 = sample(e.t)
                if s0 < consumed { continue }
                let p = pan(e.h2 * 2 - 1)
                var bp = Biquad(); bp.bandpass(320, q: 7)
                let f0 = 70 + 30 * e.h, f1 = 48 + 20 * e.h
                let sweep = Int(0.5 * sr), up = Int(0.15 * sr), end = Int(0.55 * sr)
                var phase = 0.0
                voiceFX(s0, Int(0.6 * sr), pan: p) { i in
                    let f = i < sweep ? f0 * pow(f1 / f0, Double(i) / Double(sweep)) : f1
                    phase += f / sr
                    let saw = 2 * (phase - floor(0.5 + phase))
                    let g: Double = i < up ? 0.0001 + (0.03 - 0.0001) * Double(i) / Double(up) : (i < end ? 0.03 + (0.0001 - 0.03) * Double(i - up) / Double(end - up) : 0.0001)
                    return Float(bp.run(saw) * g)
                }
            }
        }
    }

    /// Gusts: seeded, smooth, only really audible over open countryside (swells of 4-8 s).
    private func gust(_ t: Double) -> Double {
        let k = journey(t), p1 = h(k, 61) * 6.283, p2 = h(k, 62) * 6.283
        let g = sin(t * 0.37 + p1) * sin(t * 0.23 + p2)
        return pow(max(0, g), 1.5) * 1.6
    }

    private func nightActive(_ t: Double) -> Bool {
        let k = journey(t)
        if level < 3 || (everyOther && k % 2 != 0) { return false }
        let s = Double(k) * T + 50
        return t >= s && t < s + SilentNight.verse.total + 1.5
    }

    /// The wind follows the biome under the middle of the screen, crossfading over about 3 s (the weights do that themselves).
    private func updateWind(_ t: Double) {
        if t - lastWind < 0.25 { return }
        lastWind = t
        let w = weights(t), g = gust(t) * w.country
        func mix(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double { w.country * a + w.forest * b + w.village * c + w.town * d }
        let dk = nightActive(t) ? 0.5 : 1.0                                  // 6 dB lower while Silent Night plays
        let rumble = mix(0.9, 0.5, 0.25, 0.12) * (1 + 1.2 * g) * dk
        let whistle = mix(0.6, 0.15, 0.08, 0.04) * (1 + 2.0 * g) * dk
        let lp = exp(w.country * log(6000) + w.forest * log(600) + w.village * log(2500) + w.town * log(1200))
        let wf = 1100 + 300 * sin(t * 0.21 + 1.3) + 400 * g
        windEvents.append((sample(t), rumble * 0.6, whistle * 0.5, lp, wf))
    }

    /// Silent Night on a music box: sine plus quieter partials at x2 and x5.4, soft attack, about 1.6 s decay, slightly detuned.
    private func scheduleMusic(_ a: Double, _ b: Double) {
        let k = journey(a)
        if everyOther && k % 2 != 0 { return }
        let start = Double(k) * T + 50
        for e in SilentNight.verse.notes {
            let t = start + e.t
            if !(t >= a && t < b) { continue }
            let s0 = sample(t)
            if s0 < consumed { continue }
            let det = pow(2, (h(k * 1000 + Int(floor(e.t * 10 + 0.5)), 3) - 0.5) * 6 / 1200)       // +-3 cents
            let amp = e.bass ? 0.25 * 0.16 : 0.16
            for (m, pa) in [(1.0, 1.0), (2.0, 0.35), (5.4, 0.12)] {
                let dec = e.bass ? 2.2 : 1.6
                let dur = dec / (1 + (m > 1 ? (m - 1) * 0.15 : 0))
                var env = Env(amp: amp * pa, att: 0.008, dur: dur)
                let w = 2 * Double.pi * e.f * det * m / sr
                for i in 0..<Int((dec + 0.05) * sr) {
                    let v = i < Int(dur * sr) + 1 ? Float(sin(w * Double(i)) * env.next(i)) : 0
                    mus[(s0 + i) & mask] += v
                }
            }
        }
    }

    /// The music drops by 30 % while the sleigh bells play.
    private func updateDuck(_ t: Double) {
        if level < 3 { return }
        let d = scene(journey(t)).santaPose(t, width: F(W)) != nil ? 0.7 : 1.0
        if d == duck { return }
        duck = d
        duckEvents.append((sample(t), d))
    }

    // MARK: Rendering

    /// The next block of sound (up to `blockFrames` frames) into `left` / `right`.
    func render(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        precondition(frames <= JourneySynth.blockFrames)
        let end = t0 + Double(consumed + frames) / sr
        while until < end {
            let t1 = min(until + 0.25, end)
            scheduleStep(until, t1)
            until = t1
        }
        let aDuck = 1 - exp(-1 / (sr * 0.4)), aWind = 1 - exp(-1 / (sr * 0.2))
        let noiseCount = noise6.count
        for i in 0..<frames {
            let n = consumed + i
            while let e = windEvents.first, e.sample <= n {
                tRumble = e.rumble; tWhistle = e.whistle; tLp = e.lp; tWf = e.wf; windEvents.removeFirst()
            }
            while let e = duckEvents.first, e.sample <= n { duckTarget = e.target; duckEvents.removeFirst() }
            duckState += (duckTarget - duckState) * aDuck
            let m = n & mask
            let fl = Double(fxL[m]) * 0.9, fr = Double(fxR[m]) * 0.9, mu = Double(mus[m]) * duckState
            fxL[m] = 0; fxR[m] = 0; mus[m] = 0
            sendL[i] = Float(fl + mu); sendR[i] = Float(fr + mu)
            // wind (level 2 and up): not sent to the reverb
            var wind = 0.0
            if level >= 2 {
                rumbleG += (tRumble - rumbleG) * aWind; whistleG += (tWhistle - whistleG) * aWind
                lpFreq += (tLp - lpFreq) * aWind; wfFreq += (tWf - wfFreq) * aWind
                if i % 16 == 0 { windLP.lowpass(lpFreq); whistleBP.bandpass(wfFreq, q: 5) }
                let a = rumbleLP.run(Double(noise6[n % noiseCount])) * rumbleG
                let b = whistleBP.run(Double(noise6[(n + Int(2.7 * sr)) % noiseCount])) * whistleG
                wind = windLP.run(a + b) * 0.126
            }
            left[i] = Float(wind); right[i] = Float(wind)
        }
        reverb.process(sendL, channel: 0, frames: frames, out: wetL)
        reverb.process(sendR, channel: 1, frames: frames, out: wetR)
        for i in 0..<frames {
            let n = consumed + i
            let ramp = max(0, min(1, (Double(n) / sr - fadeDelay) / fadeLen))     // master volume: silent for a moment, then fades up
            let mg = Float(volume * ramp)
            left[i] = (left[i] + sendL[i] + 0.25 * wetL[i]) * mg
            right[i] = (right[i] + sendR[i] + 0.25 * wetR[i]) * mg
        }
        comp.process(left, right, frames: frames)
        let makeup: Float = 1.8                  // the mix is gentle: bring it up after the compressor
        for i in 0..<frames { left[i] *= makeup; right[i] *= makeup }
        consumed += frames
    }
}
