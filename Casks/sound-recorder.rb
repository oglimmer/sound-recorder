cask "sound-recorder" do
  # version and sha256 are set by "./oglimmer.sh release <version>".
  version "1.0.3"
  sha256 "660595c0c6dba89f0210ef193abcd07944a4c14438c4bc10c8b8b228d0d15665"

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
