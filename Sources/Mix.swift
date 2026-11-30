import AVFoundation

enum MixError: Error { case format }

/// Mixes the mic track into the others track and writes `out` in the others file's format.
/// `micOffset`: seconds the mic track starts after the others track (negative: before).
/// The output has the length of the others track. Works in blocks, so memory stays small.
func mixTracks(others: URL, mic: URL, micOffset: Double, to out: URL) throws {
    let a = try AVAudioFile(forReading: others)
    let b = try AVAudioFile(forReading: mic)
    let fmt = a.processingFormat
    let rate = fmt.sampleRate
    let channels = Int(fmt.channelCount)
    guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
          let conv = AVAudioConverter(from: b.processingFormat, to: mono) else { throw MixError.format }
    conv.downmix = true

    let block: AVAudioFrameCount = 16384
    guard let aBuf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: block),
          let mBuf = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: block),
          let inBuf = AVAudioPCMBuffer(pcmFormat: b.processingFormat, frameCapacity: 4096) else { throw MixError.format }

    // Mic samples, converted to the others rate, waiting to be mixed.
    var fifo: [Float] = []
    var micDone = false
    func micSamples(_ n: Int) throws -> [Float] {
        while fifo.count < n && !micDone {
            var readError: Error?
            mBuf.frameLength = 0
            let status = conv.convert(to: mBuf, error: nil) { want, state in
                do {
                    try b.read(into: inBuf, frameCount: min(want, inBuf.frameCapacity))
                } catch { readError = error }
                if inBuf.frameLength == 0 || readError != nil {
                    state.pointee = .endOfStream
                    return nil
                }
                state.pointee = .haveData
                return inBuf
            }
            if let readError, b.framePosition < b.length { throw readError }
            fifo.append(contentsOf: UnsafeBufferPointer(start: mBuf.floatChannelData![0], count: Int(mBuf.frameLength)))
            if status == .endOfStream || status == .error || (mBuf.frameLength == 0 && b.framePosition >= b.length) {
                micDone = true
            }
        }
        let take = min(n, fifo.count)
        var out = Array(fifo.prefix(take))
        fifo.removeFirst(take)
        out += [Float](repeating: 0, count: n - take)
        return out
    }

    var delay = max(0, Int((micOffset * rate).rounded()))       // output frames before the mic starts
    var skip = max(0, Int((-micOffset * rate).rounded()))       // mic frames to drop
    while skip > 0 {
        let s = min(skip, Int(block))
        _ = try micSamples(s)
        skip -= s
    }

    let tmp = out.deletingLastPathComponent().appendingPathComponent(".mix-\(out.lastPathComponent)")
    try? FileManager.default.removeItem(at: tmp)
    do {
        let writer = try AVAudioFile(forWriting: tmp, settings: a.fileFormat.settings,
                                     commonFormat: fmt.commonFormat, interleaved: fmt.isInterleaved)
        while a.framePosition < a.length {
            try a.read(into: aBuf, frameCount: block)
            let n = Int(aBuf.frameLength)
            if n == 0 { break }
            let silent = min(n, delay)
            delay -= silent
            let m = try micSamples(n - silent)
            for c in 0..<channels {
                let d = aBuf.floatChannelData![c]
                for i in 0..<m.count {
                    d[silent + i] = max(-1, min(1, d[silent + i] + m[i]))
                }
            }
            try writer.write(from: aBuf)
        }
    } // writer is closed here
    try? FileManager.default.removeItem(at: out)
    try FileManager.default.moveItem(at: tmp, to: out)
}
