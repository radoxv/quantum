# Changelog

## [Unreleased]

- Add a fail-closed Linux CI gate requiring 65% line coverage in each executable library source file.

## 0.2.2

- Avoid heap staging for circuit encoders and exercise independent circuit construction under ThreadSanitizer.

## 0.2.1
- Harden `quantum.circuitio`: validate register identifier syntax and profile-specific OpenQASM 2.0/3.0 reserved keywords in `add_reg`, reject embedded NUL, ASCII control bytes, and bare carriage returns (`\r`) with exact source-located diagnostics, replace upfront `max_output_bytes` allocations in `write_qasm_into`/`to_qasm`/`write_qir_manifest_json_into` with bounded geometric staging, enforce `IoLimits.circuit_limits` prior to QIR manifest evaluation, and avoid $O(n_{\text{qubits}})$ scratch allocation in `QirProfile.check_circuit` for wide circuits.
- Harden `quantum.compile`: remap operations through `initial_layout` when compilation pipelines omit `.route_swaps` to preserve unitary equivalence under `(initial_layout, final_layout)`, fix `.y` gate basis lowering priority (`RY` / `U3` / `X·Z` / general `S`/`Sdg` conjugation), preserve unitary equivalence on large rotation angles (`|angle| > 1e3`) by emitting separate `RZ(angle); RZ(pi)` ops, and fix `-gc none` cleanup of `ops`/`init_layout`/`cur_layout` on `after_cost` failure.
- Harden `quantum.noise`: use an exact stack-allocated fixed-point dyadic accumulator (`[70]u32` signed residual at $2^{-2148}$ resolution and `[140]u32` squared Frobenius comparison against $\text{tol}^2$ at $2^{-4296}$ resolution) in `Channel.verify_cptp` so CPTP completeness checks are order-independent with zero cancellation, underflow, or rounding loss.
- Harden `quantum.estimate`: use cross-multiplied 106-bit `ScaledDd` arithmetic with an exact arbitrary-precision dyadic tie-breaker (`eval_at_p_exact_le`) for `eval_at_p`, lossless 64-bit `u64` conversion with exact `frexp`/`ldexp` boundary verification for magic-state factory rounds, and integer-limb ceiling conversion (`dd_ceil_to_u64`) for rotation synthesis counts.
- Harden `quantum.sim`: validate relative diagonal negativity, preflight retained entries, and clamp negligible negative roundoff during `DensityMatrix.measure_z_projective`, and use shared scale-invariant renormalization for subnormal/extreme amplitudes in `StateVector.measure_z`.
- Harden `quantum.qec`: verify external decoder `scratch` validity, universe size, and zero-syndrome logical parity after callback return in smoke-checks and `decode`, and compute fallible metadata before writing `dst`.
- Harden `quantum.provider`: grow `Backend.jobs` incrementally from bounded initial capacity up to `max_tracked_jobs` (preventing upfront OOM), recheck context cancellation/deadlines immediately before transport dispatch with atomic quota rollback, and destroy caught quota-release errors under `-gc none`.

## 0.2.0

- Add opt-in local 1-qubit and 2-qubit gate fusion (`FusionMode.disabled`, `FusionMode.local_1q`, `FusionMode.local_2q`, `FusedPlan`, `fuse_local_gates`, `StateVector.apply_fused_plan`, `StateVector.apply_circuit_fused`, and `SimulatorConfig.fusion_mode` defaulting to `.disabled`), combining commuting gates on the same 1 or 2 qubits into 2x2 / 4x4 unitaries while preserving exact barriers/resets/measurements fences, exact identity compaction, 0-ULP default unfused parity, and fail-closed rejection in `density_matrix` / `sample_noisy` modes.
- Add opt-in versioned Walker–Vose `O(1)` alias sampling (`SampleMethod.cdf_binary_v1`, `SampleMethod.alias_vose_v1`, `AliasTable`, `new_alias_table`, `bucket_prob`, `bucket_alias`, `sample_index`, `sample_into`, and `SimulatorConfig.sample_method` defaulting to `.cdf_binary_v1`), preserving bit-exact default seeded binary-search CDF shot sequences while failing closed on non-terminal circuits (`!terminal_only`) and upgrading `MeasurementSummary` outcome sorting to in-place `O(U log U)` zero-allocation heapsort.
- Add differential amplitude/norm oracles across `n = 4..14` qubits (`50..500` random 1Q+2Q+CCX gates), deterministic Walker–Vose table mass reconstruction and pooled chi-squared / TVD statistical oracles, and 7 new DRIFT cases in `.drift/contracts/quantum-sim.toml` (106 total cases across 9 contracts, 428 contract assertion mutants killed).

## 0.1.1

- Specialize `quantum.sim` `StateVector` unitary kernels for 1-qubit diagonal and permutation gates (`id`, `z`, `s`, `sdg`, `t`, `tdg`, `rz`, `phase`, `x`, `y`) and branchless strided 2-/3-qubit kernels (`cx`, `cy`, `cz`, `swap`, `ccx`), avoiding dense zero-element multiplications while preserving exact little-endian qubit ordering, norm conservation, and fail-closed error atomicity.
- Add independent dense `2x2` / `4x4` / `8x8` differential oracle tests across `n = 1..10` qubits (including both 2-qubit orientations, all 6 Toffoli `(c1, c2, t)` permutations, `.rz` vs `.phase` global-phase checks, signed-zero input checks, and 0-ULP verification on non-zero components) plus fail-closed `StateVector` atomicity tests.
- Sync CI ecosystem dependency pins in `.github/workflows/ci.yml` and enable `attach_drift_evidence: true` in `.github/workflows/release.yml`.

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

## [Unreleased]


- **Tooling (`vlint.toml`):** enable `vlint 0.3.6` rules `mem-spawn-stack-addr-leak = "error"` (`vlang/v#35004`) and `mem-uninit-voidptr-hazard = "warn"` (76/76 rules).
- **CI (`v_deps`):** sync pinned dependency refs to v0.2.2 (storage), v0.4.2 (bench), v0.4.0 (inspect).
