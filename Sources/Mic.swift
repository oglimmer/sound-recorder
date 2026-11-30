import AVFoundation
import CoreAudio

enum MicError: LocalizedError {
    case noDevice(String), setDevice(OSStatus), noPermission
    var errorDescription: String? {
        switch self {
        case .noDevice(let uid): "Microphone not found: \(uid)"
        case .setDevice(let s): "Could not select the microphone (error \(s))"
        case .noPermission: "No microphone permission. Allow it in System Settings > Privacy & Security > Microphone."
        }
    }
}

func audioDeviceID(uid: String) -> AudioDeviceID? {
    var id = AudioDeviceID(0)
    var cfUID = uid as CFString
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    let status = withUnsafeMutablePointer(to: &cfUID) { p in
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                   UInt32(MemoryLayout<CFString>.size), p, &size, &id)
    }
    return status == noErr && id != 0 ? id : nil
}

/// Records one input device to a 16-bit, 48 kHz mono WAV file. Shared, not exclusive: other apps
/// (Zoom, Meet) keep using the same microphone.
final class MicRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let deviceID: AudioDeviceID
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private let fileFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: false)!
    private let lock = NSLock()
    private var started = false
    private var framesWritten: AVAudioFramePosition = 0
    private var observer: NSObjectProtocol?
    /// Host time of the first recorded sample, 0 until the first buffer arrives.
    private(set) var firstHostTime: UInt64 = 0

    init(deviceUID: String, url: URL) throws {
        guard let id = audioDeviceID(uid: deviceUID) else { throw MicError.noDevice(deviceUID) }
        deviceID = id
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        try connect()
        // A call app can change the device settings (sample rate) mid-call. The engine then stops: start it again.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in self?.restart() }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// Selects the device and installs the tap in the device's own format.
    private func connect() throws {
        let input = engine.inputNode
        var dev = deviceID
        let status = AudioUnitSetProperty(input.audioUnit!, kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global, 0, &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else { throw MicError.setDevice(status) }
        // Use inputFormat (the device), not outputFormat: that one keeps the old device's rate,
        // and a tap in the wrong format gets no audio at all.
        let format = input.inputFormat(forBus: 0)
        guard let conv = AVAudioConverter(from: format, to: fileFormat) else { throw MicError.setDevice(-1) }
        conv.downmix = true
        lock.withLock { converter = conv }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buf, time in
            self?.write(buf, at: time)
        }
        engine.prepare()
    }

    private func write(_ buf: AVAudioPCMBuffer, at time: AVAudioTime) {
        lock.lock()
        defer { lock.unlock() }
        guard let file, let converter else { return }
        if firstHostTime == 0 { firstHostTime = time.hostTime }
        // Fill gaps (engine restarts, dropped buffers) with silence, so the track stays in time with the others.
        let at = AVAudioTime.seconds(forHostTime: time.hostTime) - AVAudioTime.seconds(forHostTime: firstHostTime)
        let gap = AVAudioFramePosition(at * fileFormat.sampleRate) - framesWritten
        if gap > AVAudioFramePosition(fileFormat.sampleRate / 20),
           let silence = AVAudioPCMBuffer(pcmFormat: fileFormat, frameCapacity: AVAudioFrameCount(gap)) {
            silence.frameLength = AVAudioFrameCount(gap) // buffers start zeroed
            if (try? file.write(from: silence)) != nil { framesWritten += gap }
        }
        let capacity = AVAudioFrameCount(Double(buf.frameLength) * fileFormat.sampleRate / buf.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: fileFormat, frameCapacity: capacity) else { return }
        var given = false
        converter.convert(to: out, error: nil) { _, state in
            if given { state.pointee = .noDataNow; return nil }
            given = true
            state.pointee = .haveData
            return buf
        }
        if out.frameLength > 0, (try? file.write(from: out)) != nil { framesWritten += AVAudioFramePosition(out.frameLength) }
    }

    private func restart() {
        guard lock.withLock({ started && file != nil }) else { return }
        engine.inputNode.removeTap(onBus: 0)
        do {
            try connect()
            try engine.start()
        } catch {
            NSLog("Sound Recorder: microphone restart failed: \(error)")
        }
    }

    /// Safe to call from any thread, more than once.
    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        if started { return }
        started = true
        try engine.start()
    }

    /// Stops and closes the file.
    func stop() {
        lock.withLock { started = false }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.withLock {
            file = nil
            converter = nil
        }
    }
}

/// Asks for microphone permission once. Returns true if allowed.
func micPermission() async -> Bool {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: return true
    case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
    default: return false
    }
}
