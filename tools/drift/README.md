# DRIFT tooling for `radoxv/quantum`

- `cli-version` pins the DRIFT CLI baseline used in CI and local verification.
- `revision` pins the upstream `rad-ox/drift` reference commit.
- `bridges/drift_v/` contains the vendored V test bridge with SHA-256 provenance
  in `bridges/drift_v/PROVENANCE.sha256` (verified by `make bridge-provenance`).
- `tests/` holds bound V bridge test suites (`quantum_*_drift_test.v`, populated
  in Phase 4 after owner contract approval) covering all 9 behavioral contracts
  in `.drift/contracts/quantum-*.toml`.
- `run-drift.sh` runs the local `pilot` or `release` gate with retained evidence
  under `.drift-work/`. Never self-approve contracts; owner approval via
  `drift approve` is mandatory before sealing behavior.
