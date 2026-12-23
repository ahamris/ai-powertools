# AI PowerTools — development instructions

Read docs/PRODUCT.md, docs/ARCHITECTURE.md, docs/SPRINTS.md and docs/STATUS.md before work. GitHub issue is authoritative scope. Current beta remains macOS; preserve user data and working functionality. Do not rename project or bundle ID without owner decision.

## Quick to market

Deliver the shortest end-to-end usable outcome; reuse existing code and UI. A block is not a framework: one narrow input, one verifiable result, one test fixture. Introduce shared infrastructure only when an actual second use justifies it. Never make a first feature depend on a full workspace rewrite or general object/job engine. Ship stable core first, then separately accepted blocks, hidden/disabled until ready.

## Short sprint discipline

- Claim one issue/small sprint at a time; record baseline SHA, bounded scope, tests, acceptance criteria and explicit exclusions before implementation.
- Timebox a work slice to 30–90 minutes (or less); split further when larger. No endless analysis, no unrelated scans/refactors. When blocked, record exact blocker and stop.
- Use one coherent commit per independently reviewable change, e.g. test reproduction, implementation, docs/status. Commit frequently, push after each green coherent step. Never create meaningless commits.
- Keep issue status and docs/STATUS.md current at each sprint handoff. Record exact commit SHA, tests with actual results, artifact/target, limitations, and next issue. Update CHANGELOG.md only for meaningful user-facing changes, clearly distinguishing unreleased vs released.
- Branch per sprint; open PR early. No force-push/rebase of shared history, no secrets, no destructive data operations, no unapproved production deployment. Keep existing test and privacy gates.
- Run targeted tests, then affected regression tests. Tests unavailable on this machine are BLOCKED/NOT RUN, never PASS. Mac integration and signing require actual Mac evidence.
- Finish with READY_FOR_INDEPENDENT_QA or BLOCKED. Independent QA verifies exact SHA against acceptance criteria; no merge/release on unsupported claims. If no changes or new evidence, stop rather than duplicate reports.

## Product and permission policy

Local-first workspace, not a captive sidekick. Preserve module independence and low overhead. Explicit requests to create files inside the managed workspace may be scoped by the user's request; destructive changes, external sends, wider access, recording and irreversible effects need appropriate approval. Never bypass OS permissions. Existing runtime policy remains unchanged until implementation/tests and review. No hidden background recording or silent cloud fallback.

Do not claim a file was created unless validated and retrievable. User-facing release claims must be grounded in accepted test evidence.
