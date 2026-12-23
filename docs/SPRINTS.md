# Sprint plan — quick to market

Use 30–90 minute work slices; one focused issue or subtask/PR, test and small commits. If more work remains, close the slice with a checkpoint, not a false completion. Scope first, run targeted tests, push, record evidence, then independent QA. Each functional block has one usable result, a minimal interface and one acceptance fixture. Do not build frameworks in advance.

| Slice | Issue | Small deliverable |
|---|---|---|
| 00 | #11 | Product direction, agent rules, initial ledger/changelog |
| 01A | #2 | Reproduce storage problem and identify actual data path |
| 01B | #2 | Preserve existing data across restart; migration/backup fixture |
| 02A | #3 | Reproduce repeated authorization with installed app |
| 02B | #3 | Stable signing/installer and upgrade permission acceptance |
| 03A | #4 | One real AI connection, model discovery and health |
| 03B | #4 | Streaming/stop and real action evaluation; fix one measured failure per slice |
| R1 | #8 | Ship stable current Mac beta after independent release gate; do not wait for workspace rewrite |
| 04A | #5/#10 | Tiny typed block/result interface and managed local output path; no generalized runtime |
| 04B | #10 | Presentation generator: one brief -> small editable PPTX fixture |
| 04C | #10 | Chat returns verified PPTX, open/export; then version/revise in next slice |
| 05A | #6 | Convert one local PDF to Markdown using docling.rs; preserve original + hash |
| 05B | #6 | OCR/structured JSON, then additional formats/search/citations as separate accepted slices |
| 06A | #9 | Minimal full-size workspace window reusing current chat, existing panels and real artifact results |
| 06B | #9 | Persistent project/session and artifact list; refine layout incrementally |
| 07A | #7 | SIP account registration and one real call; usable without AI |
| 07B | #7 | Explicit recording of a test call; recording visible/off by default |
| 07C | #7 | Local audio-to-text and linked transcript; summary/tasks separate follow-up |
| 08 | #8/#11 | Release each independently accepted block with accurate release notes and evidence |

The initial beta requires stable existing functionality (#2/#3/#4/#8) — not full object catalog, new desktop shell, SIP or Docling. A block may ship when its own acceptance and applicable release checks pass. No unfinished feature enabled. Windows/Linux are separate measured portability increments, not claims. Keep current UI until meaningful user-visible improvement is ready.

## Handoff template

- Issue and sprint:
- Baseline SHA / pushed SHA / PR:
- Scope completed / not completed:
- Tests executed, exact results and environment:
- Artifact/testable target:
- Limitations and blocker:
- Next small slice:
- State: READY_FOR_INDEPENDENT_QA or BLOCKED.
