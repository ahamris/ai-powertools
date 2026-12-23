# Sprint plan

Use 30–90 minute work slices; one focused issue or subtask/PR, test and small commits. If more work remains, close the slice with a checkpoint, not a false completion. Scope first, run targeted tests, push, record evidence, then independent QA.

| Sprint | Issue | Acceptance slice |
|---|---|---|
| 00 | #11 | Product direction, agent rules, initial ledger/changelog (documentation only) |
| 01A | #2 | Reproduce storage permission/persistence problem; isolate actual data path |
| 01B | #2 | Migration/backup/restore and restart regression |
| 02A | #3 | Reproduce authorization loss with installed signed build |
| 02B | #3 | Stable signing/installer and upgrade permission acceptance |
| 03A | #4 | Model health/selection and deterministic AI evaluation baseline |
| 03B | #4 | Fix measured failure, test streaming/stop/real tools and privacy |
| 04A | #5 | Versioned block contract and a single real block |
| 04B | #5 | Object catalog + persisted jobs and cancellation |
| 05A | #9 | Primary workspace window with real project/session data |
| 05B | #9 | Chat and artifacts visible in workspace, existing edge shortcut |
| 06A | #10 | Real PPTX generator fixture, validate/open/edit; choose dependency |
| 06B | #10 | Chat-to-PPTX job and artifact returned, revision test |
| 07A | #6 | Docling.rs local format fixtures, extraction + original lineage |
| 07B | #6 | Integrate searchable document block and citations |
| 08A | #7 | SIP account and inbound/outbound call test |
| 08B | #7 | Explicit recording, transcription, retention and linked object |
| 09 | #8 | RC acceptance, signed installer, platform-specific evidence |

RC1 stabilization: #2, #3, #4. RC2: workspace, artifact generation and independently accepted optional blocks. Public beta: #8. Do not hold core fixes for unfinished optional experiments. Re-prioritize with owner; no release before gate.

## Handoff template

- Issue and sprint:
- Baseline SHA / pushed SHA / PR:
- Scope completed / not completed:
- Tests executed, exact results and environment:
- Artifact/testable target:
- Limitations and blocker:
- Next small slice:
- State: READY_FOR_INDEPENDENT_QA or BLOCKED.
