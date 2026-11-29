# StemDJ for iPhone

The DJ app on iPhone: two decks of stems, keylock, SYNC, karaoke lyrics. Like
the Android app, songs are separated either
- on the iPhone: htdemucs, 4 stems (drums, bass, other, vocals), same C++ as
  Android with ONNX Runtime's Core ML provider (Neural Engine); the model is
  downloaded on first use, or
- on your Mac over Wi‑Fi: BS-RoFormer SW, 6 stems (+ guitar, piano).
The stems are kept on the iPhone.

- Playback engine: the same C++ core as the Android app (`StemDJ/Engine/Core`,
  copied from znikang/ai-stemdj with `scripts/sync_core.sh`), called from Swift
  through a small C bridge (`StemDJ/Engine/StemDJBridge.h`), rendered by an
  `AVAudioSourceNode`.
- Mac link: Bonjour `_stemdj._tcp`, pairing code, upload, stems and lyrics back
  (`StemDJ/Mac/MacClient.swift`; the Mac side is RemoteServer.swift in
  znikang/ai-stemdj-mac, unchanged).

## Build and install (on your Mac)
```
git clone https://github.com/znikang/ai-stemdj-ios && cd ai-stemdj-ios
scripts/build_local.sh          # builds and installs on the connected iPhone
# or, in Xcode:
scripts/fetch_vendor.sh         # once: ONNX Runtime + Eigen into Vendor/
open StemDJ.xcodeproj           # Signing → Team = your Apple ID, then ▶
```
Needs Xcode 15+. After adding or removing source files run
`python3 scripts/gen_xcodeproj.py` (rewrites StemDJ.xcodeproj). First time:
1. Xcode → Settings → Accounts → add your Apple ID (a free one works).
2. iPhone: Settings → Privacy & Security → Developer Mode → on.
3. After installing: Settings → General → VPN & Device Management → trust your
   Apple ID.

With a free Apple ID the app stops opening after 7 days: run the script again.
If Xcode says the bundle id is taken: `STEMDJ_BUNDLE_ID=com.yourname.stemdj scripts/build_local.sh`.

## Licenses
Signalsmith Stretch / Linear: MIT. ONNX Runtime: MIT. Eigen: MPL-2.0. demucs.onnx: MIT. htdemucs weights (Meta): MIT. Separation model (on the Mac): BS-RoFormer
SW by jarredou, CC-BY-NC-SA-4.0 (non-commercial). Lyrics: lrclib.net.
