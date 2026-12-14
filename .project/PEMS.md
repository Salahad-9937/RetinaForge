# Project Engineering Management System (PEMS)

PEMS is the generic engineering-control layer. `project.sh` remains the task and
plan authority; `pems.sh` manages typed engineering registers. It does not
replace Git, CI, test runners, specialist audits, or human acceptance.

## Registers

- requirements: lifecycle and verification evidence for requirements.
- risks: treatment, ownership, and optional review metadata for project risks.
- findings: audit defects and observations, separate from remediation tasks.
- controls: event-triggered engineering controls and their results.
- decisions: rationale and disposition of technical/product decisions.
- changes: impact assessment and implementation lifecycle.
- incidents: operational failure and post-incident lifecycle.
- evidence: traceable evidence records and invalidation state.
- audit: audit execution lifecycle.
- schedule: legacy schedule metadata (not used for readiness).

All registers use a common TSV schema. `related` contains comma-separated
`TYPE:ID` references, including `task:ID` links into the task register. `source` is a repository-relative file, optionally with
`#anchor`. Do not mark a control PASSED without evidence. Do not close a finding
without both a resolution and evidence. WAIVED controls/findings require a
written resolution/rationale.

The register model intentionally does not infer that a record is true merely
because it exists. Evidence quality, audit scope, technical conclusions, and
risk acceptance remain subject to review by an authorized person.

## Audit execution

Create an audit only in `PLANNED` state, then define its coverage explicitly:

```bash
scripts/engineering/pems.sh record add audit AUD-001 --title 'Core release audit' \
  --description 'Review core correctness and release controls' --status PLANNED
scripts/engineering/pems.sh audit start AUD-001
scripts/engineering/pems.sh audit scope-add AUD-001 CTRL-001 \
  --criterion 'Regression suite passes on the supported toolchain' --method automated
scripts/engineering/pems.sh audit assess AUD-001 CTRL-001 --result PASS \
  --evidence 'ci-run:123'
scripts/engineering/pems.sh audit complete AUD-001 --evidence 'audit-report:release-1'
```

Review methods are `automated`, `human`, and `hybrid`. Human and hybrid
assessments require a reviewer identity. Every assessment requires an evidence
reference. A failed check moves the audit to `FINDINGS_RECORDED`; create one or
more finding records linked with `--related audit:AUD-001`, then move through
`remediation` and `recheck`. A failed scope item must pass recheck, and every
finding linked to the audit must be `CLOSED` or `WAIVED`, before completion.
Blocked checks cannot be completed; resolve the blocker and record a valid
assessment (a `BLOCKED` initial result may be reassessed) rather than treating a
blocked check as a pass. `audit report`
prints the full coverage and initial/recheck results. Generic record updates
cannot change audit status, preventing accidental bypass of the lifecycle.

Audit coverage and assessments are stored in `.project/audit-scope.tsv`;
workflow actions are also appended to `pems-events.tsv`. The scope file is
validated for schema, duplicate items, referenced audits/controls, and required
review evidence. Scope mutations use the same recoverable transaction journal
as the other PEMS registers, so an interrupted update restores both the scope
register and event log. Audit execution records evidence references, not the evidence
payload itself. The current implementation is single-repository/local and
does not authenticate reviewer identities or cryptographically attest that a
human review occurred.

## Requirement traceability

Use `scripts/engineering/pems.sh trace report` to inspect the requirement-to-engineering
artifact matrix. `scripts/engineering/pems.sh trace check` is a validation gate. APPROVED
requirements need linked task and accepted decision records; IMPLEMENTED
requirements additionally need a repository source and a linked task that is
DELIVERED, PASSED, and CURRENT; VERIFIED requirements additionally need a
linked evidence record in REVIEWED state. `impact --apply` invalidates reviewed
evidence when its explicit source path changes.

## Dependency-ordered workflow

Calendar due dates and deadline scheduling are not used to determine project
readiness. Use `workflow.tsv` and `scripts/engineering/pems.sh flow` to model ordered work.
`flow ready` derives which items are unblocked; `flow start`, `submit`, and
`verify --evidence` enforce the execution and acceptance sequence. Dependencies
must already exist when an item is added. `flow invalidate` marks the selected
PASSED item and every completed descendant STALE. Timestamps are audit metadata
only and never determine priority or readiness. Workflow changes are protected
by the recoverable transaction journal and appended to `pems-events.tsv`.

## Evidence provenance

Use `scripts/engineering/evidence.sh capture ID --file PATH` to record a SHA-256 digest and
capture timestamp for a repository-local artifact. `verify ID` recomputes the
digest; `review ID --reviewer NAME` is the gated transition to REVIEWED and
requires a matching file digest. External `--reference URI` entries are
locators only and cannot be promoted to REVIEWED by this local verifier.
`pems.sh validate` checks the manifest and all REVIEWED digests; `trace check`
rechecks evidence before it satisfies requirement verification. A digest proves
byte identity, not technical correctness or authenticity of the original
producer. Source changes invalidate associated evidence.

## Project policy configuration

`.project/policy.tsv` is the versioned, project-owned policy layer. It is
independent of the generic PEMS engine and is initialized once by `pems.sh init`.
Validate or inspect it with:

```bash
scripts/engineering/pems.sh policy validate
scripts/engineering/pems.sh policy show
scripts/engineering/pems.sh policy release-check
```

The TSV schema is `version, kind, key, value` (tab-separated). Supported kinds:

- `severity`: project severity vocabulary and its meaning. This defines the
  accepted taxonomy; it does not authenticate severity assessments.
- `required`: comma-separated required register fields, keyed by register type.
- `risk-role`: roles allowed to accept risks. Accepted-risk owners use
  `ROLE:identity`; this is a declared role label, not authenticated identity.
- `transition`: allowed target states, keyed by `TYPE:FROM`; `*` is the
  fallback rule. A project-specific row overrides the fallback.
- `release-gate`: required final register state in `TYPE:ID:STATUS` form.
  `policy release-check` evaluates every configured gate and fails closed if
  a record is missing or has another state.

All rows in one policy file must use the same positive integer version. Keep
policy changes under review like source changes. The validator checks structure
and supported syntax; it does not certify that a policy is complete or suitable.
Release gates are explicit record-state checks, not a substitute for CI,
security review, or release approval. Policy configuration does not use
calendar deadlines to calculate readiness.
