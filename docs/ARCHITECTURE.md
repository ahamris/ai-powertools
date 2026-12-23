# Workspace architecture (target)

Status: proposed design; no runtime migration yet. Existing SwiftUI shell and Rust engine remain intact during beta stabilization.

## Incremental delivery rule

This target architecture is not a release prerequisite. Start with a simple typed action and managed local file result using the existing engine/chat. Add only the metadata needed to reliably reopen that artifact; use migrations to evolve the shared catalog. A durable generic job engine/registry is deferred until multiple real blocks need the abstraction. Keep the existing desktop panels and introduce a minimal workspace window independently. Every abstraction must serve a functioning user-facing block, not delay the first release.

## Boundaries

- Desktop shell: existing edge panel, then full workspace; cross-platform shell choice behind an ADR after proof of feasibility. OS-specific services remain adapters; no three independent core engines.
- Rust core: versioned request/event protocol, identity/policies, object catalog, job engine, model adapters, block registry. No arbitrary shell execution by an LLM.
- Storage: user-owned app data directory, versioned SQLite schema, transactions, backup/restore, FTS5. Manage original binary files separately. Secrets in platform credential store.
- Blocks: versioned capabilities. Interface includes id/version, schemas for input/output, health/config, enable/disable, scopes, cancellation, structured result and errors. No unnecessary dependency or background service.
- Models: existing provider abstraction; explicit local/remote trust classification, no silent fallback. RAG uses source references, selected data scope and explicit external send policy.

## Shared objects

Suggested fields: id, project_id, kind, mime_type, original_name, source, sha256, created_at, updated_at, artifact_uri, processing_status and provenance. Edges connect source, derivative, job and previous version. Store files by safe managed identifier. Dedupe original blobs by hash, not unrelated object identity; no destructive overwrite. Schema and migration contract belongs to #2/#5.

## Executable chat

The conversation must be able to create jobs, not just stream prose.

1. Parse intent and check enabled capabilities.
2. Clarify only missing essentials; choose a typed plan with scopes and resource budgets.
3. Execute bounded deterministic tools; stream job events and support cancel/retry.
4. Validate result and persist artifact with provenance.
5. Return artifact card in workspace (open, preview, export, revise). If validation fails, show failure, not “done”.

Suggested event envelope: protocol_version, request_id, job_id, block_id, status, progress, result_ref, error_code. IDs uniquely bind consent and responses to a job; approvals cannot be replayed. State transitions: queued -> running -> completed/failed/cancelled (optional awaiting_approval). No claim of completion before valid output exists.

## First vertical slice: PowerPoint (#10)

Chat brief -> validated slide spec -> deterministic PPTX renderer -> package validation -> local object record -> attachment in conversation. Native editable slide text and elements, not flattened images. Check actual format, relationship targets, slide count, viewer open and revision. No Microsoft Office requirement for creation. Library/adapter and license chosen in a small spike with actual fixture, not guessed here. Generate other formats only after this slice is accepted.

## Other blocks

Docling.rs (#6): convert local documents to Markdown and structured JSON, retain originals, inspect OCR/tables and citations. Isolated worker/adapter permitted; optional user-configured self-hosted service. SIP (#7): independently usable phone, explicit per-call record, local transcription adapter, timestamps, retention and linked call object. No hidden capture.

## Current gaps from repository baseline 0ad52d3a

The current engine supports chat streams, single active turn, limited tool registry, SQLite conversations, scoped memory and notes, provider choices and app callbacks. SwiftUI handles Apple APIs. There is no general job/object catalog, full workspace, actual PPTX generation, SIP or Docling integration yet. Mac-specific shell commands, paths and Unix file permissions must migrate behind adapters. Validate on real OS targets before claiming cross-platform support.
