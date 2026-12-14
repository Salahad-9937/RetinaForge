# Project state

This directory is the working state for `scripts/engineering/project.sh`.

- `goals.md` records project goals when present.
- `tasks.tsv` is the authoritative task register.
- `events.tsv` is the append-only task transition log.
- `plan/current` identifies the active plan revision.
- `plan/revisions.tsv` records immutable plan revision metadata.
- `plan/revisions/` stores snapshots of planning fields for each revision.
- `registers/*.tsv` stores PEMS engineering registers.
- `pems-events.tsv` is the append-only PEMS record-change log.
- `audit-scope.tsv` stores audit coverage, assessment method, initial result,
  recheck result, reviewer attribution, and evidence references.
- `PEMS.md` describes the engineering register model.

Task execution, result verification, and result freshness are stored separately.
Execution-state changes do not create plan revisions; changes to task identity,
scope, acceptance criteria, dependencies, or source references do.
The project manager does not replace Git, project-specific validation, or the project documents.
- `control-rules.tsv` maps repository-relative path patterns to controls that must be reviewed after changes. `pems.sh impact` previews the mapping; `--apply` invalidates eligible control results.
