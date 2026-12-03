cask "sound-recorder" do
  # version and sha256 are set by "./oglimmer.sh release <version>".
  version "1.1.3"
  sha256 "88ac2b7904c9d1bcc72c8b625aa464f365ded828d04ec9fe7c4bed2d0e3ffe0e"

  url "https://github.com/oglimmer/sound-recorder/releases/download/v#{version}/Sound-Recorder.zip"
  name "Sound Recorder"
  desc "Record an output device or app to WAV (front end for catap)"
  homepage "https://github.com/oglimmer/sound-recorder"

  depends_on macos: :sonoma

  app "Sound Recorder.app"

  caveats <<~EOS
    Install catap (the app needs it):
      uv tool install catap
  EOS
end
