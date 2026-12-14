## 0.1.27

- Corrected the Rust toolchain/MSRV mismatch: the project consistently declares and installs Rust 1.89.0, satisfying the minimum compiler version required by the resolved `ashpd`, `zbus`, `zbus_macros`, and `zbus_utils` dependencies.
- Aligned the local rustup pin, workspace `rust-version`, CI and release workflows, supply-chain policy checks, and current development documentation.
- Preserved Cargo-native dependency resolution: without `Cargo.lock`, Cargo resolves dependencies and creates the lockfile itself. No remote lockfile bootstrap or package-version rewriting was reintroduced.
- Rust compilation was not executed in the archive-editing environment because `cargo` and `rustc` are unavailable. Shell-level regression and project-state checks were run.

# Changelog

## 0.1.26

- Made the recovery/resilience regression test initialize its own isolated temporary Git repository. The test no longer depends on the source archive or working tree carrying `.git` metadata.


## 0.1.25

- Removed the custom Cargo.lock bootstrap completely: no remote GitHub download, Git blob SHA-1 check, or workspace-version rewriting remains. A clean source tree without Cargo.lock is built through ordinary Cargo dependency resolution; Cargo creates the lockfile itself.
- Restored Rust 1.88.0 as the project toolchain/MSRV and retained Cargo's incompatible Rust-version fallback configuration for dependency resolution.
- Updated local verification and CI/release ordering: the first ordinary Cargo build resolves dependencies and creates Cargo.lock when absent; subsequent checks in the same run use `--locked` against that Cargo-generated file.
- Reorganized `scripts/` by responsibility: `application/`, `ci/`, `engineering/`, and nested `tests/application|ci|engineering/`, with dedicated suite runners and an index describing which tools are required for app build/run versus engineering management.
- Added regression coverage for Cargo-native lockfile creation, clean CI checkout without a pre-existing lockfile, correct dependency-resolution ordering, and existing script behavior.
- Recorded decision DEC-001, closed the false Cargo.lock absence finding, and cancelled the custom-lockfile remediation task PEMS-010. PEMS-007 remains REVIEW_REQUIRED until actual Rust build and dependency-security tools run.
- Bash syntax and script regression tests were run. Rust compiler/Cargo, rustfmt, Clippy, cargo-audit, and cargo-deny are unavailable in this editing environment; no Rust compilation or dependency audit is claimed.


## 0.1.24

- Aligned the declared Rust MSRV and project toolchain pin with the dependency graph already present in the read-only `main` baseline (Rust 1.89.0; the locked `ashpd`, `uuid`, and `zbus` releases require Rust 1.89).
- Corrected `install-deps.sh` to install the toolchain declared by `rust-toolchain.toml` without changing the user's global rustup default.
- Corrected `policy.sh` so invoking it without arguments prints usage and exits successfully; added a regression check.
- Improved `run.sh` diagnostics: missing release binaries now produce an explicit path and recovery instruction; successful launches identify the binary and forward arguments unchanged.
- The archive does not carry a pre-generated Cargo.lock. The first local build or verification downloads it from an immutable main commit, verifies the Git blob SHA-1, updates only the three local workspace package versions to 0.1.24, and then uses --locked. The resulting lockfile must be reviewed and included in the user commit. Rust compilation remains unverified in this environment.

## 0.1.23

- Removed per-run Cargo dependency resolution from CI and release workflows. Both now require a non-empty, reviewed workspace Cargo.lock and use Cargo `--locked` for audits, formatting, Clippy, tests, builds, and metadata/SBOM generation.
- Strengthened supply-chain policy checks to reject lockfile regeneration, missing lockfiles, and dependency operations that do not enforce the committed lockfile. Added negative regression cases (17 supply-chain checks).
- Cargo.lock was not fabricated: this environment has no Cargo/Rust toolchain and cannot resolve crates.io because network name resolution is unavailable. PEMS-010 remains BLOCKED pending lockfile generation, review, build, and security checks in an environment with the pinned Rust 1.88.0 toolchain.

## 0.1.22

- Hardened state restore: archive paths are constrained to `.project/`; symbolic and hard links and special files are rejected.
- Extracted state is validated in an isolated repository copy before replacement, so structurally complete but invalid backups cannot replace active state.
- Preserved project, PEMS, and evidence lock inodes across the state-directory swap to prevent lock bypass during restore.
- Added regression cases for semantically invalid backups and archives containing symbolic links. Recovery suite now has 14 checks; integrated management suite has 129 checks.
- Updated recovery and operational documentation.
- Completed the integrated PEMS audit: closed five obsolete inherited findings with reviewed SHA-256 evidence; kept the Cargo.lock reproducibility finding open and linked it to follow-up task PEMS-010. Product controls remain NOT_CONFIGURED rather than being marked passed without product-specific evidence.
- Rust source was not changed; Rust build, Clippy, and Rust tests were not run.

