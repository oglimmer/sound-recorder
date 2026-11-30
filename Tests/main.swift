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
let inputs = parseDevices("""
FiiO USB DAC-E10 (default output)
  UID: fiio-out
  [output 0] 2ch 44100 Hz int16
Jabra Speak 710 (default input)
  UID: jabra-in
  [input 0] 1ch 16000 Hz int16
ZoomAudioDevice
  UID: zoom
  [output 0] 2ch 48000 Hz float32
  [input 0] 2ch 48000 Hz float32
""", kind: "input")
assert(inputs == [Device(name: "Jabra Speak 710", uid: "jabra-in"), Device(name: "ZoomAudioDevice", uid: "zoom")], "\(inputs)")

let apps = parseApps("""
Status Name                           Bundle ID                                Audio ID   PID
--------------------------------------------------------------------------------------------
♪  Firefox                        org.mozilla.firefox                      146        677
   Discord Helper (Renderer)      com.hnc.Discord.helper.Renderer          147        1420
   Discord                        com.hnc.Discord                          149        1398
   Discord                        com.hnc.Discord                          151        1399
""")
assert(apps == ["Discord", "Discord Helper (Renderer)", "Firefox"], "\(apps)")
let models = parseModelInfo("""
Warning: something
{"models": [{"id": "mlx-community/Qwen3-ASR-1.7B-8bit", "name": "Qwen3-ASR 1.7B (8-bit)", "path": "/x/models--q", "downloaded": true, "bytes": 2467856503}]}
""")
assert(models == [ModelInfo(id: "mlx-community/Qwen3-ASR-1.7B-8bit", name: "Qwen3-ASR 1.7B (8-bit)",
                            path: "/x/models--q", downloaded: true, bytes: 2467856503)], "\(models)")
assert(parseModelInfo("not json").isEmpty)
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

// mixTracks: others = 2 s silence (44.1 kHz stereo), mic = 1 s with a tone from 0.5 s to 1.0 s (48 kHz mono).
func writeWAV(_ url: URL, rate: Double, channels: AVAudioChannelCount, seconds: Double, tone: Range<Double>?) {
    let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
    let n = AVAudioFrameCount(seconds * rate)
    let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: n)!
    b.frameLength = n
    for c in 0..<Int(channels) {
        for i in 0..<Int(n) {
            b.floatChannelData![c][i] = tone.map { $0.contains(Double(i) / rate) ? 0.5 * sin(Float(i) * 0.06) : 0 } ?? 0
        }
    }
    let w = try! AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
    ])
    try! w.write(from: b)
}
func loudRange(_ url: URL) -> (Double, Double, Double) {
    let f = try! AVAudioFile(forReading: url)
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try! f.read(into: b)
    let r = f.processingFormat.sampleRate
    let d = b.floatChannelData!
    let loud = trimBounds(frames: Int(b.frameLength), pad: 0) { abs(d[0][$0]) > 0.01 && abs(d[1][$0]) > 0.01 }!
    return (Double(loud.lowerBound) / r, Double(loud.upperBound) / r, Double(f.length) / r)
}
let tmpDir = FileManager.default.temporaryDirectory
let others = tmpDir.appendingPathComponent("mix-others.wav")
let micWav = tmpDir.appendingPathComponent("mix-mic.wav")
let mixed = tmpDir.appendingPathComponent("mix-out.wav")
writeWAV(others, rate: 44100, channels: 2, seconds: 2, tone: nil)
writeWAV(micWav, rate: 48000, channels: 1, seconds: 1, tone: 0.5..<1.0)
for (offset, start) in [(0.25, 0.75), (-0.25, 0.25), (0.0, 0.5)] {
    try! mixTracks(others: others, mic: micWav, micOffset: offset, to: mixed)
    let (s, e, len) = loudRange(mixed)
    assert(abs(s - start) < 0.01 && abs(e - (start + 0.5)) < 0.01, "offset \(offset): tone at \(s)..\(e)")
    assert(abs(len - 2) < 0.001, "length \(len)")
}
for u in [others, micWav, mixed] { try? FileManager.default.removeItem(at: u) }
print("mix checks ok")

let raw = """
Recording... (Ctrl+C to stop)
Recorded 9.69 seconds
Warning: the capture contained only silence.
If audio was playing, macOS may have zeroed the capture because this
terminal lacks permission. Check System Settings > Privacy & Security >
Screen & System Audio Recording, then restart the terminal app.
Saved to: x.wav

"""
let cleaned = cleanCatapLog(raw, withMic: true)
assert(!cleaned.contains("terminal") && !cleaned.contains("Ctrl+C"), cleaned)
assert(cleaned.contains("The output track is silent.") && cleaned.contains("Recording...\n") && cleaned.contains("Saved to: x.wav"), cleaned)
assert(cleanCatapLog(raw, withMic: false).contains("The recording is silent."))
print("log checks ok")

assert(parseWordList("# header\nClaude\n\n  Widget Team  \nAcme # comment\nClaude\n") == ["Claude", "Widget Team", "Acme"])
print("word list checks ok")

assert(parseClaudeStatus("""
{
  "loggedIn": true,
  "authMethod": "claude.ai",
  "email": "a@b.c",
  "subscriptionType": "max"
}
""") == ClaudeStatus(loggedIn: true, email: "a@b.c", subscriptionType: "max"))
assert(parseClaudeStatus("{\"loggedIn\": false}") == ClaudeStatus(loggedIn: false))
assert(parseClaudeStatus("error: unknown command") == nil)
