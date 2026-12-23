# Product direction — Human & Machine Workspace

Status: product direction, not a feature announcement. Current repository/product name: AI PowerTools. Proposed website: ahamri.nl. Branding is pending owner approval; do not rename the repository, bundle ID or data directories yet.

## Promise

**Where human and AI work as one.**

One place to do your work. Your data, your models, your tools, your results.

This is not a sidekick that primarily sits beside another app. It is the user's primary desktop workspace; the existing edge panel becomes an optional quick-access surface. Work independently of AI when desired, and ask AI to actually do work inside the workspace. A chat answer is not a substitute for a requested deliverable.

## User experience

- Workspace: projects, conversations, files, artifacts, recent activity and block navigation in a resizable primary window.
- Chat: actions against explicit scopes; progress, cancellation, tangible results and follow-up revisions. No needless confirmation for safe, explicitly requested local creation in the workspace; sharing, destructive changes and expanded access remain separately controlled.
- Blocks: install/enable the features you need; disable them without affecting others. Each can be used without AI, and provides typed capabilities to AI when enabled.
- Edge panel and command palette: quick entry points, not the product's main constraint.

## Core workflows (target, not all available today)

1. “Maak voor mij een PowerPoint-presentatie” -> real editable PPTX -> preview/open/export -> revise as a new version.
2. Import source documents -> Docling Markdown/JSON + original -> search and ask questions with references.
3. Place/receive a SIP call -> explicitly enable recording -> transcript -> summary / proposed tasks.
4. Compose documents, spreadsheets and reports as later independent format blocks.
5. Connect calendar, tasks, mail, MCP and local files; approved actions produce verifiable results.

## Quick to market

Ship one usable block at a time. A block means one complete user outcome, not a large subsystem: e.g. convert one file to Markdown, make one valid editable PPTX, place one SIP call, then record one call, then transcribe one recording. Reuse the current app/engine and UI; introduce only the minimum shared contract required by the next block. Build the full workspace iteratively around functioning blocks. No platform rewrite, generic workflow engine, marketplace or full catalog as a prerequisite for the first useful release. Each block remains usable without AI where appropriate. Release accepted blocks independently; keep incomplete features off.

## Product boundaries

Local-first; no mandatory account/server/analytics; explicit external connections and model choice. Build for macOS, Windows and Linux, but advertise only verified platforms. Prefer lightweight built-in capabilities over infrastructure. Preserve existing source-available license. Do not equate public source with OSI open source.

The current macOS implementation is a beta toolbox. Stabilize it first. Track actual product status in STATUS.md and GitHub, not in aspirational marketing copy.
