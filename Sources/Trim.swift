import AVFoundation

/// Frames to keep: from the first loud frame to the last, plus `pad` on each side. nil if nothing is loud.
func trimBounds(frames: Int, pad: Int, isLoud: (Int) -> Bool) -> Range<Int>? {
    guard let first = (0..<frames).first(where: isLoud),
          let last = (0..<frames).last(where: isLoud) else { return nil }
    return max(0, first - pad)..<min(frames, last + 1 + pad)
}

/// Cuts silence (below about -50 dB) from both ends of the file, in place.
/// Returns the length in seconds before and after, and how much was cut from the start; nil if nothing was cut.
// shortcut: reads the whole file into memory (~1.3 GB per hour of stereo), stream it in chunks if recordings get that long.
func trimSilence(_ url: URL, threshold: Float = 0.003, padSeconds: Double = 0.2) throws -> (before: Double, after: Double, start: Double)? {
    let input = try AVAudioFile(forReading: url)
    let format = input.processingFormat
    guard input.length > 0,
          let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(input.length)) else { return nil }
    try input.read(into: buf)
    guard let data = buf.floatChannelData else { return nil }

    let frames = Int(buf.frameLength)
    let channels = Int(format.channelCount)
    let rate = format.sampleRate
    guard let keep = trimBounds(frames: frames, pad: Int(padSeconds * rate), isLoud: { i in
        (0..<channels).contains { abs(data[$0][i]) > threshold }
    }), keep.count < frames else { return nil }

    guard let slice = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(keep.count)) else { return nil }
    for c in 0..<channels {
        slice.floatChannelData![c].update(from: data[c] + keep.lowerBound, count: keep.count)
    }
    slice.frameLength = AVAudioFrameCount(keep.count)

    // Write next to the original, then swap, so a failed write never destroys the recording.
    let tmp = url.deletingLastPathComponent().appendingPathComponent(".trim-\(url.lastPathComponent)")
    try? FileManager.default.removeItem(at: tmp)
    do {
        let output = try AVAudioFile(forWriting: tmp, settings: input.fileFormat.settings,
                                     commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        try output.write(from: slice)
    } // output is closed here
    _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    return (Double(frames) / rate, Double(keep.count) / rate, Double(keep.lowerBound) / rate)
}
