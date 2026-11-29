// Self-check for the catap text parsers. Run by ./oglimmer.sh build.
let devices = parseDevices("""
FiiO USB DAC-E10 (default output)
  UID: fiio-out
  [output 0] 2ch 44100 Hz int16
FiiO USB DAC-E10
  UID: fiio-in
  [input 0] 2ch 48000 Hz int16
MacBook Pro Speakers (system output)
  UID: BuiltInSpeakerDevice
  [output 0] 2ch 44100 Hz float32
ZoomAudioDevice
  UID: zoom
  [output 0] 2ch 48000 Hz float32
  [input 0] 2ch 48000 Hz float32
""")
assert(devices == [
    Device(name: "FiiO USB DAC-E10", uid: "fiio-out"),
    Device(name: "MacBook Pro Speakers", uid: "BuiltInSpeakerDevice"),
    Device(name: "ZoomAudioDevice", uid: "zoom"),
], "\(devices)")

let apps = parseApps("""
Status Name                           Bundle ID                                Audio ID   PID
--------------------------------------------------------------------------------------------
♪  Firefox                        org.mozilla.firefox                      146        677
   Discord Helper (Renderer)      com.hnc.Discord.helper.Renderer          147        1420
   Discord                        com.hnc.Discord                          149        1398
   Discord                        com.hnc.Discord                          151        1399
""")
assert(apps == ["Discord", "Discord Helper (Renderer)", "Firefox"], "\(apps)")
print("parser checks ok")

// trimBounds
assert(trimBounds(frames: 10, pad: 1) { $0 == 4 || $0 == 6 } == 3..<8)
assert(trimBounds(frames: 10, pad: 5) { $0 == 4 } == 0..<10)
assert(trimBounds(frames: 10, pad: 1) { _ in false } == nil)

// trimSilence on a real 16-bit WAV: 1 s silence, 0.5 s tone, 1 s silence.
import AVFoundation
let rate = 44100.0
let url = FileManager.default.temporaryDirectory.appendingPathComponent("trim-check.wav")
let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
let tone = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 110250)!
tone.frameLength = 110250
for c in 0..<2 {
    for i in 0..<110250 {
        tone.floatChannelData![c][i] = (44100..<66150).contains(i) ? 0.5 * sin(Float(i) * 0.06) : 0
    }
}
do {
    let f = try! AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
    ])
    try! f.write(from: tone)
}
let result = try! trimSilence(url)!
assert(abs(result.before - 2.5) < 0.01, "\(result)")
assert(abs(result.after - 0.9) < 0.01, "\(result)") // 0.5 s tone + 2 x 0.2 s pad
assert(try! AVAudioFile(forReading: url).fileFormat.settings[AVLinearPCMBitDepthKey] as? Int == 16)
assert(try! trimSilence(url) == nil, "second trim must change nothing")
try? FileManager.default.removeItem(at: url)
print("trim checks ok")
