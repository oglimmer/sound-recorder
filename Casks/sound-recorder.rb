cask "sound-recorder" do
  # version and sha256 are set by "./oglimmer.sh release <version>".
  version "1.1.4"
  sha256 "c2cb174425a3b09b5640dbe9a1f9ed801165af986729091ae82e1c2dced59be3"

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
