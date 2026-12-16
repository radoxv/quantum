# Mathematical Laws & Independent Oracles — `radoxv/quantum`

Every module pairs unit/boundary tests with law and model-based suites
(`*_laws_test.v`) driven by pinned deterministic seeds and independent oracles
that never duplicate internal production predicates.

## 1. `quantum` (Root — Gate-Based IR)

- **Single-Qubit Unitarity Law:** for every unitary 1-qubit `Operation`
  (`I, X, Y, Z, H, S, Sdg, T, Tdg, SX, RX, RY, RZ, P, U3`) across randomized
  finite angles, $U^\dagger U = I$ and $U U^\dagger = I$ within $10^{-12}$.
- **Circuit-Handle Isolation & Distinctness Law:** `QubitId` / `ClassicalBitId`
  handles from circuit $A$ are always rejected by circuit $B$; multi-qubit
  gates with repeated qubit indices (`cx(q, q)`, `ccx(a, a, c)`) fail atomically
  leaving `op_count()` unchanged.
- **Clone & Copy-Into Equivalence:** `clone()` and `copy_ops_into` preserve
  exact operation sequence and depth; undersized `dst` leaves `dst` untouched.

## 2. `quantum.circuitio` (`quantum.io`)

- **OpenQASM Semantic Round-Trip Law:** for generated circuits spanning all
  standard gates, parameterized rotations, resets, barriers, and measurements,
  `parse_qasm(to_qasm(c, profile), profile)` recovers an operation-equivalent
  circuit under both `.openqasm_2` and `.openqasm_3`.
- **Unsupported vs Invalid Separation:** OpenQASM control flow (`if`/`for`/
  `while`/`switch`) and unsupported custom gates always report
  `DiagnosticKind.unsupported_*` (`err_unsupported_feature`), distinct from
  malformed syntax (`err_syntax_invalid`).
- **Error-Atomic Formatting:** `write_qasm_into` and
  `write_qir_manifest_json_into` leave `dst` byte-for-byte untouched when
  `dst.len` is insufficient.

## 3. `quantum.sim`

- **Normalization & Born Rule Conservation:** after any sequence of unitary
  gates on $n$-qubit `StateVector`, $\sum_x |\alpha_x|^2 = 1$ within tolerance
  (checked via compensated sum and `linalg.vector_norm` over `to_tensor()`).
- **Bell & GHZ Independent Oracles:** `H(0); CX(0, 1)` produces exact amplitudes
  $(1/\sqrt{2}, 0, 0, 1/\sqrt{2})$ and samples strictly in $\{00, 11\}$; $n$-qubit
  GHZ produces strictly $\{0^n, 1^n\}$.
- **Density-Matrix Physicality & StateVector Refinement:** for pure circuits,
  $\rho = |\psi\rangle\langle\psi|$ matches `StateVector` probabilities exactly;
  after any valid CPTP channel, $\text{Tr}(\rho) = 1$, $\rho = \rho^\dagger$,
  and $1/2^n \le \text{Tr}(\rho^2) \le 1$.
- **Opt-In Local 1Q/2Q Gate Fusion Differential Law:** across deep random
  1Q+2Q+CCX circuits ($n = 4..14$ qubits, $50..500$ gates), `FusionMode.local_1q`
  and `FusionMode.local_2q` preserve complex amplitudes including global phase
  ($\|\psi_{\text{fused}} - \psi_{\text{unfused}}\|_2 \le 10^{-12}$,
  $\max_i |\alpha_i^{\text{fused}} - \alpha_i^{\text{ref}}| \le 10^{-12}$),
  preserve unit norm ($|\|\psi\|_2 - 1| \le 10^{-12}$), and respect strict
  barrier/reset/measurement fences.
- **Walker–Vose Alias Table Exact-Mass & Statistical Law:** reconstructing
  assigned mass from `(bucket_prob(i), bucket_alias(i))` matches exact
  normalized Born probabilities within $10^{-13}$ with exact zero mass on
  zero-probability states; high-shot sampling (`SampleMethod.alias_vose_v1`)
  replays deterministically for identical seeds and satisfies TVD and pooled
  Pearson chi-squared parity against exact $|\psi_i|^2$.

## 4. `quantum.stabilizer`

- **Symplectic Commutation Invariant:** after every random Clifford sequence,
  all $n$ stabilizers pairwise commute and destabilizer $i$ anticommutes solely
  with stabilizer $i$ (`check_commutation() == true`).
- **Differential Refinement vs `quantum.sim`:** on randomized Clifford circuits
  (1..6 qubits, deterministic and random measurements), `Tableau` measurement
  probabilities and Pauli expectations agree with the independent dense
  `StateVector` oracle!
