cask "sound-recorder" do
  # version and sha256 are set by "./oglimmer.sh release <version>".
  version "1.1.4"
  sha256 "c2cb174425a3b09b5640dbe9a1f9ed801165af986729091ae82e1c2dced59be3"

  url "https://github.com/oglimmer/sound-recorder/releases/download/v#{version}/Sound-Recorder.zip"
  name "Sound Recorder"
  desc "Record an output device or app to WAV (front end for catap)"
  homepage "https://github.com/oglimmer/sound-recorder"

  depends_on formula: "uv"
  depends_on macos: :sonoma

  app "Sound Recorder.app"

  # Installs the tools the app runs into ~/.local/bin, where the app looks for them.
  # The transcript helper comes from the same tag as the app, so the two match.
  # It needs Apple Silicon; on Intel that step fails and the app keeps transcripts off.
  # The steps run in a sandbox with a temporary HOME, so uv gets the real paths
  # (Dir.home is read when the cask loads, outside the sandbox). brew style flags Dir.home here; it works.
  postflight_steps do
    run "bin/uv",
        base:           :homebrew_prefix,
        env:            {
          "UV_TOOL_DIR"           => "#{Dir.home}/.local/share/uv/tools",
          "UV_TOOL_BIN_DIR"       => "#{Dir.home}/.local/bin",
          "UV_PYTHON_INSTALL_DIR" => "#{Dir.home}/.local/share/uv/python",
          "UV_CACHE_DIR"          => "#{Dir.home}/.cache/uv",
        },
        args:           ["tool", "install", "--force", "catap"],
        must_succeed:   false,
        print_stdout:   true,
        network_access: true,
        writable_paths: [".local", ".cache/uv"],
        writable_base:  :home
    run "bin/uv",
        base:           :homebrew_prefix,
        env:            {
          "UV_TOOL_DIR"           => "#{Dir.home}/.local/share/uv/tools",
          "UV_TOOL_BIN_DIR"       => "#{Dir.home}/.local/bin",
          "UV_PYTHON_INSTALL_DIR" => "#{Dir.home}/.local/share/uv/python",
          "UV_CACHE_DIR"          => "#{Dir.home}/.cache/uv",
        },
        args:           ["tool", "install", "--force", "git+https://github.com/oglimmer/sound-recorder@v#{version}#subdirectory=transcribe"],
        must_succeed:   false,
        print_stdout:   true,
        network_access: true,
        writable_paths: [".local", ".cache/uv"],
        writable_base:  :home
  end

  caveats <<~EOS
    Sound Recorder needs catap and, for transcripts, sr-transcribe.
    The install put both into ~/.local/bin with uv. If that failed, run:
      uv tool install catap
      uv tool install "git+https://github.com/oglimmer/sound-recorder@v#{version}#subdirectory=transcribe"
  EOS
end
