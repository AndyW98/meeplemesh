# Coding agent instructions

## Product intent and architectural invariants (non-negotiable)
Read [docs/PRODUCT_INTENT.md](docs/PRODUCT_INTENT.md) before any work. In short: MeepleMesh is a **game-agnostic AI seat at an existing TTS table**, not a rules engine. The existing mod owns the physical table; rules are agent context; actions are generic physical interactions; illegal moves are disputed by humans; adapters, mapping files, labels and vision are **optional** and must never be required for baseline play; hidden information and API keys are always protected; text-only models must work.

Every issue, PR and design choice must answer: **Does this improve interaction with arbitrary games, or does it hard-code one game's rules?** Do not implement game-specific rules engines. Root and TI4 are compatibility tests of the generic system, not implementation projects. Unresolved critical/high findings from the credential audit (#65) block distribution.

## General
Read README and docs before work. Follow issue acceptance criteria and iteration order. Planning setup does not authorize implementation yet. Keep the SDK game-independent; optional adapters may add game-specific checks but nothing may depend on them. Use small reviewable commits and tests; no arbitrary model-generated Lua execution. Preserve private information, redact logs, never commit keys, copyrighted assets or rulebooks. Use local development saves, never publish Workshop content without explicit approval. Verify APIs and licenses from primary sources; label untested assumptions. Report blockers and actual test results. Do not close issues until acceptance criteria are verified.

## Required development workflow

Use iteration integration branches and short-lived issue working branches. Never implement directly on main or on an iteration integration branch.

1. Before starting, read the architecture, roadmap, testing guide and assigned issues. Confirm the approved iteration and dependencies; do not start future iterations without owner approval.
2. Fetch remote refs and update main. Create or reuse the approved iteration branch (e.g. iteration/1) from main. Never reset or overwrite an existing iteration branch.
3. For each issue or coherent work package, branch from the latest iteration branch (e.g. work/1-3-inference-provider). Parallel agents use separate branches/worktrees and coordinate ownership of shared files. Do not branch issue work from main.
4. Implement only the assigned scope, add tests, update relevant docs, and make small Conventional Commits. Push checkpoints to the working branch. Report blockers rather than silently changing scope.
5. Open a PR from the working branch into the iteration branch, reference the issue, summarize changes and provide actual test evidence. Review diffs, resolve conflicts and run relevant checks before merging. Do not use automatic issue-closing keywords prematurely; track integrated work separately from completed acceptance.
6. After each merge, verify the iteration branch remains healthy. Subsequent working branches must start from its latest state. Never force-push shared branches or bypass failing checks.
7. When all iteration work is integrated, run the complete applicable regression suite and local TTS integration checks. Prepare a checkpoint bundle, test report, known limitations, issue reconciliation and owner testing instructions. Distinguish mocked tests from actual in-game tests.
8. Open a single iteration PR into main. Merge only after acceptance criteria, integration tests and owner review/sign-off are satisfied. Do not claim unrun tests passed. Close verified issues after the iteration merge; leave incomplete issues open with explicit follow-up. Tag the checkpoint if approved.
9. Start the next approved iteration from updated main. Clean up merged working branches only when safe; retain iteration history.

Branch flow: main -> iteration/N -> work/N-issue-description -> iteration/N -> main.

Use Conventional Commits (feat, fix, test, docs, refactor, build, ci, chore). Keep PRs reviewable; avoid unrelated changes. Do not publish releases or Workshop content without explicit approval. If tooling cannot create milestones, PRs, or run TTS, report the blocker and do not pretend the gate was completed.


## Automated releases
Follow Stillwater's Conventional Commits and semantic-release pattern. Implement GitHub Actions in iteration 1: PRs and iteration pushes run validation without publishing; successful merges into main run full CI then semantic-release. feat triggers minor, fix/perf patch, breaking changes major; docs/test/chore alone do not release. Ensure squash PR titles preserve release intent, including the final iteration merge (aggregate the highest applicable bump). Automation owns version tags, release notes and changelog; never hand-edit generated versions. Build reproducible versioned Lua SDK/mod bundles, adapter packages when available, installation instructions and checksums; exclude credentials, proprietary assets and local saves. Publish GitHub Releases automatically after successful validation, with least-privilege permissions and serialized release jobs. Failed tests/builds block release. No automatic Steam Workshop publishing. Owner approval of the iteration merge authorizes the corresponding automated GitHub release; no separate manual release approval needed. Until the pipeline exists, report releases as not operational.
