# Lillo

I built Lillo for the Mac so I could dictate into the app I’m working in and come back to my meeting notes later. It started as a customization of [Handy](https://github.com/cjpais/Handy). This is the native rebuild in SwiftUI and AppKit.

![Lillo turns a spoken request to reschedule a review into a message for Maya](docs/dictation.gif)

[Watch the demo on Lillo’s site](https://darkgoldenrod-dunlin-324840.hostingersite.com/). It uses scripted speech.

[Getting started](https://darkgoldenrod-dunlin-324840.hostingersite.com/docs/) · [Dictation](https://darkgoldenrod-dunlin-324840.hostingersite.com/docs/?page=dictation) · [Meetings](https://darkgoldenrod-dunlin-324840.hostingersite.com/docs/?page=meetings)

## Download the beta

[Download Lillo from Releases](https://github.com/seanalvinjones/lillo/releases). You need an Apple silicon Mac (M1 or later) running macOS 26 or later.

1. Open the disk image and drag Lillo into Applications.
2. Open Lillo. macOS will block it the first time because this beta isn’t notarized by Apple yet.
3. Go to **System Settings → Privacy & Security**, scroll down to Security and click **Open Anyway**.

Setup then asks for Microphone, Accessibility and Input Monitoring.

## Dictation

Hold **Fn** while you speak and release it to paste. For a longer thought, double-tap **Fn** and press it again when you’re done. You can change the shortcut in General.

I often change my mind halfway through a sentence. With polishing on, Lillo asks the model to keep the correction and the rest of the sentence.

> Send the deck to Sam, oh actually never mind, I mean Maya, before lunch.

The result I got with a local model was “Send the deck to Maya before lunch.” Results vary by model and prompt. If polishing times out, Lillo keeps the unpolished text.

![Practice dictation during setup](docs/practice.png)

## How a recording reaches the cursor

If I cancel a recording and start again, I don’t want the first transcript showing up in the middle of my next sentence. The [recording controller](sources/lillonative/native-recording.swift) gives each recording an ID and checks it before pasting. Cancelling clears that ID.

If streaming fails, Lillo can still transcribe the saved audio.

## Meeting notes

When a supported call app or browser uses the microphone, Lillo can [ask me to record](sources/lillonative/call-prompt.swift). I decide whether to start. When I stop, Lillo finishes the transcript and queues a [local summary](sources/lillonative/native-meeting-model.swift) using Ollama. My own notes stay separate.

![A sample meeting with a summary and next steps](docs/meetings.png)

## Connect an assistant

The [read-only MCP server](mcp/lillo.py) lets an assistant search completed meetings and dictations, then read a transcript or summary. This copy reads only the portfolio library. To try it, configure your client to run the following command with an absolute path.

```sh
/usr/bin/python3 -I /absolute/path/to/lillo/mcp/lillo.py
```

The server runs locally. The client may send text to its provider. The beta download can connect your assistant from its MCP page. That helper is separate from this preview.

## Build the source preview on macOS

Choose **Explore Preview** in setup to browse the app without a speech engine. This preview builds the native interface and core logic. Live dictation requires separate speech workers and model files. The source here is an earlier preview and trails the beta download.

The supported target is an Apple silicon Mac (M1 or later) running macOS 26 or later. Other Mac configurations haven’t been verified. To build, install Swift 6.2 or later, Homebrew and Apple’s Command Line Tools or Xcode. I built it on Apple silicon with Swift 6.4 and the macOS 26.5 SDK.

```sh
brew install swift sqlite
export LILLO_SQLITE_LIB_DIR="$(brew --prefix sqlite)/lib"
bash scripts/swift-native.sh build --jobs 2
```

The built executable is in `.build/debug/LilloNative`. The build script prefers Homebrew Swift and the macOS 26 SDK when available. If your macOS 27 SDK is missing the SwiftUI State macro plugin, set `LILLO_SDK_PATH` to the path of a macOS 26 SDK.

## Where the data goes

The [library reader](sources/lillocore/library-store.swift) opens older SQLite databases read-only. I use a recent SQLite build because the system version failed to open a closed database in write-ahead logging mode when the sidecar files were missing. [Native meetings](sources/lillocore/native-meetings.swift) have their own storage.

The preview uses `~/Library/Application Support/ca.theliminals.lillo.portfolio`. Recordings and transcripts can contain sensitive information. Optional [text cleanup](sources/lillocore/polishing-provider.swift) can send text to a configured provider. Check the endpoint before using private material.

## Credits

- [Handy](notices/handy.txt) by CJ Pais was the starting point for the earlier app.
- [LT Museum Light](sources/lillonative/resources/lt-museum-license.txt) by LyonsType is used for headings and the Lillo wordmark. [Inter](sources/lillonative/resources/inter-ofl.txt) is used for body text and controls. Both are licensed under the SIL Open Font License 1.1.
- The sidebar uses [Lucide](notices/lucide.txt), including artwork derived from Feather. The [MCP symbol](https://github.com/modelcontextprotocol/docs) is credited to [Anthropic and contributors](notices/mcp.txt).
- [SQLite](https://www.sqlite.org/copyright.html) is linked locally.

The third-party notices apply to their respective work. No license is included for the original Lillo code, branding or station artwork.
