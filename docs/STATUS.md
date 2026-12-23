# Product status

Last updated: 2026-12-23. Code baseline inspected: 0ad52d3a39faf09498c66459af619c17eac1861a (v3.3). No runtime tests executed in this documentation sprint.

| Capability | State | Evidence / issue |
|---|---|---|
| Native edge panel, chat, bots, calendar/tasks, notes, voice, system tools | Implemented, not independently verified here | Existing Swift/Rust sources; #4/#8 |
| Stable local store and update permissions | Reported problem / not accepted | #2, #3 |
| Reliable AI across configured providers | Not accepted | #4 |
| Modular block runtime / object catalog | Planned | #5 |
| Primary full workspace | Planned | #9 |
| Editable PPTX from chat | Planned | #10 |
| Docling.rs document block | Planned | #6 |
| SIP/recording/transcription | Planned | #7 |
| Windows/Linux | Planned, not shipped | Cross-platform ADR needed |
| Signed public beta installer | Not released/verified | #8 |
| Website product updates | Planned | #11 |

## Sprint ledger

- Sprint 00: documentation baseline. Product/architecture scope, short sprints and changelog established in one docs-only PR. No application code changed, no build/test claims. Next: #2 sprint 01A, reproduce persistent storage issue.
- For each following sprint: append issue, start/end SHA, PR, implementation summary, exact test results, artifacts, acceptance status and next action.

Status vocabulary: planned, implemented, experimental, verified, released, blocked. Implementation is not synonymous with verification or release.

- Sprint 00 refinement: owner-approved tagline “Where human and AI work as one.”; stable Mac beta first, independently usable thin blocks afterwards. Full workspace/catalog/runtime are evolutionary and not preconditions. No application changes or new test evidence.
