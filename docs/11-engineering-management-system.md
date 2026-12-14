# Engineering management system

## Purpose and boundaries

RetinaForge includes a small, repository-local Project Engineering Management
System (PEMS). It is intended to manage engineering work across projects and
languages. Project-specific policies belong in project configuration and
specialist procedures, not in the generic register engine.

PEMS is split into two layers:

- `scripts/engineering/project.sh`: goals, plan revisions, task dependencies, task execution,
  acceptance, freshness, and task history.
- `scripts/engineering/pems.sh`: engineering registers for requirements, risks, findings,
  controls, decisions, changes, incidents, evidence, audits, and ordered workflows.

Neither script replaces Git history, CI, test runners, security scanners, a
technical audit, or human review. A recorded PASS is a recorded decision with
an evidence pointer; it is not proof that the underlying claim is correct.

## Data model

Each register has a stable ID, lifecycle status, title, description, source,
owner, optional review reference, evidence, resolution, relations, and timestamps. The
registers are separate because findings are not tasks: one finding may have no
remediation task yet, may be split across multiple tasks, or may be accepted as
risk. Relations use `TYPE:ID` references and are checked by `pems.sh validate`.

Sources are repository-relative paths and may include a literal Markdown
anchor, e.g. `docs/architecture.md#data-flow`. Symlinks resolving outside the
repository are rejected. Evidence should identify a durable artifact or record
(e.g. CI run URL, test report path, benchmark result ID); do not paste large
artifacts into TSV cells.

### Requirement traceability

Requirements use `related` links to connect the assurance chain. For an
`APPROVED` requirement, link at least one `task:ID` and `decision:ID`. For an
`IMPLEMENTED` requirement, also provide a repository `--source` and at least
one task that is `DELIVERED`, `PASSED`, and `CURRENT`. A `VERIFIED` requirement
additionally needs an `evidence:ID` relation whose evidence record is
`REVIEWED`. The evidence record should identify the durable test/review report
and its repository source when applicable. A plain-text `--evidence` note is
not a substitute for a typed evidence relation.

Run `scripts/engineering/pems.sh trace report` for a matrix and `scripts/engineering/pems.sh trace
check` for a gate that exits non-zero when any requirement at APPROVED,
IMPLEMENTED, or VERIFIED level has a traceability gap. Proposed, deferred,
and rejected requirements are reported but do not require implementation
links. This is a deliberately narrow first traceability contract; it does not
claim to infer semantic coverage from source code or test names.

When `impact --apply PATH...` is used, evidence records whose explicit
repository `source` matches a changed path are moved from `RECORDED` or
`REVIEWED` to `INVALIDATED`. This prevents previously reviewed evidence from
silently satisfying a VERIFIED requirement after its source artifact changes.
Recreate or re-review the evidence before restoring the requirement's
verification claim. The invalidation is journaled like other PEMS mutations.

## Lifecycles and closure rules

- Requirements move through proposal, approval, implementation, and
  verification. A requirement is not VERIFIED merely because implementation
  work was delivered; attach evidence.
- Risks require an explicit treatment. ACCEPTED risks require an owner,
  rationale; acceptance is not equivalent to mitigation.
- Findings are tracked independently of remediation. CLOSED findings require
  both a resolution and evidence of recheck. WAIVED findings require rationale.
- Controls use NOT_CONFIGURED, NOT_DUE, DUE, IN_PROGRESS, PASSED, FAILED,
  BLOCKED, WAIVED, and STALE. PASSED requires evidence. WAIVED requires a
  rationale. NOT_DUE/DUE are legacy states only; no calendar scheduler
  evaluates them. A control can become STALE when a dependent artifact changes.
  implementation, requirement, configuration, or procedure changes.
- Decisions preserve rationale and disposition. Changes record impact
  assessment and implementation. Incidents preserve response and review state.
- Evidence can be invalidated; its existence does not guarantee current
  applicability.
- Audits have an explicit execution lifecycle. Completion of an audit does not
  imply that all findings are closed.

### Audit workflow

