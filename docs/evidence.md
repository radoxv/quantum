# Evidence & Reproducibility — `radoxv/quantum`

- `tools/drift/run-drift.sh` allocates a fresh `.drift-work/run.<timestamp>.<pid>`
  directory per run retaining resolved views, JSONL proof shards, mutant plans,
  mutation shards, compiler version, project commit SHA, and exit code. Never
  mix shards across runs.
- `make drift-gate` runs fresh bridge tests under `-W -gc none` into `.build/`
  after verifying `tools/drift/bridges/drift_v/PROVENANCE.sha256` and evaluates
  `drift gate --explain` over both behavior events and contract mutants.
- Provider credentials in `quantum.provider` are isolated in
  `security.secrets.SecretBytes` and never emitted into logs, diagnostics, or
  retained evidence.
- Local pilot runs (`bash tools/drift/run-drift.sh pilot`) and explicit release
  gates (`bash tools/drift/run-drift.sh release`) do not substitute for
  independent CI and release-tag provenance verification. Missing evidence is
  always a blocker, never a waiver.
