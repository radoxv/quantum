# Verification Strategy — `radoxv/quantum`

Verification combines native V unit/boundary/law tests, manual-memory
sanitizers, static linting, external-consumer probes, and DRIFT contract +
mutant gates.

## 1. Local & CI Verification Matrix

| Target | Command | Scope & Gate |
| --- | --- | --- |
| Import DAG | `make check-imports` | Enforces Phase-07 runtime allow-list, acyclic 4-layer graph, zero forbidden deps |
| Docs & Quick Start | `make check-docs` | Version parity, module doc coverage, Markdown links, README Quick Start `-W -gc none -check` |
| External consumer | `make ext-probe` | Imports `io` + `quantum` + all 8 submodules cleanly; runs `examples/basic` under GC and `-gc none` + LSan |
| Formatting | `make fmt` | `v fmt -verify` across root, all 8 submodules, and `examples/` |
| Static vet | `make vet` | `v vet` across **all** `.v` files including `*_test.v`, failing on any output |
| Native tests & example | `make test` | Runs every `*_test.v` (unit + laws) and `examples/basic` under default GC |
| Manual-memory LSan | `make lsan` | Compiles and runs every `*_test.v` and `examples/*/main.v` under `-gc none` + ASan/LSan/UBSan (**0 leaks**) |
| Linter | `make lint` | `vlint` (`vlint.toml` schema v2, `gc_none = true`, `--fail-on-warn --check-suppressions`, **0 diagnostics**) |
| Bridge provenance | `make bridge-provenance` | Verifies SHA-256 manifest of vendored `tools/drift/bridges/drift_v/` |
| DRIFT check & gate | `make drift-check`, `make drift-gate` | Validates contracts + runs `tools/drift/tests/` under `-W -gc none` with contract-mutant kill checks |
| Windows cross-check | `v -os windows -check` & CI `windows-latest` | Verifies portability across Linux and Windows |

## 2. Test Layers & Independent Oracles

- **Unit & negative boundary tests (`*_test.v`):** cover every `.unset` enum,
  zero-value struct, error code in `210000..210899`, out-of-bounds index,
  non-finite float (`NaN`/`Inf`), overflow, cross-circuit handle, non-CPTP
  channel, non-Clifford gate, quota exhaustion, and canceled/expired context.
- **Mathematical laws & differential suites (`*_laws_test.v`):** pinned
  deterministic seeds comparing `stabilizer.Tableau` against `sim.StateVector`,
  `compile` outputs against `sim.StateVector` up to global phase and layout
  permutation, `circuitio` OpenQASM round-trips, and `qec` decoders against an
  exhaustive brute-force minimum-weight oracle.
- **Opt-in Countergreen test-adequacy replay:** `make countergreen` accepts
  external `COUNTERGREEN_DIR` and `COUNTERGREEN_CONFIG` (`v-hermetic.toml`,
  read-only `VMODULES`) outside the repository checkout. This target is opt-in
  and never blocks `make check`.

## 3. Claim Boundaries

- Fixed seeds and small-qubit differential checks validate algebraic and
  statistical invariants within tested bounds; they are not exhaustive formal
  proofs.
- Classical simulation and QEC benchmark suites never imply physical hardware
  qualification or safety certification.