An audit is created in `PLANNED` state and receives an explicit list of control
items before assessment. Each item records its acceptance criterion and review
method (`automated`, `human`, or `hybrid`). Every assessment records a result
and evidence reference; human/hybrid assessments also identify the reviewer.
Failed checks require linked finding records, a remediation phase, and a
successful recheck. Completion is rejected if coverage is empty, any item is
unassessed or blocked, a failed item lacks a passing recheck, or an audit-linked
finding remains open. Generic record updates cannot change audit lifecycle
status.

The audit scope register preserves both initial and recheck results. It records
evidence references rather than copying test logs or reports. Reviewer names
are declarative metadata: PEMS does not authenticate identities or attest that
the named person performed the review. Scope mutations participate in the PEMS
transaction journal, including recovery of the scope register and event log
after an interrupted write.

## Commands

Initialize alongside the task manager:

```bash
scripts/engineering/project.sh init
scripts/engineering/pems.sh init
```

Create and manage records:

```bash
scripts/engineering/pems.sh record add risk RSK-001 \
  --title 'Unsupported dependency' \
  --description 'A transitive dependency may be unmaintained' \
  --status OPEN --owner maintainer

scripts/engineering/pems.sh record add finding FIND-001 \
  --title 'Missing input validation' \
  --description 'The IPC parser accepts malformed lengths' \
  --status OPEN --source crates/example/src/parser.rs

scripts/engineering/pems.sh record update finding FIND-001 \
  --status CLOSED --resolution 'Validated lengths and added regression tests' \
  --evidence 'CI run 123; tests/ipc_parser.rs'

scripts/engineering/pems.sh record list control
scripts/engineering/pems.sh record show finding FIND-001
scripts/engineering/pems.sh report
scripts/engineering/pems.sh trace report
scripts/engineering/pems.sh trace check
scripts/engineering/pems.sh impact crates/event-camera-core/src/processor.rs
scripts/engineering/pems.sh impact --apply crates/event-camera-core/src/processor.rs
scripts/engineering/pems.sh audit start AUD-001
scripts/engineering/pems.sh audit scope-add AUD-001 CTRL-001 \
  --criterion 'Regression suite passes' --method automated
scripts/engineering/pems.sh audit assess AUD-001 CTRL-001 --result PASS --evidence 'ci-run:123'
scripts/engineering/pems.sh audit complete AUD-001 --evidence 'audit-report:1'
scripts/engineering/pems.sh validate
```

For a failed assessment, create a finding linked with `--related audit:AUD-001`,
then use `audit remediation AUD-001`, `audit recheck AUD-001`, record a passing
recheck for each failed scope item, close or waive all linked findings, and
finally run `audit complete` with a final report reference. See `.project/PEMS.md`
for the full command sequence and state rules.

Legacy `--due` fields and NOT_DUE/DUE schedule-oriented control states are retained only for backward compatibility with existing register records. They are not evaluated by a clock, do not create deadlines, and do not affect task readiness. New project workflows should use dependencies and event triggers instead.

## Work sequence and event-driven readiness

PEMS does not use calendar deadlines, due dates, or periodic timers to decide
what work should happen next. Work is ordered by explicit dependencies and
engineering events. Timestamps in register metadata are audit-trail metadata
only; they do not affect readiness, priority, or acceptance.

Create a workflow graph with stable IDs. Dependencies must refer to existing
items, so the graph is assembled incrementally and cannot contain forward
references or self-cycles:

```bash
scripts/engineering/pems.sh flow add FLOW-001 --title 'Define requirements' \
  --trigger 'project scope created or changed'
scripts/engineering/pems.sh flow add FLOW-002 --title 'Review architecture' \
  --depends-on FLOW-001 --trigger 'requirements accepted'
scripts/engineering/pems.sh flow add FLOW-003 --title 'Implement change' \
  --depends-on FLOW-002 --trigger 'architecture decision accepted'
scripts/engineering/pems.sh flow add FLOW-004 --title 'Verify implementation' \
  --depends-on FLOW-003 --trigger 'implementation submitted'
scripts/engineering/pems.sh flow ready
```

