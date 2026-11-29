# StemDJ for iPhone

The DJ app on iPhone: two decks of 6 stems (drums, bass, other, vocals,
guitar, piano), keylock, SYNC, karaoke lyrics. Songs are separated on your Mac
(StemDJ for Mac, BS-RoFormer SW) over Wi‑Fi, exactly like the Android app, and
the stems are kept on the iPhone.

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
open StemDJ.xcodeproj           # or in Xcode: Signing → Team = your Apple ID, then ▶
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
Signalsmith Stretch / Linear: MIT. Separation model (on the Mac): BS-RoFormer
SW by jarredou, CC-BY-NC-SA-4.0 (non-commercial). Lyrics: lrclib.net.
