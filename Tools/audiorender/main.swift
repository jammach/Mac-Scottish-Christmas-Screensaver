import Foundation

// Renders the saver's sound for a stretch of scene time to a 16-bit stereo WAV, through the same synth the live saver uses.
//   build/audiorender <level 1-3> <volume 0-100> <startSceneSeconds> <seconds> <silentNight 0=every journey|1=every other> <out.wav> [designWidth]
let a = CommandLine.arguments
guard a.count >= 7 else { print("usage: audiorender level volume start seconds silentNight out.wav [designWidth]"); exit(1) }
let level = Int(a[1])!, volume = Double(a[2])!, start = Double(a[3])!, seconds = Double(a[4])!, sn = Int(a[5])! != 0
let width = a.count > 7 ? Double(a[7])! : 1920
let synth = JourneySynth(level: level, volume: volume, everyOtherSilentNight: sn, designWidth: width, startScene: start, fadeDelay: 0, fadeLength: 0.05)
let sr = Int(JourneySynth.sr), total = Int(seconds * JourneySynth.sr)
var L = [Float](repeating: 0, count: total), R = [Float](repeating: 0, count: total)
let t0 = Date()
var done = 0
L.withUnsafeMutableBufferPointer { lp in R.withUnsafeMutableBufferPointer { rp in
    while done < total {
        let n = min(JourneySynth.blockFrames, total - done)
        synth.render(frames: n, left: lp.baseAddress! + done, right: rp.baseAddress! + done)
        done += n
    }
} }
var out = Data()
func u32(_ v: UInt32) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 4)) }
func u16(_ v: UInt16) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 2)) }
out.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + total * 4)); out.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(2)
u32(UInt32(sr)); u32(UInt32(sr * 4)); u16(4); u16(16); out.append("data".data(using: .ascii)!); u32(UInt32(total * 4))
for i in 0..<total {
    for v in [L[i], R[i]] { var x = Int16(max(-1, min(1, v)) * 32767).littleEndian; out.append(Data(bytes: &x, count: 2)) }
}
try! out.write(to: URL(fileURLWithPath: a[6]))
print(String(format: "rendered %.0f s of sound in %.1f s", seconds, Date().timeIntervalSince(t0)))
