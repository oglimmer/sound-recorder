cask "sound-recorder" do
  # version and sha256 are set by "./oglimmer.sh release <version>".
  version "1.0.2"
  sha256 "730b67674c4c091c36491ab539ce118ec826cbcc63e619937fe6c38b89c7879e"

  url "https://github.com/oglimmer/sound-recorder/releases/download/v#{version}/Sound-Recorder.zip"
  name "Sound Recorder"
  desc "Record an output device or app to WAV (front end for catap)"
  homepage "https://github.com/oglimmer/sound-recorder"

  depends_on macos: ">= :sonoma"

  app "Sound Recorder.app"

  caveats <<~EOS
    Install catap (the app needs it):
      uv tool install catap
  EOS
end
