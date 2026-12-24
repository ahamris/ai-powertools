# Changelog

## Unreleased

- Define a local-first Human & Machine workspace as the product direction. Existing beta remains the native macOS edge toolbox.
- Establish short sprint checkpoints, evidence-based QA and explicit planned versus verified capabilities.
- Plan actual chat-to-artifact workflows, modular block runtime, document conversion and SIP/transcription. No runtime changes in this documentation sprint.

## 3.6 beta — 2026-12-24 (macOS 14 or later)

First ready-made download. A test version: not notarised by Apple, so macOS asks you to allow it once. Known limitations are in the release notes.

### Storage (#2)

- An update that changes the conversations or memory database first checks it and puts a complete copy aside, then changes everything or nothing.
- Damaged data, or data from a newer version, is refused with a clear message and left untouched. `--restore` puts back the newest healthy copy. See [docs/STORAGE.md](docs/STORAGE.md).
- Settings that cannot be read are kept instead of overwritten.

## 3.3 — existing repository baseline

Existing native macOS implementation includes chat, bots, dashboard, calendar/tasks, notes, voice memos and system utilities. Source baseline: 0ad52d3a. No independent release validation recorded here. Windows and Linux, SIP and document generation are not released.

For every future accepted user-visible change, include issue/PR reference, supported platforms and known limitations. Never list planned functionality as shipped.
