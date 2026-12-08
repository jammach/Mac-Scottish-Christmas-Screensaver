import AVFoundation
import Foundation
import ScreenSaver

// MARK: - Options (kept in the saver's own preferences; sound is off until someone turns it on)

struct SoundOptions {
    var level = 0                      // 0 off | 1 effects only | 2 + wind ambience | 3 everything (adds "Silent Night")
    var volume = 40                    // 0 ... 100
    var everyOtherJourney = true       // "Silent Night" on every other journey (about every 3.7 minutes) rather than every journey

    static func defaults(for bundle: Bundle) -> ScreenSaverDefaults? {
        guard let id = bundle.bundleIdentifier, let d = ScreenSaverDefaults(forModuleWithName: id) else { return nil }
        d.register(defaults: ["sound": 0, "volume": 40, "silentNight": 1])
        return d
    }

    static func load(from bundle: Bundle) -> SoundOptions {
        var o = SoundOptions()
        if let d = defaults(for: bundle) {
            o.level = d.integer(forKey: "sound"); o.volume = d.integer(forKey: "volume"); o.everyOtherJourney = d.integer(forKey: "silentNight") != 0
        }
        // for testing without opening the options sheet
        let env = ProcessInfo.processInfo.environment
        if let v = env["SCOTTISH_CHRISTMAS_SOUND"], let n = Int(v) { o.level = n }
        if let v = env["SCOTTISH_CHRISTMAS_VOLUME"], let n = Int(v) { o.volume = n }
        o.level = max(0, min(3, o.level)); o.volume = max(0, min(100, o.volume))
        return o
    }

    func save(to bundle: Bundle) {
        guard let d = SoundOptions.defaults(for: bundle) else { return }
        d.set(level, forKey: "sound"); d.set(volume, forKey: "volume"); d.set(everyOtherJourney ? 1 : 0, forKey: "silentNight")
        d.synchronize()
    }
}

// MARK: - Live playback

/// Plays the synth through the speakers, lined up with the scene clock. The synth renders ahead on its own queue in short blocks
/// (about 8 ms of work for every 370 ms of sound), so nothing here touches the thread that draws the picture.
final class LiveAudio {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let queue = DispatchQueue(label: "scottishchristmas.audio", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var synth: JourneySynth?
    private var queuedFrames = 0                    // on `queue`
    private var running = false                     // on `queue`
    private var configObserver: NSObjectProtocol?
    private var startSceneTime: Double?
    private let options: SoundOptions
    private let designWidth: Double
    private let sceneTime: () -> Double

    private static let aheadFrames = Int(5 * JourneySynth.sr)       // keep about five seconds queued
    private static let lead = 1.0                                   // seconds between asking for sound and hearing it

    /// `sceneTime()` is the scene clock for the picture right now (seconds).
    init(options: SoundOptions, designWidth: Double, sceneTime: @escaping () -> Double) {
        self.options = options; self.designWidth = designWidth; self.sceneTime = sceneTime
    }

    func start() {
        queue.async { [self] in
            guard !running else { return }
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: JourneySynth.sr, channels: 2, interleaved: false)!
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = 1
            // sample 0 of the sound belongs to the scene time the picture will have `lead` seconds from now
            let hostNow = mach_absolute_time()                     // the same instant as the scene clock reading below
            let startScene = sceneTime() + LiveAudio.lead
            startSceneTime = startScene
            synth = JourneySynth(level: options.level, volume: Double(options.volume), everyOtherSilentNight: options.everyOtherJourney,
                                 designWidth: designWidth, startScene: startScene, fadeDelay: 0.5, fadeLength: 2)
            engine.prepare()
            do { try engine.start() } catch { synth = nil; return }
            running = true
            fill()
            player.play(at: AVAudioTime(hostTime: hostNow + LiveAudio.hostTicks(seconds: LiveAudio.lead)))
            configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                self?.queue.async { self?.recover() }          // a different output (headphones, an HDMI display) was chosen
            }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.1, repeating: 0.1)
            t.setEventHandler { [weak self] in self?.fill() }
            t.resume()
            timer = t
        }
    }

    /// Fades the sound out and shuts everything down (sound must not carry on after the picture has gone, or cut off with a click).
    func stop(fade: TimeInterval = 0.4) {
        queue.async { [self] in
            guard running else { return }
            running = false
            timer?.cancel(); timer = nil
            if let o = configObserver { NotificationCenter.default.removeObserver(o); configObserver = nil }
            let steps = 16
            for s in 1...steps {
                engine.mainMixerNode.outputVolume = Float(1 - Double(s) / Double(steps))
                Thread.sleep(forTimeInterval: fade / Double(steps))
            }
            player.stop(); engine.stop()
            engine.detach(player)
            synth = nil
        }
    }

    /// For tests: the scene time that the sound being rendered to the speakers right now belongs to (the speakers' own delay is not included).
    var playingSceneTime: Double? {
        guard let s = startSceneTime, let nt = player.lastRenderTime, nt.isSampleTimeValid, let pt = player.playerTime(forNodeTime: nt) else { return nil }
        return s + Double(pt.sampleTime) / pt.sampleRate
    }

    // MARK: Internals (all on `queue`)

    private func fill() {
        guard running, let synth else { return }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: JourneySynth.sr, channels: 2, interleaved: false)!
        while queuedFrames < LiveAudio.aheadFrames {
            let n = JourneySynth.blockFrames
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)), let ch = buf.floatChannelData else { return }
            synth.render(frames: n, left: ch[0], right: ch[1])
            buf.frameLength = AVAudioFrameCount(n)
            queuedFrames += n
            player.scheduleBuffer(buf) { [weak self] in self?.queue.async { self?.queuedFrames -= n } }
        }
    }

    private func recover() {
        guard running else { return }
        if !engine.isRunning { try? engine.start() }
        if !player.isPlaying { player.play() }
    }

    private static func hostTicks(seconds: Double) -> UInt64 {
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
        return UInt64(seconds * 1e9 * Double(tb.denom) / Double(tb.numer))
    }
}