`flow ready` derives READY items from dependencies whose state is PASSED or
WAIVED. Items with unfinished prerequisites are BLOCKED; this is a derived
state, not a manually editable status. Start work with `flow start ID`, submit
it with `flow submit ID`, and record acceptance with
`flow verify ID --evidence REF`. Evidence is mandatory. A completed upstream
item can be invalidated with `flow invalidate ID --reason TEXT`; all completed
descendants are recursively marked STALE so old downstream results cannot be
mistaken for current results. Re-run and re-verify stale work in dependency
order. WAIVED items require an explicit reason and satisfy downstream ordering,
so waiver is a deliberate acceptance decision, not a shortcut to hide a gap.

The graph is a project-defined sequence, not a universal mandatory lifecycle.
Different projects can model parallel branches by giving multiple items the
same prerequisite. The workflow register is protected by the PEMS lock and
recoverable transaction journal; every mutation is recorded in the event log.
No command launches arbitrary build/test commands automatically.

## Event-to-work mapping

Use the `--trigger` description to document what event makes an item relevant.
Events include source or interface changes, requirement approval, experiment
completion, defect discovery, dependency changes, release preparation, and
verification failure. The existing `impact` mapping identifies affected
controls; the workflow graph expresses the ordered work needed to resolve or
re-validate them. A future adapter may create workflow candidates from impact
results, but the current implementation intentionally requires explicit
workflow definitions and does not infer semantic dependencies.
## Limitations and extension points

The current implementation provides local TSV registers, recoverable register/event transactions, validation,
repository-bound source checks, cross-register references, append-only event
records, and a summary report. It does not yet provide a database, multi-user
remote synchronization, role-based approvals, automatic Git impact analysis,
automatic semantic workflow generation, scanner integrations, or cryptographic evidence signing.
Those capabilities must be added only when a project needs them and can define
reliable semantics. TSV is deliberately human-readable; do not concurrently
edit the same register outside the locking CLI.

### Evidence provenance and integrity

Use `scripts/engineering/evidence.sh` for evidence that must support acceptance or a
VERIFIED requirement. Create the ordinary evidence register record in
`RECORDED` state first, then capture its provenance:

```bash
scripts/engineering/pems.sh record add evidence EVD-001 \
  --title 'Core regression output' \
  --description 'Output from the core regression suite' \
  --status RECORDED --source reports/core-tests.txt
scripts/engineering/evidence.sh capture EVD-001 --file reports/core-tests.txt
scripts/engineering/evidence.sh verify EVD-001
scripts/engineering/evidence.sh review EVD-001 --reviewer 'reviewer-id'
```

The manifest `.project/evidence-manifest.tsv` stores the evidence ID, payload
kind, repository-relative locator, SHA-256 digest, and capture timestamp.
File evidence must remain inside the repository; symlinks resolving outside
it are rejected. If the evidence record has a `source`, it must match the
captured file. `verify` recalculates SHA-256 and rejects modified or
INVALIDATED evidence. `review` is the only supported transition to REVIEWED
and requires a successful digest check plus reviewer attribution in the
record resolution. Generic record creation/update cannot bypass this gate.

External references can be captured with `--reference https://...` (or
`git:`, `ci:`, `artifact:` locators). They are pointers only: the local tool
cannot fetch or attest their remote contents, so they cannot be promoted to
REVIEWED through the file-integrity workflow. Download a durable artifact
into the repository when content-level verification is required. The digest
proves byte identity, not the truth, quality, completeness, or authorship of
the evidence. Reviewer judgement and the source system's trust remain separate
controls.

`pems.sh validate` verifies the manifest structure and rechecks every
REVIEWED file-backed evidence record. `trace check` also verifies the digest
before allowing evidence to satisfy a VERIFIED requirement. Changes to a
registered source continue to invalidate evidence through `impact --apply`.

### Configurable project policies

The generic PEMS engine reads project-specific rules from
`.project/policy.tsv`; the policy is versioned independently from the engine.
Initialize it with `pems.sh init`, then inspect it with
`pems.sh policy show` and validate it with `pems.sh policy validate`.