- **PauliFrame Commutation Law:** propagating a Pauli error $P$ through a
  Clifford circuit $C$ matches conjugating $C P C^\dagger$ in the dense oracle.
- **Fail-Closed Non-Clifford Rejection:** circuits containing `T`, `Tdg`, `RX`,
  `RY`, `RZ`, `P`, `U3`, or `CCX` fail closed without mutating the tableau.

## 5. `quantum.compile`

- **Compilation Equivalence Up to Global Phase & Final Layout:** for small
  circuits ($n \le 4$) compiled through `cancel_inverses`, `merge_rotations`,
  `decompose_to_basis`, and `route_swaps` onto constrained topologies (line,
  ring, star), simulating the compiled circuit and permuting basis states by
  `final_layout` yields state fidelity $|\langle\psi_{\text{orig}}|\psi_{\text{comp}}\rangle|^2 = 1$
  within $10^{-11}$!
- **Topology Adjacency & Bijection Invariants:** after `route_swaps`, every
  2-qubit gate acts on an adjacent edge of `Topology`, and `initial_layout` /
  `final_layout` remain exact bijections.

## 6. `quantum.estimate`

- **Monotonicity & Sensitivity Laws:** increasing `physical_error_rate` $p$
  (while $p < p_{\text{th}}$), tightening `ErrorBudget`, or increasing T-count
  monotonically never decreases `code_distance` or `physical_qubits.nominal`;
  interval bounds always satisfy `low <= nominal <= high`.
- **Threshold Fail-Closed Law:** $p \ge p_{\text{th}}$ is unconditionally
  rejected (`err_above_threshold`).

## 7. `quantum.noise`

- **CPTP Completeness Law:** every constructed channel satisfies
  $\|\sum_k K_k^\dagger K_k - I\|_F \le \text{tol}$; perturbed non-CPTP Kraus
  sets fail closed with `err_non_cptp_channel`.
- **Coherence & Interval Laws:** `Calibration` enforces $T_2 \le 2 T_1$;
  `proportion_ci` guarantees $0 \le \text{lower} \le \hat{p} \le \text{upper} \le 1$,
  Wilson intervals achieve nominal empirical coverage on seeded interior
  Bernoulli ensembles and shrink monotonically at fixed empirical proportion as
  sample count grows, and `normal_wald` zero-width boundary behavior at `0/n`
  and `n/n` is explicitly tested and documented.

## 8. `quantum.qec`

- **Exact Minimum-Weight Decoding Oracle:** for Repetition $[[d,1,d]]$ ($d \in \{3,5,7\}$)
  on its declared error sector (`.bit_flip_x` or `.phase_flip_z`) and for
  Steane $[[7,1,3]]$ across **both** CSS sectors (all 21 weight-1 Pauli errors:
  7 X + 7 Z + 7 Y = X+Z), every error pattern of weight $w \le \lfloor (d-1)/2 \rfloor$
  is decoded with 0 residual logical error, verified exhaustively against an
  independent brute-force weight-enumeration oracle!
- **Logical Error Suppression Law:** below threshold ($p \ll 0.5$), Repetition
  $d=5$ yields strictly lower logical error rate than $d=3$ on seeded i.i.d.
  bit-flip ensembles.
- **Reviewed Provider Attestation & Conformance Gate:** external
  `DecoderProviderRef` without `caller_attests_review == true` or failing the
  all-zero syndrome conformance check fails closed before invocation.

## 9. `quantum.provider`

- **Canonical Submission Idempotency Law:** submitting the same
  `(idempotency_key, format, canonical QASM payload, shots)` returns the
  identical `JobId` without double-consuming shot/cost quota (even when quotas
  or `max_tracked_jobs` are already full); reusing the same `idempotency_key`
  with a different payload, format, or shot count fails closed with
  `err_idempotency_conflict`.
- **Quota Conservation & Uncertain-Outcome Law:**
  `used_shots() + remaining_shots == shot_budget` at all times; definitive
  `.rejected_not_executed` replies roll back reserved quotas atomically, while
  `.outcome_unknown` / transport errors retain both reservations and the
  idempotency entry until explicitly reconciled via
  `release_confirmed_rejected`.
- **Secret Forwarding & Non-Leakage:** `ProviderCallEnv` forwards validated
  endpoint, `TlsPolicy`, `HttpLimits`, and `&SecretBytes` to every adapter call;
  API tokens never appear in `JobStatus`, `JobResult`, `str()`, or errors;
  terminal job states are sticky and never regress on `status`/`cancel`.
