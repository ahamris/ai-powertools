# AI PowerTools

**Where human and AI work as one.** One place to work with your tools, data and AI. The current native beta brings chat, bots, calendar, tasks, notes, voice memos and system tools together in an edge panel. The destination is a full workspace where you can ask for real, editable deliverables — not merely advice. Local-first by design: no mandatory account, no server of ours, no analytics.

> Runs on **macOS 14 or later** today. Windows and Linux are on the [roadmap](#roadmap), not available yet.

## What the current beta does

| Feature | Details |
|---|---|
| **Chat** | Works with Apple Intelligence or another model on your own Mac, or with your own API key for ChatGPT (OpenAI), Claude, Gemini or Grok. Searches your notes, reads your calendar, adds tasks. Requests approval for many actions; see the privacy documentation and planned reliability review. |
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

## Roadmap (not shipped)

Quick to market: stabilize the existing beta and ship small independently usable blocks. No complete workspace rewrite is required before the first verified release.

- Stabilize storage, upgrade permissions and AI quality.
- Full desktop workspace, with the edge panel as optional quick access.
- Composable blocks and shared object catalog.
- Create real editable PowerPoint presentations from chat; later documents and spreadsheets.
- Docling.rs document conversion and searchable knowledge; SIP phone and local transcription.
- Connect your own tools through MCP; mail integration.
- Windows and Linux through shared Rust core and platform adapters; desktop shell selection requires a separate design decision and platform tests.

Follow [the beta epic](https://github.com/ahamris/ai-powertools/issues/1), [product direction](docs/PRODUCT.md), [target architecture](docs/ARCHITECTURE.md), [sprint plan](docs/SPRINTS.md), [current status](docs/STATUS.md) and [changelog](CHANGELOG.md). Planned features are not part of the current beta until verified and released.

## License

The source is public, but this is **not** an OSI open source licence. See [LICENSE.md](LICENSE.md).

- **Private use:** free.
- **Reusing code, design or name:** only with written permission.
- **Business use:** allowed with a donation in proportion to your use.

Mac and macOS are trademarks of Apple Inc. This project is not affiliated with Apple, Microsoft, OpenAI, Anthropic, Google, xAI, NetBird or Laravel.