The policy schema supports a severity vocabulary, required fields per register,
allowed risk-acceptance role labels, per-register lifecycle transition
allow-lists, and release gates. A transition row keyed by `TYPE:FROM`
overrides the fallback `*` rule. Required-field rows list common register
fields. Risk acceptance uses `ROLE:identity`; this is a policy declaration,
not authenticated role-based access control. Severity entries define the
project vocabulary; the current common TSV record schema does not yet store a
separate severity attribute on each finding or risk.

A release gate is a `TYPE:ID:STATUS` condition. Run
`pems.sh policy release-check` to evaluate all configured gates; missing or
mismatched records block the check. These gates do not replace CI, security
scanning, technical review, or human release authorization. Policy validation
checks format and supported syntax, not policy completeness or suitability.
Policy versions are explicit configuration metadata; no automatic migration
between policy versions is performed. Calendar dates do not affect readiness.

### CI/CD and software supply-chain controls

The repository CI and release workflows apply a minimal supply-chain baseline:
full commit SHA references for third-party Actions, read-only permissions for
ordinary CI, non-persistent checkout credentials, a pinned Rust toolchain,
Cargo vulnerability and license/source checks, SPDX 2.3 SBOM generation,
release checksums, and GitHub artifact attestations. Write and OIDC permissions
are scoped to the tag-triggered release job. The workflow policy checker and
its negative regression tests are available through
`scripts/ci/supply-chain.sh check` and `scripts/tests/ci/test-supply-chain.sh`.

A clean checkout does not need to contain `Cargo.lock` before the workflow starts. CI and release first run an ordinary `cargo build --workspace`; Cargo resolves dependencies from the workspace manifests and `.cargo/config.toml`, then creates `Cargo.lock` if it is absent. Later audit, deny, Clippy, test, build, and metadata/SBOM operations use `--locked` so they consume the graph produced by that initial Cargo resolution. Local scripts follow the same rule: the first normal build may create the lockfile, and no project script downloads or rewrites it. For reproducible builds across separate checkouts, the repository maintainer can review and commit the Cargo-generated lockfile. The SBOM is an inventory of the Cargo metadata graph at build time; it does not attest that dependency licenses are legally compatible or that packages are safe.
`cargo audit` checks known advisories available in the RustSec database at
execution time. GitHub artifact attestations bind the published artifact to
the workflow identity and source context; consumers must verify the
attestation to obtain that benefit.

The dependency scanners are installed at fixed versions (`cargo-audit` 0.23.0
and `cargo-deny` 0.22.3). Vulnerability advisories and yanked crate versions
are blocking. Unmaintained advisories are blocking for workspace-direct
dependencies; transitive unmaintained notices use cargo-deny's configured
scope and should be reviewed when they affect the dependency graph.

## State recovery and schema evolution

`scripts/engineering/recovery.sh` provides non-overwriting local backups, guarded restore,
and explicit schema migration. Backups contain the complete `.project/` state,
including event logs, plan snapshots, policy, evidence manifest, and registers.
Restore rejects unsafe paths, symbolic/hard links, and special files. It validates
the extracted state in an isolated repository copy before replacing active state.
Project, PEMS, and evidence lock inodes are preserved across the directory swap,
preventing cooperating processes from bypassing active locks.
Keep backup archives outside the repository; they may contain internal project
information.

The current schema marker is version 1. Existing repositories without a marker
are treated as legacy schema 0 and can be migrated to schema 1; this migration
adds the marker without rewriting register data. A future structural change
must provide an ordered migration with preconditions, backup/rollback behavior,
and regression coverage. Schema versions newer than the tool's supported
version are rejected. Migration order is explicit and does not depend on dates
or deadlines.

The project and PEMS writers use separate advisory locks and recoverable
transaction journals. These protect cooperating local processes on filesystems
that correctly implement `flock`; they are not distributed locks. A manual edit
that bypasses the tools can still corrupt state. Validation detects structural
problems but cannot reconstruct arbitrary external edits. Keep a verified
backup before manual repair or tool-version changes.