## 0.1.21

- Added `scripts/recovery.sh` for validated, non-overwriting state backups, guarded restore, and explicit schema migration.
- Introduced schema marker version 1 and a non-destructive migration path from legacy implicit schema 0.
- Added recovery regression coverage for interrupted PEMS/project transactions, rollback of register and event-log state, migration dry-run/apply, unsupported schema rejection, backup/restore, invalid archives, and lock contention.
- Added future-schema guards to project and PEMS operations; unsupported schema versions now fail closed.
- Documented recovery boundaries: advisory locks are local/cooperative, validation cannot reconstruct arbitrary manual edits, and cross-version downgrade is not implied.
- Rust source was not changed; Rust build, Clippy, and Rust tests were not run.

## 0.1.20

- Hardened GitHub Actions: pinned all third-party actions to full commit SHAs, disabled persisted checkout credentials, and scoped CI/release token permissions to the minimum required jobs.
- Added pinned Rust 1.88.0 toolchain, Cargo advisory auditing, license/source policy checks, SPDX 2.3 SBOM generation, release checksums, and GitHub artifact attestations for release artifacts and SBOM.
- Added Dependabot update policies and static supply-chain workflow validation with negative regression tests.
- Documented that Cargo.lock is generated per workflow run but is not yet committed; dependency resolution is therefore stable within a run, not reproducible across independent runs.
- Rust compilation, Clippy, Cargo audit, and Cargo deny were not executed in the local editing environment; CI workflows are configured to run them.


## 0.1.17

- Reissued the 0.1.16 engineering-management work with PEMS-004 delivery and verification recorded through the project manager's lifecycle commands and event history.
- No additional runtime behavior changes from 0.1.16.

## 0.1.17

- Replaced the planned calendar deadline/overdue scheduler work with dependency-ordered, event-driven workflow management, reflecting the project's non-deadline research workflow.
- Added `.project/workflow.tsv` and `pems.sh flow` commands to define ordered or parallel work, describe triggering events, derive READY/BLOCKED state, and enforce start/submit/evidence-backed verification transitions.
- Added transitive invalidation: when an accepted workflow item becomes stale, completed and in-progress descendants are marked STALE and must be re-executed in dependency order.
- Added workflow graph validation, including duplicate IDs, unknown dependencies, self-dependencies, and cycle detection; workflow mutations use the recoverable PEMS transaction journal and append-only event log.
- Removed mandatory calendar review dates from accepted risks and waivers; legacy date fields and DUE/NOT_DUE states remain readable for compatibility but do not drive readiness or scheduling.
- Added 10 isolated workflow regression checks and integrated them into the management regression suite.
- Updated engineering-management documentation and recorded PEMS-004 as delivered and verified under plan revision PLAN-0004.
- No Rust source code changed; Rust build, Clippy, and Rust tests are not represented as run.

## 0.1.15

- Added a requirement traceability matrix and a CI-capable `pems.sh trace check` gate.
- Defined traceability gates for approved, implemented, and verified requirements: linked tasks and decisions, repository source references, delivered/passed/current task state, and reviewed evidence records.
- Changed-source impact application now invalidates RECORDED or REVIEWED evidence explicitly tied to the changed repository path, preventing stale evidence from continuing to satisfy verified requirements.
- Added isolated regression coverage for complete and incomplete trace chains, invalidated evidence, and source-change impact.
- Integrated project-state, PEMS-state, and traceability validation into local verification and CI.

## 0.1.14

- Added a dedicated audit coverage register with control-level criteria, review method, initial assessment, recheck result, reviewer, and evidence references.
- Added an enforced audit workflow: PLANNED → IN_PROGRESS → FINDINGS_RECORDED → REMEDIATION → RECHECK → COMPLETED, with a direct completion path for fully passing audits.
- Added evidence requirements, human/hybrid reviewer attribution, finding linkage, remediation/recheck gates, audit reporting, and validation of audit-scope references.
- Prevented generic audit record updates and record creation from bypassing lifecycle transitions; audit-linked findings cannot close before successful recheck.
- Made audit-scope changes recoverable through the PEMS transaction journal, including rollback and committed-write recovery.
- Allowed blocked checks to be reassessed after their blocker is resolved.
- Added isolated audit lifecycle regression tests for automated/human review, finding closure, blocked reassessment, and crash recovery; integrated them into the management test suite.

