# AI PowerTools

**A calm AI toolbox at the edge of your screen.** Chat, bots, calendar, tasks, notes, voice memos and system tools in one native panel. Self-hosted by design: no account, no server of ours, no analytics.

> Runs on **macOS 14 or later** today. Windows and Linux are on the [roadmap](#roadmap), not available yet.

## What it does

| Feature | Details |
|---|---|
| **Chat** | Works with Apple Intelligence or another model on your own Mac, or with your own API key for ChatGPT (OpenAI), Claude, Gemini or Grok. Searches your notes, reads your calendar, adds tasks. Always asks before it changes something. |
| **Bots** | Make your own assistants with a fixed task, an optional first question and only the rights you give them. A bot starts when you click it, never by itself. |
| **Dashboard** | Your next appointments, today's tasks, security and bots, plus CPU, GPU, memory, disk, network and battery. |
| **Calendar and Tasks** | Your existing Calendar and Reminders, one click away. |
| **Sticky notes** | Float above other windows, stored as plain Markdown files. |
| **Voice memos** | Recorded and transcribed on your Mac. |
| **Security** | VPN, firewall, backup, disk encryption, updates and screen lock checked in one place. |
| **Tools** | Keep awake, colour picker, text from screen, clean-up, firewall, connection test, Chrome tab backup. |
| **Windows** (optional) | Place windows on halves and quarters with shortcuts. |
| **VPN profiles** (optional) | Switch [NetBird](https://netbird.io) profiles, manually or when your network changes. |

Turn off what you do not need and drag the tabs into your own order in Settings. The app speaks English and Dutch.

## Privacy

- A local model stays local: those conversations are never sent to an online provider. The engine enforces this, not just the interface.
- An online provider sees only what you type or attach and the status of your Mac, unless you explicitly allow access to personal data. A bot never gets more than that either.
- API keys are stored in the macOS Keychain, never in a file or log.

More in [PRIVACY.md](PRIVACY.md).

## Install

You need the Xcode Command Line Tools, Python 3 and Rust 1.99 or later with both macOS targets:

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
```

Then:

```bash
./build.sh            # build, test and install
./build.sh test       # build and test only
./build.sh installer  # create a DMG in dist/
```

## How it is built

- **App** (`Sources/`): Swift and SwiftUI, no third-party packages. On macOS 26 and later it uses Liquid Glass.
- **Engine** (`engine/`): a small Rust program on the [Laravel AI SDK for Rust](https://laravel.com/rust/docs). It keeps the conversations, runs the tools and guards the permissions. It talks to the app over stdin/stdout, opens no port and runs only while the app does.

## Roadmap

- Connect your own tools through MCP
- Mail (IMAP), with passwords in the Keychain
- Windows and Linux. The engine is written in Rust; the interface and the system tools are macOS code and have to be built separately for each platform.

## License

The source is public, but this is **not** an OSI open source licence. See [LICENSE.md](LICENSE.md).

- **Private use:** free.
- **Reusing code, design or name:** only with written permission.
- **Business use:** allowed with a donation in proportion to your use.

Mac and macOS are trademarks of Apple Inc. This project is not affiliated with Apple, Microsoft, OpenAI, Anthropic, Google, xAI, NetBird or Laravel.
