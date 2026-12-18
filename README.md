# Lillo

I built Lillo for the Mac so I could dictate into the app I’m working in and come back to my meeting notes later. It started as a customization of [Handy](https://github.com/cjpais/Handy). This is the native rebuild in SwiftUI and AppKit.

![Lillo turns a spoken request to reschedule a review into a message for Maya](docs/dictation.gif)

[Watch the demo on Lillo’s site](https://darkgoldenrod-dunlin-324840.hostingersite.com/). It uses scripted speech.

## Dictation

If I cancel a recording and start again, I don’t want the first transcript showing up in the middle of my next sentence. The [recording controller](sources/lillonative/native-recording.swift) gives each recording an ID and checks it before pasting. Cancelling clears that ID.

If streaming fails, Lillo can still transcribe the saved audio.

## Meeting notes

When a supported call app or browser uses the microphone, Lillo can [ask me to record](sources/lillonative/call-prompt.swift). I decide whether to start. When I stop, Lillo finishes the transcript and queues a [local summary](sources/lillonative/native-meeting-model.swift) using Ollama. My own notes stay separate.

Here’s a sample design review from the earlier interface on the landing page.

![Lillo’s meeting workspace with a sample design review, personal notes and a question about what will ship](docs/workspace-dark.webp)

## Build on macOS

This preview builds the native interface and core logic. Live dictation requires separate speech workers and model files. The signed app bundle isn’t included.

You’ll need macOS 26 or later, Swift 6.2 or later, Homebrew and Apple’s Command Line Tools or Xcode. I built it on Apple silicon with Swift 6.4 and the macOS 26.5 SDK.

```sh
brew install swift sqlite
export LILLO_SQLITE_LIB_DIR="$(brew --prefix sqlite)/lib"
bash scripts/swift-native.sh build --jobs 2
```

The build script prefers Homebrew Swift and the macOS 26 SDK when available. If your macOS 27 SDK is missing the SwiftUI State macro plugin, set `LILLO_SDK_PATH` to the path of a macOS 26 SDK.

## Where the data goes

The [library reader](sources/lillocore/library-store.swift) opens older SQLite databases read-only. I use a recent SQLite build because the system version failed to open a closed database in write-ahead logging mode when the sidecar files were missing. [Native meetings](sources/lillocore/native-meetings.swift) have their own storage.

The preview uses `~/Library/Application Support/ca.theliminals.lillo.portfolio`. Recordings and transcripts can contain sensitive information. Optional [text cleanup](sources/lillocore/polishing-provider.swift) can send text to a configured provider. Check the endpoint before using private material.

## Credits

[Handy](notices/handy.txt) by CJ Pais was the starting point for the earlier app. The sidebar uses [Lucide icons](notices/lucide.txt), including artwork derived from Feather. [Inter](sources/lillonative/resources/inter-ofl.txt) and [Corben](sources/lillonative/resources/corben-ofl.txt) ship under the SIL Open Font License. [SQLite](https://www.sqlite.org/copyright.html) is linked locally.

The third-party notices apply to their respective work. No license is included for the original Lillo code, branding or station artwork.
