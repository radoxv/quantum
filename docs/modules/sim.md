# Module `quantum.sim`

- **V6 Surface:** `quantum.sim` (P2)
- **Import:** `import quantum.sim`
- **Layer:** 2
- **Allowed runtime imports:** `quantum`, `quantum.noise`, `base.errors`, `base.resources`, `kernels`, `kernels.numeric`, `kernels.random`, `linalg`, `math`, `memory`, `tensor`
- **Error code range:** `210200..210299`

## Responsibility

RAM-bounded classical statevector ($2^n$) and density-matrix ($4^n$) quantum
simulators with explicit `base.resources.Limit` exponential memory budgets,
compensated probability/norm checks (`kernels.numeric`), deterministic seeded
Born-rule sampling (`kernels.random`), CPTP noisy evolution (`quantum.noise`),
`tensor.Tensor[f64]` / `linalg.vector_norm` interoperability, and explicit
fallback policy to `quantum.provider`.

## Stable Error Codes

| Constant | Code | Category | Meaning |
| --- | --- | --- | --- |
| `err_invalid_config` | `210201` | `invalid_input` | Invalid `SimLimits`, `SimulatorConfig`, `.unset` mode/fallback/algorithm, or bad tolerance |
| `err_uninitialized` | `210202` | `invalid_input` | Operation on zero-valued or destroyed `StateVector`, `DensityMatrix`, `Simulator`, or `MeasurementSummary` |
| `err_budget_exceeded` | `210203` | `limit_exceeded` | Circuit qubit count or $2^n$/$4^n$ memory footprint exceeds `SimLimits` RAM budget |
| `err_fallback_required` | `210204` | `unavailable` | Circuit exceeds classical budget under `FallbackPolicy.recommend_provider` |
| `err_out_of_bounds` | `210205` | `invalid_input` | Qubit or basis index out of range |
| `err_dimension_mismatch` | `210206` | `invalid_input` | Statevector/circuit qubit mismatch or inner-product dimension mismatch |
| `err_buffer_too_small` | `210207` | `invalid_input` | Caller `dst` too small in `probabilities_into` |
| `err_norm_violation` | `210208` | `corrupt` | State norm or density-matrix trace/Hermiticity drifted outside `norm_tolerance` |
| `err_overflow` | `210209` | `invalid_input` | Exponential dimension or byte-size arithmetic overflow |
| `err_invalid_shots` | `210210` | `invalid_input` | Shot count `<= 0` or `> limits.max_shots` |

## Public Types & Functions

- `pub const max_summary_cbits = 64`
- `pub fn is_classical_simulation() bool` (always `true`)
- Enums (`.unset` first): `SimMode` (`.statevector`, `.density_matrix`), `FallbackPolicy` (`.fail_closed`, `.recommend_provider`).
- `SimLimits` (`max_statevector_qubits`, `max_density_qubits`, `max_memory_bytes resources.Limit`, `max_shots`, `norm_tolerance`, `validate() !`).
- `BudgetCheck` (`mode`, `fits_budget`, `required_bytes`, `recommend_provider`).
- `SimulatorConfig` (`mode`, `limits`, `fallback`, `rng_algo`, `validate() !`).
- `StateVector` (`new_state_vector`, `is_valid`, `num_qubits`, `dim`, `amplitude`, `probability`, `probabilities_into`, `norm_sq`, `check_normalized`, `expectation_z`, `inner_product`, `fidelity`, `apply_gate`, `apply_circuit`, `to_tensor`, `tensor_l2_norm`, `destroy`).
- `DensityMatrix` (`new_density_matrix`, `is_valid`, `num_qubits`, `dim`, `entry`, `probability`, `probabilities_into`, `trace`, `purity`, `is_hermitian`, `apply_gate`, `apply_channel`, `apply_circuit_noisy`, `to_tensor`, `destroy`).
- `OutcomeCount` (`bitstring u64`, `count u64`), `MeasurementSummary` (`is_valid`, `num_cbits`, `shots`, `seed`, `unique_outcomes`, `outcome_at`, `count_of`, `empirical_prob`, `destroy`).
- `Simulator` (`new_simulator`, `is_valid`, `check_budget`, `sample`, `sample_noisy`, `destroy`).

## Invariants & Boundaries

- **Budget check vs execution:** `Simulator.check_budget` returns a `BudgetCheck`
  report (`fits_budget`, `required_bytes`, `recommend_provider`) without failing
  on budget overflow; `sample` / `sample_noisy` fail closed with
  `err_budget_exceeded` (under `.fail_closed`) or `err_fallback_required` (under
  `.recommend_provider`).
- **Representability & RAM bounds:** qubit exponents are validated before bit
  shifting; $2^n \times 16$ (`StateVector`) and $4^n \times 16$ (`DensityMatrix`)
  byte footprints are checked with overflow-safe arithmetic against
  `max_memory_bytes` (bounding the primary state buffer) and allocator limits
  before allocation. `.unlimited` never bypasses `max_*_qubits` or integer
  representability.
- **Classical bitstring encoding:** `MeasurementSummary` supports up to
  `max_summary_cbits = 64` classical bits (cbit `k` -> bit `k`, LSB = cbit 0;
  unwritten bits are 0; repeated writes overwrite); circuits with `num_cbits > 64`
  fail closed with `err_budget_exceeded`.
- **Density-matrix noisy evolution vs sampling:** `DensityMatrix.apply_circuit_noisy`
  applies unitary gates, CPTP channels, non-selective Z-measurement dephasing,
  and reset channels; `Simulator.sample_noisy` uses density-matrix mode (even if
  `cfg.mode == .statevector`, checking density budgets!), executing per-shot
  conditional projective Born trajectories when mid-circuit measurement/reset is
  present and applying readout bit-flip to the recorded classical bit only.
- `StateVector.norm_sq` uses `kernels.numeric.sum_compensated`; `tensor_l2_norm`
  reshapes the contiguous `[2^n, 2]` `tensor.Tensor[f64]` to a 1D `[2*2^n]` view
  and delegates to `linalg.vector_norm`.
- **Specialized `StateVector` unitary kernels:** diagonal (`id`, `z`, `s`, `sdg`,
  `t`, `tdg`, `rz`, `phase`, `cz`) and permutation (`x`, `y`, `cx`, `cy`, `swap`,
  `ccx`) gates execute via branchless strided loops directly over active basis
  amplitudes without dense zero-element matrix multiplications, preserving exact
  little-endian qubit bit ordering and fail-closed error atomicity.
- Single owner; call `destroy()` idempotently under `-gc none`.
