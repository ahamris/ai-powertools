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
| Public beta installer | 3.6 beta: DMG published as a pre-release, ad hoc signed, not notarised | #8 |
| Website product updates | Planned | #11 |

## Sprint ledger

- Sprint 00: documentation baseline. Product/architecture scope, short sprints and changelog established in one docs-only PR. No application code changed, no build/test claims. Next: #2 sprint 01A, reproduce persistent storage issue.
- For each following sprint: append issue, start/end SHA, PR, implementation summary, exact test results, artifacts, acceptance status and next action.

Status vocabulary: planned, implemented, experimental, verified, released, blocked. Implementation is not synonymous with verification or release.

- Sprint 00 refinement: owner-approved tagline “Where human and AI work as one.”; stable Mac beta first, independently usable thin blocks afterwards. Full workspace/catalog/runtime are evolutionary and not preconditions. No application changes or new test evidence.

## Sprint 01A — #2 (candidate; not accepted)

- Baseline: `2c781926af7b94b430a782bb98c9e0405364973b` (merged Sprint 00 PR #12).
- Observed paths: settings `~/Library/Application Support/AI PowerTools/Settings.json`, engine DB `~/Library/Application Support/AI PowerTools/Assistant/conversations.sqlite` and memory in the same engine directory; notes/memos default to `~/Documents/AI PowerTools` or configured folder, with AIPT_* overrides. Notes folder change intentionally requires restart. No user data accessed and no storage paths changed.
- Code finding: Db::open silently ignored chmod failures and created the SQLite file before applying private mode. Path errors were not actionable. Fix: path-aware errors, fail rather than ignore protection errors, create DB with mode 0600 without truncating, reject non-regular file/symlink DB targets before chmod. Existing regular databases preserved. Actual Mac TCC prompts not reproduced; signing belongs to #3. Settings save/read and migration/backup remain for later slices.
- Commits: tests `d2c0a414`, fix `c1cba30e`, non-file guard `840c2b1a`, guard test `071ea37a`, CI `69563240`.
- Local Linux Python 3.12 isolated fixture: 3/3 PASS — POSIX path collision, permission denied, SQLite schema/query persist-reopen + integrity_check + private modes. This exercises fixture/SQL only, **not Rust engine**. No real user data touched.
- Added three Rust tests (`storage_` filter) and macOS Actions workflow for targeted plus full locked engine test suite. Local Rust/Swift toolchain absent; Rust and native app tests not run locally. CI result pending/blocked until an actual workflow result is obtained. No claim of Mac restart/upgrade or user permission fix.
- Next: verify CI, independently review exact candidate, then 01B migration/backup or obtain actual Mac reproduction of reported problem.

- Mac evidence for 01A, 2026-12-24: PR #13 at `4ddd8c193c43ffb3caccb0feb82857cca85a992e` on macOS 27.2.1 arm64, rustc 1.100.1: `storage_` 3/3, full engine suite 20/20. The PR's Actions workflow is not taken over: Actions is off by owner policy, tests run on a Mac before a push.

## Sprint 01B — #2 (candidate; not accepted)

- Baseline: main with 3.5 plus PR #13. Branch `fix/sprint-01b-storage-migration`.
- Done: one versioned, transactional open for both databases (`engine/src/storage.rs`), a checked copy before a layout change, refusal of newer or damaged data, `--restore`, unreadable settings kept aside. Layout of the data itself is unchanged.
- Tests on macOS 27.2.1 arm64: engine 32/32 (three runs), app self-test without failures. Covered: upgrade, failed upgrade, 8 writers at once, killed five times while writing, newer and damaged files, restore.
- Upgrade on a copy of real data: written by the installed 3.5, opened by this build; contents identical, original folder unchanged by checksum. 3.5 can still read the updated files.
- Not tested: reboot, an installed in-place update, power loss, Intel, a full disk. Restore has no button in the app yet. Sticky notes and memos are plain files and were not part of this slice.
- Next: independent QA, then 02A (#3).

## 3.6 beta download — #8 (pre-release, not accepted)

- Contains sprint 01A and 01B. Version set to 3.6 (14).
- Tests on macOS 27.2.1 arm64: engine 32/32, app self-test 114/114, also run from the DMG itself. Intel half under Rosetta: 113/114; text from images fails there. Apple's text recognition also fails under Rosetta in a separate minimal program, so a real Intel Mac has to show whether it works.
- DMG checked: image and signature valid, both chips, minimum macOS 14.0, no home folder name or address in it.
- Not tested: first start on another Mac, a real Intel Mac, macOS 14 to 26, and everything listed as untested under 01B.