## 0.1.13

- Added configurable path-to-control impact rules in `.project/control-rules.tsv`.
- Added `pems.sh impact` dry-run and explicit `--apply` mode to mark eligible controls STALE after source changes.
- Impact transitions are protected by the PEMS transaction journal and recorded in the append-only event log.
- Added isolated regression tests for non-mutating previews, invalidation, event logging, and protection of NOT_CONFIGURED controls.
- Documented the explicit-path operating model and its limitation: this is not automatic Git diff or rename analysis.


## 0.1.12

- Added the generic Project Engineering Management System (PEMS) alongside the task/plan manager.
- Added typed registers for requirements, risks, findings, controls, decisions, changes, incidents, evidence, audits, and schedules.
- Added lifecycle validation, evidence-backed closure rules, waiver review dates, repository-bound source references, cross-register and task references, and append-only register events.
- Added a transaction journal with rollback/recovery for register and event-log updates.
- Added project control baselines marked NOT_CONFIGURED rather than falsely treating them as passed.
- Added 8 explicit PEMS engineering tasks for event-triggered freshness, audit lifecycle, traceability, scheduling, evidence integrity, policy configuration, supply-chain controls, and resilience/migrations.
- Added isolated regression suites for both management tools and integrated them into local verification and CI.
- Fixed CI formatting to check files without modifying the checkout.
- PEMS does not yet derive changed paths automatically from Git, execute schedules, integrate scanners, enforce role-based approvals, or cryptographically sign evidence; these remain explicit planned work.

## 0.1.11

- Переименован проект в RetinaForge.
- Добавлена начальная структура компактной исследовательской документации и шаблоны фиксации алгоритмов, экспериментов и решений.
- Добавлен универсальный менеджер проектных задач на основе `project.sh` и его регрессионные тесты.
- Исправлена изменяемость эталонного списка событий в детерминированной проверке.

## 0.1.10

- Added a deterministic synthetic validation suite, accessible with `--validate`.
- Added generated scenarios for static textured input, global brightness increase/decrease, moving vertical bar, sub-threshold accumulation, and alternating ON/OFF changes.
- Added a mathematical reference model and event-level comparison by coordinate, polarity, and estimated timestamp.
- Validation reports expected/actual/matched/missing/extra events, precision, recall, timestamp error, suppressed events, processing time, and measured processing throughput.
- Added configurable validation frame dimensions; the suite does not depend on a particular capture resolution or hardware model.
- Explicitly labels the suite as frame-model consistency validation, not physical DVS accuracy.

## 0.1.9

- Added configurable event limits and replaced stable event sorting with unstable key sorting.

## 0.1.8

- Added multi-event threshold crossing, estimated timestamps, and event suppression telemetry.

## 0.1.18

- Implemented PEMS-005 evidence provenance: added a dedicated evidence manifest recording evidence kind, repository-local locator, SHA-256 digest, and capture timestamp.
- Added `scripts/evidence.sh` commands to capture file evidence, verify its byte-level integrity, and promote it to REVIEWED only after digest verification and reviewer attribution.
- Restricted REVIEWED transitions so generic evidence register add/update operations cannot bypass the provenance review gate.
- Rejected evidence capture outside the repository and source/locator mismatches; invalidated evidence cannot be verified or re-reviewed without creating a new evidence record.
- Integrated evidence manifest and digest checks into PEMS validation and requirement traceability; changed-source impact continues to invalidate evidence.
- Added regression coverage for evidence capture, tampering detection, reviewer-gated review, and traceability invalidation; documented the distinction between byte integrity and evidence correctness.
- No Rust source code changed; Rust build, Clippy, and Rust tests are not represented as run.

## 0.1.19

- Added versioned project policy configuration at `.project/policy.tsv` and
  the standalone `scripts/policy.sh` validator/evaluator.
- Added configurable severity vocabulary, register required fields, declared
  risk-acceptance roles, lifecycle transition allow-lists, and release gates.
- Integrated policy validation and required-field/transition/risk-role checks
  into PEMS record operations; added `pems.sh policy` commands.
- Added policy regression coverage and documented the configuration schema,
  role-authentication limitation, and release-gate scope.
