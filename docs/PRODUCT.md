# Product direction — Human & Machine Workspace

Status: product direction, not a feature announcement. Current repository/product name: AI PowerTools. Proposed website: ahamri.nl. Branding is pending owner approval; do not rename the repository, bundle ID or data directories yet.

## Promise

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

## Product boundaries

Local-first; no mandatory account/server/analytics; explicit external connections and model choice. Build for macOS, Windows and Linux, but advertise only verified platforms. Prefer lightweight built-in capabilities over infrastructure. Preserve existing source-available license. Do not equate public source with OSI open source.

The current macOS implementation is a beta toolbox. Stabilize it first. Track actual product status in STATUS.md and GitHub, not in aspirational marketing copy.
