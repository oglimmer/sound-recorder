cask "sound-recorder" do
  # version and sha256 are set by "./oglimmer.sh release <version>".
  version "1.0.1"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/oglimmer/sound-recorder/releases/download/v#{version}/Sound-Recorder.zip"
  name "Sound Recorder"
  desc "Record an output device or app to WAV (front end for catap)"
  homepage "https://github.com/oglimmer/sound-recorder"

  depends_on macos: ">= :sonoma"

  app "Sound Recorder.app"

  caveats <<~EOS
    The app is ad-hoc signed, so macOS blocks the first start after each install or upgrade.
    Click "Open Anyway" in System Settings > Privacy & Security.

    Install catap (the app needs it):
      uv tool install catap
  EOS
end
