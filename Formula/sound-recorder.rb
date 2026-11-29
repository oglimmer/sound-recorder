class SoundRecorder < Formula
  desc "Record an output device or app to WAV (front end for catap)"
  homepage "https://github.com/oglimmer/sound-recorder"
  # Set by "./oglimmer.sh release <version>". No checksum: a file cannot hold the hash of its own commit.
  url "https://github.com/oglimmer/sound-recorder.git", tag: "v1.0.1"
  head "https://github.com/oglimmer/sound-recorder.git", branch: "master"
  depends_on :macos

  def install
    system "./oglimmer.sh", "build"
    prefix.install "Sound Recorder.app"
  end

  def caveats
    <<~EOS
      Copy the app to /Applications:
        rm -rf "/Applications/Sound Recorder.app" && cp -R "#{opt_prefix}/Sound Recorder.app" /Applications/
      Install catap (the app needs it):
        uv tool install catap
      After each upgrade, copy the app again and allow it again in
      System Settings > Privacy & Security > Screen & System Audio Recording.
    EOS
  end

  test do
    assert_path_exists prefix/"Sound Recorder.app/Contents/MacOS/SoundRecorder"
  end
end
