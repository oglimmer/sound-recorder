// Self-check for the catap text parsers. Run by build.sh.
let devices = parseDevices("""
FiiO USB DAC-E10 (default output)
  UID: fiio-out
  [output 0] 2ch 44100 Hz int16
FiiO USB DAC-E10
  UID: fiio-in
  [input 0] 2ch 48000 Hz int16
MacBook Pro Speakers (system output)
  UID: BuiltInSpeakerDevice
  [output 0] 2ch 44100 Hz float32
ZoomAudioDevice
  UID: zoom
  [output 0] 2ch 48000 Hz float32
  [input 0] 2ch 48000 Hz float32
""")
assert(devices == [
    Device(name: "FiiO USB DAC-E10", uid: "fiio-out"),
    Device(name: "MacBook Pro Speakers", uid: "BuiltInSpeakerDevice"),
    Device(name: "ZoomAudioDevice", uid: "zoom"),
], "\(devices)")

let apps = parseApps("""
Status Name                           Bundle ID                                Audio ID   PID
--------------------------------------------------------------------------------------------
♪  Firefox                        org.mozilla.firefox                      146        677
   Discord Helper (Renderer)      com.hnc.Discord.helper.Renderer          147        1420
   Discord                        com.hnc.Discord                          149        1398
   Discord                        com.hnc.Discord                          151        1399
""")
assert(apps == ["Discord", "Discord Helper (Renderer)", "Firefox"], "\(apps)")
print("parser checks ok")
