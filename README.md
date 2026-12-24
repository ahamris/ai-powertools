# AI PowerTools

**Where human and AI work as one.** One place to work with your tools, data and AI. The current native beta brings chat, bots, calendar, tasks, notes, voice memos and system tools together in an edge panel. The destination is a full workspace where you can ask for real, editable deliverables — not merely advice. Local-first by design: no mandatory account, no server of ours, no analytics.

> Runs on **macOS 14 or later** today. Windows and Linux are on the [roadmap](#roadmap), not available yet.

## What the current beta does

| Feature | Details |
|---|---|
| **Chat** | Works with Apple Intelligence or another model on your own Mac, or with your own API key for ChatGPT (OpenAI), Claude, Gemini or Grok. Searches your notes, reads your calendar, adds tasks. Requests approval for many actions; see the privacy documentation and planned reliability review. |
| **Bots** | Make your own assistants with a fixed task, an optional first question and only the rights you give them. A bot starts when you click it, never by itself. |
| **Work in your apps** (optional) | A bot can read, click and type in the apps and the browser you pick. It asks first, asks again for every send, payment, deletion or web address, never fills in passwords and shows a stop button while it works. |
| **Memory** | What the assistant knows, in a searchable database on your Mac. Share it with Claude Code and other AI tools through MCP if you want, or pass it on as a knowledge file. |
| **AI models and modes** | Pick what you are going to do: everyday, coding, getting things done or uncensored. The app picks the best model you have and shows a short list of open models that can use tools and fit your Mac. |
| **Your own tools** | Add tools from the community or build one: a folder with a small program, or an MCP server. Each runs fenced in with only the access you approved. See [docs/TOOLS.md](docs/TOOLS.md). |
| **Dashboard** | Your next appointments, today's tasks, security and bots, plus CPU, GPU, memory, disk, network and battery. |
| **Calendar and Tasks** | Your existing Calendar and Reminders, one click away. |
| **Sticky notes** | Float above other windows, stored as plain Markdown files. |
| **Voice memos** | Recorded and transcribed on your Mac. |
| **Security** | VPN, firewall, backup, disk encryption, updates and screen lock checked in one place. |
| **Tools** | Keep awake, colour picker, text from screen, clean-up, firewall, connection test, Chrome tab backup. |
| **Backup** | Encrypted backups to your own S3-compatible storage (RustFS, MinIO, Backblaze B2, Cloudflare R2, Amazon S3 and others), with restore and check. Can set up RustFS with Docker on your own server. |
| **AI benchmark** | Compares the local models on your Mac on speed, 12 small tasks, use of tools and openness, finds the best setting and puts your own model back. |
| **Windows** (optional) | Place windows on halves and quarters with shortcuts. |
| **VPN profiles** (optional) | Switch [NetBird](https://netbird.io) profiles, manually or when your network changes. |

Turn off what you do not need and drag the tabs into your own order in Settings. The app speaks English and Dutch.

## Privacy

- A local model stays local: those conversations are never sent to an online provider. The engine enforces this, not just the interface.
- An online provider sees only what you type or attach and the status of your Mac, unless you explicitly allow access to personal data. A bot never gets more than that either.
- API keys are stored in the macOS Keychain, never in a file or log.

More in [PRIVACY.md](PRIVACY.md).

## Shared benchmark results

You can share a result as a GitHub issue; the app fills it in, you send it. Other users can let the app read those issues to see which default and uncensored models work well on a Mac like theirs. Closing an issue removes that result for everyone. A setting is only applied automatically after three people shared results for that model, and never over your own choice.

## Install

**Download the beta:** get the DMG from [Releases](https://github.com/ahamris/ai-powertools/releases), drag the app to Applications and open it. It is a test version that Apple has not notarised. macOS blocks it the first time: go to System Settings > Privacy & Security, scroll down and click **Open Anyway**.

**Found a problem?** [Open an issue](https://github.com/ahamris/ai-powertools/issues/new) with your macOS version, your Mac model and what you did. Leave out personal data. Want to help build? See [CONTRIBUTING.md](CONTRIBUTING.md).

**Build it yourself:** you need the Xcode Command Line Tools, Python 3 and Rust 1.99 or later with both macOS targets:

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

- **App** (`Sources/`): Swift and SwiftUI, no third-party packages. Backups use [restic](https://restic.net) (BSD licence), downloaded on first use and checked against a fixed checksum. On macOS 26 and later it uses Liquid Glass.
- **Engine** (`engine/`): a small Rust program on the [Laravel AI SDK for Rust](https://laravel.com/rust/docs). It keeps the conversations, runs the tools and guards the permissions. Started with `--mcp` it is also the memory server for other AI tools. It talks to the app over stdin/stdout, opens no port and runs only while the app does.

## Roadmap (not shipped)

Quick to market: stabilize the existing beta and ship small independently usable blocks. No complete workspace rewrite is required before the first verified release.

- Stabilize storage, upgrade permissions and AI quality.
- Full desktop workspace, with the edge panel as optional quick access.
- Composable blocks and shared object catalog.
- Create real editable PowerPoint presentations from chat; later documents and spreadsheets.
- Docling.rs document conversion and searchable knowledge; SIP phone and local transcription.
- Mail (IMAP), with passwords in the Keychain.
- Windows and Linux through shared Rust core and platform adapters; desktop shell selection requires a separate design decision and platform tests.

Follow [the beta epic](https://github.com/ahamris/ai-powertools/issues/1), [product direction](docs/PRODUCT.md), [target architecture](docs/ARCHITECTURE.md), [sprint plan](docs/SPRINTS.md), [current status](docs/STATUS.md) and [changelog](CHANGELOG.md). Planned features are not part of the current beta until verified and released.

## License

The source is public, but this is **not** an OSI open source licence. See [LICENSE.md](LICENSE.md).

- **Private use:** free.
- **Reusing code, design or name:** only with written permission.
- **Business use:** allowed with a donation in proportion to your use.

Mac and macOS are trademarks of Apple Inc. This project is not affiliated with Apple, Microsoft, OpenAI, Anthropic, Google, xAI, NetBird or Laravel.
