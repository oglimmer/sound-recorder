cask "sound-recorder" do
  # version and sha256 are set by "./oglimmer.sh release <version>".
  version "1.1.1"
  sha256 "d31ca86b50d6037a8d9956912d252c0bf6794b3d55078457fd1c04489046ae9d"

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
