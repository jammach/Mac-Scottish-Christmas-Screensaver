import AVFoundation
import Foundation

// Plays the live sound at 1 % volume for a while against a scene clock and reports whether the speakers' side keeps in step with it.
//   build/audioplaytest [seconds=20] [startScene=48] [level=3]
let a = CommandLine.arguments
let seconds = a.count > 1 ? Double(a[1])! : 20, start = a.count > 2 ? Double(a[2])! : 48, level = a.count > 3 ? Int(a[3])! : 3
let wall0 = CACurrentMediaTime()
let clock = { start + (CACurrentMediaTime() - wall0) }
let audio = LiveAudio(options: SoundOptions(level: level, volume: 1, everyOtherJourney: false), designWidth: 1920, sceneTime: clock)
func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6 }
let c0 = cpu()
audio.start()
var worst = 0.0, seen = 0
let end = Date().addingTimeInterval(seconds)
while Date() < end {
    Thread.sleep(forTimeInterval: 1)
    if let p = audio.playingSceneTime {
        let d = p - clock()
        if p > start + 1.2 { worst = max(worst, abs(d)) }
        seen += 1
        print(String(format: "scene clock %.2f  sound %.2f  sound ahead(+)/behind(-) the picture by %+.0f ms", clock(), p, d * 1000))
    } else { print("player not running yet") }
}
audio.stop()
Thread.sleep(forTimeInterval: 0.8)
print(String(format: "worst offset after start: %.0f ms over %d readings; CPU used %.2f s in %.0f s (%.1f %% of one core)", worst * 1000, seen, cpu() - c0, seconds, (cpu() - c0) / seconds * 100))
