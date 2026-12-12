# Changelog

## [Unreleased]

## 0.1.0

- Implement root `quantum` gate-based circuit IR with atomic nonzero circuit-scoped `QubitId` / `ClassicalBitId` handles, QASM-validated register layouts, `Complex` arithmetic, analytic single-qubit unitary matrices, and explicit `CircuitLimits`.
- Implement `quantum.circuitio` (`quantum.io` surface, renamed to avoid `vlib/io` shadowing) bounded OpenQASM 2.0 / 3.0 reader and error-atomic writer, QIR Base/Adaptive profile checks and enforcement, JSON manifest export via `codec.json`, and source-located diagnostics separating unsupported features from syntax/semantic errors.
- Implement `quantum.sim` classical `StateVector` ($2^n$) and `DensityMatrix` ($4^n$) simulators with overflow-checked `base.resources.Limit` exponential RAM budgets, compensated norm/trace checks, `tensor` / `linalg` interop, noisy CPTP evolution, readout bit-flip sampling, and explicit provider fallback policy.
- Implement `quantum.stabilizer` bit-packed Aaronson–Gottesman CHP Clifford `Tableau`, $O(n)$ `PauliFrame`, space-time `Detector`, `collections.bitset`-backed `Syndrome`, and deterministic seeded `ShotBatch` sampling with fail-closed non-Clifford and non-Z basis rejection.
- Implement `quantum.compile` hardware `Topology` (undirected and directed), bijective `Layout`, `BasisGateSet`, `CostModel`, barrier-fenced inverse cancellation and rotation merging, basis lowering, and shortest-path SWAP routing with directed CX reversal.
- Implement `quantum.estimate` conditional fault-tolerant resource estimator (`LogicalResources`, three-component `ErrorBudget`, below-threshold `PhysicalModel`, versioned `Assumptions`, and non-inverting sensitivity interval `Estimate`).
- Implement `quantum.noise` CPTP quantum `Channel` Frobenius completeness validation (total-Pauli depolarizing convention), coherence-checked `Calibration` (`base.clock`, $T_2 \le 2T_1$), `NoiseModel`, Wilson/Wald/continuity-corrected Wilson `ConfidenceInterval`, and readout/ZNE mitigation.
- Implement `quantum.qec` Repetition $[[d, 1, d]]$ and full two-sector CSS Steane $[[7, 1, 3]]$ `CodeSpec`, validated built-in decoders and isolated-scratch external `DecoderProviderRef` adapters (`DecodeReply`), and `LogicalErrorRate` benchmarking with CI, latency, and throughput.
- Implement `quantum.provider` remote backend adapter with validated HTTPS/TLS and HTTP policy forwarding (`ProviderCallEnv`), `security.secrets.SecretBytes` credential isolation, `base.context` cancellation/deadlines, canonical-payload idempotent submission, `base.resources.Quota` shot/cost budgets with uncertain-outcome reservation retention, terminal-sticky status/best-effort cancel, and payload-CRC32C-checked `JobResult`.
- Verify all 9 modules with 18 native unit/law test suites, `examples/basic`, 9 owner-approved DRIFT 0.3 contracts (99 cases, 396 contract mutants killed), 0 LSan leaks under `-gc none`, 0 `vlint` diagnostics across 72 rules, and Windows cross-check.
