# Lillo

I built Lillo for the Mac so I could dictate into the app I’m working in and come back to my meeting notes later. It started as a customization of [Handy](https://github.com/cjpais/Handy). This is the native rebuild in SwiftUI and AppKit.

![Lillo turns a spoken request to reschedule a review into a message for Maya](docs/dictation.gif)

[Watch the demo on Lillo’s site](https://darkgoldenrod-dunlin-324840.hostingersite.com/). It uses scripted speech.

[Getting started](https://darkgoldenrod-dunlin-324840.hostingersite.com/docs/) · [Pricing](https://darkgoldenrod-dunlin-324840.hostingersite.com/pricing/) · [Changelog](https://darkgoldenrod-dunlin-324840.hostingersite.com/changelog/) · [Support](https://darkgoldenrod-dunlin-324840.hostingersite.com/support/) · [Sponsor](https://github.com/sponsors/seanalvinjones)

## Download the beta

[Download Lillo 1.1.36](https://github.com/seanalvinjones/lillo/releases/tag/v1.1.36). You need an Apple silicon Mac (M1 or later) running macOS 26 or later. The download is about 714 MB because the speech model is included.

1. Open the disk image and drag Lillo into Applications.
2. Open Lillo. macOS will block it the first time because this beta isn’t notarized by Apple yet.
3. Go to **System Settings → Privacy & Security**, scroll down to Security and click **Open Anyway**.

Setup then asks for Microphone, Accessibility and Input Monitoring. [Getting started](https://darkgoldenrod-dunlin-324840.hostingersite.com/docs/) covers each step.

## Free and Lillo Pro

There’s nothing to pay while Lillo is in beta. Everything is free to use while you test, Lillo Pro included.

| | Free | Lillo Pro |
| --- | --- | --- |
| Price | $0 | $25 once until the beta is over, regularly $49 |
| Dictation, meeting notes and polishing | Yes | Yes |
| Searchable history and custom words | Yes | Yes |
| MCP connections for your assistants | | Yes |
| Command line | | Yes |
| Updates | Unlimited | Unlimited |

Lillo Pro is a one-time price in US dollars, before tax. [Compare it with a subscription](https://darkgoldenrod-dunlin-324840.hostingersite.com/pricing/).

## Dictation

Hold **Fn** while you speak and release it to paste. For a longer thought, double-tap **Fn** and press it again when you’re done. You can change the shortcut in General.

I often change my mind halfway through a sentence. With polishing on, Lillo asks the model to keep the correction and the rest of the sentence.

> Send the deck to Sam, oh actually never mind, I mean Maya, before lunch.

The result I got with a local model was “Send the deck to Maya before lunch.” Results vary by model and prompt. If polishing times out, Lillo keeps the unpolished text.

Speech recognition runs on your Mac. Polishing can use a local model or your own API key. With a cloud provider, the text goes to that provider and the recording doesn’t. [More about dictation](https://darkgoldenrod-dunlin-324840.hostingersite.com/docs/?page=dictation).

## How a recording reaches the cursor

If I cancel a recording and start again, I don’t want the first transcript showing up in the middle of my next sentence. The [recording controller](sources/lillonative/native-recording.swift) gives each recording an ID and checks it before pasting. Cancelling clears that ID.

If streaming fails, Lillo can still transcribe the saved audio.

## Meeting notes

When a supported call app or browser uses the microphone, Lillo can [ask me to record](sources/lillonative/call-prompt.swift). I decide whether to start. When I stop, Lillo finishes the transcript and queues a [local summary](sources/lillonative/native-meeting-model.swift) using Ollama. My own notes stay separate. [More about meetings](https://darkgoldenrod-dunlin-324840.hostingersite.com/docs/?page=meetings).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/meetings-dark.png">
  <img src="docs/meetings-light.png" alt="A sample meeting in Lillo with a summary and next steps" width="744">
</picture>

## Connect an assistant

In the beta, open **MCP** and click **Connect** next to Antigravity, Claude or Codex. For any other agent on your Mac, copy the message on that page and paste it into the agent. It adds Lillo to its own settings and then shows up in the list.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/mcp-dark.png">
  <img src="docs/mcp-light.png" alt="The MCP page in Lillo with connected assistants and a message to copy for any other agent" width="744">
</picture>

The connection is read-only. An assistant can search completed meetings and dictations, then read a transcript or summary. Recordings and personal notes stay private. The assistant may send what it reads to its own provider. [Set up MCP](https://darkgoldenrod-dunlin-324840.hostingersite.com/docs/?page=mcp).

There’s also an optional [command line](https://darkgoldenrod-dunlin-324840.hostingersite.com/docs/?page=cli) for finding a meeting or reading its transcript in Terminal.

```sh
lillo meeting list --limit 10
lillo meeting transcript MEETING_ID
```

The [MCP server](mcp/lillo.py) in this repository reads only the library of an app you build yourself, not the one from the download. [How to connect it](mcp/README.md).

## Build it yourself

This is the source of Lillo 1.1.36. You need an Apple silicon Mac (M1 or later) running macOS 26 or later, Apple’s Command Line Tools or Xcode, [Homebrew](https://brew.sh) and [Rust](https://rustup.rs). I build it with Swift 6.4 and the macOS 26.5 SDK.

```sh
brew install swift sqlite cmake
export LILLO_SQLITE_LIB_DIR="$(brew --prefix sqlite)/lib"
bash scripts/build-app.sh
```

The first build downloads the speech model (731 MB) and checks it. The app ends up at `.build/app/Lillo Source.app`. Move it to Applications before you open it, so macOS keeps its permissions in one place. It has its own name and data folder, so it won’t touch the Lillo you downloaded.

By default the app is signed for your Mac only, and macOS asks for permissions again after each build. If you have a code-signing certificate, put its name in `LILLO_SIGNING_IDENTITY` to avoid that.

To work on the interface without the speech engines, run these instead. Choose **Explore Preview** in setup to look around.

```sh
bash scripts/swift-native.sh run
bash scripts/swift-native.sh test --no-parallel
```

The tests use made-up data. They don’t record, paste or open windows. If your macOS 27 SDK is missing the SwiftUI State macro plugin, set `LILLO_SDK_PATH` to the path of a macOS 26 SDK.

## Where the data goes

The [library reader](sources/lillocore/library-store.swift) opens older SQLite databases read-only. I use a recent SQLite build because the system version failed to open a closed database in write-ahead logging mode when the sidecar files were missing. [Native meetings](sources/lillocore/native-meetings.swift) have their own storage.

An app you build yourself uses `~/Library/Application Support/ca.theliminals.lillo.portfolio`. Recordings and transcripts can contain sensitive information. Optional [text cleanup](sources/lillocore/polishing-provider.swift) can send text to a configured provider. Check the endpoint before using private material.

## Help and support

- [Report a problem](https://github.com/seanalvinjones/lillo/issues) here, or [send me a message](https://darkgoldenrod-dunlin-324840.hostingersite.com/support/).
- See [what changed in each version](https://darkgoldenrod-dunlin-324840.hostingersite.com/changelog/).
- If Lillo saves you some typing, you can [sponsor my work](https://github.com/sponsors/seanalvinjones).

## Credits

- [Handy](notices/handy.txt) by CJ Pais was the starting point for the earlier app. The recording sounds come from Handy too.
- Speech recognition uses NVIDIA’s [Parakeet Unified English 0.6B](handy-stream-helper/licenses/model-attribution.md) model (CC BY 4.0), converted by handy-computer. It runs on [transcribe.cpp](handy-stream-helper/licenses/transcribe-cpp-license.txt) and [ggml](handy-stream-helper/licenses/ggml-license.txt), both MIT.
- [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0) runs the other speech models and tells speakers apart.
- [LT Museum Light](sources/lillonative/resources/lt-museum-license.txt) by LyonsType is used for headings and the Lillo wordmark. [Inter](sources/lillonative/resources/inter-ofl.txt) is used for body text and controls. Both are licensed under the SIL Open Font License 1.1.
- The sidebar uses [Lucide](notices/lucide.txt), including artwork derived from Feather. The [MCP symbol](https://github.com/modelcontextprotocol/docs) is credited to [Anthropic and contributors](notices/mcp.txt).
- [SQLite](https://www.sqlite.org/copyright.html) is linked locally.

## License

Lillo’s original code is open source under the [GNU General Public License v3.0](LICENSE). You can use it, change it and share it. If you share your own version, its source has to be available under the same license.

The [Lillo name, logo and artwork](notices/branding.md) aren’t included. Third-party work keeps its own license, listed under Credits.

Want to help? Start with [CONTRIBUTING.md](CONTRIBUTING.md). Report security problems through [SECURITY.md](SECURITY.md).
