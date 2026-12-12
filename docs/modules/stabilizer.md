# Module `quantum.stabilizer`

- **V6 Surface:** `quantum.stabilizer` (P2)
- **Import:** `import quantum.stabilizer`
- **Layer:** 1
- **Allowed runtime imports:** `quantum`, `base.errors`, `collections.bitset`, `kernels.bits`, `kernels.random`, `memory`
- **Error code range:** `210300..210399`

## Responsibility

Polynomial-time ($O(n^2)$) bit-packed Aaronson–Gottesman CHP Clifford stabilizer
`Tableau` simulator, $O(n)$ `PauliFrame` error propagation without dense state,
space-time QEC `Detector` definitions, `collections.bitset.BitSet`-backed
`Syndrome` records, and deterministic seeded `ShotBatch` sampling.

## Stable Error Codes

| Constant | Code | Category | Meaning |
| --- | --- | --- | --- |
| `err_invalid_config` | `210301` | `invalid_input` | Invalid `TableauLimits`, zero/negative qubit count, or `.unset` Pauli/algorithm |
| `err_uninitialized` | `210302` | `invalid_input` | Operation on zero-valued or destroyed `Tableau`, `PauliFrame`, `Detector`, `Syndrome`, or `ShotBatch` |
| `err_non_clifford_gate` | `210303` | `unsupported` | Non-Clifford gate (`T`, `Tdg`, `RX`, `RY`, `RZ`, `P`, `U3`, `CCX`) rejected fail-closed |
| `err_out_of_bounds` | `210304` | `invalid_input` | Qubit, shot, measurement, or detector index out of range |
| `err_limit_exceeded` | `210305` | `limit_exceeded` | Qubit count or shot count exceeds `TableauLimits` |
| `err_duplicate_qubit` | `210306` | `invalid_input` | Two-qubit Clifford gate received identical control and target qubits |
| `err_invalid_detector` | `210307` | `invalid_input` | Empty/duplicate detector targets, non-finite coordinates, or out-of-range classical bit reference |
| `err_overflow` | `210308` | `invalid_input` | Tableau or batch size arithmetic overflow |
| `err_unsupported_basis` | `210309` | `unsupported` | Non-Z projective measurement basis (`.x` or `.y`) rejected in Clifford tableau |

## Public Types & Functions

- Constants: `max_detector_targets = 4096`, `max_syndrome_checks = 65536`.
- Enum (`.unset` first): `PauliKind` (`.i`, `.x`, `.y`, `.z`).
- `TableauLimits` (`max_qubits`, `max_shots`, `validate() !`).
- `Tableau` (`new_tableau`, `is_valid`, `num_qubits`, `apply_gate`, `measure_z`, `apply_circuit`, `check_commutation`, `reset`, `destroy`).
- `PauliFrame` (`new_pauli_frame`, `is_valid`, `num_qubits`, `inject_error`, `apply_gate`, `apply_circuit`, `measure_z_flip`, `x_weight`, `z_weight`, `clear`, `destroy`).
- `Detector` (`new_detector`, `is_valid`, `coord_x`, `coord_y`, `coord_t`, `target_count`, `evaluate`, `destroy`).
- `Syndrome` (`new_syndrome`, `from_bitset`, `is_valid`, `len`, `weight`, `is_triggered`, `set_triggered`, `copy_bits_into`, `clone`, `destroy`).
- `ShotBatch` (`is_valid`, `shots`, `num_cbits`, `num_detectors`, `seed`, `measurement_at`, `detector_at`, `syndrome_at`, `destroy`).
- `sample_circuit(c &quantum.Circuit, detectors []Detector, shots int, seed u64, algo random.Algorithm, limits TableauLimits) !ShotBatch`.

## Invariants & Boundaries

- Every tableau row is bit-packed into `ceil(n / 64)` `u64` words for X and Z
  vectors plus a phase bit $r \in \{0, 1\}$, using `kernels.bits.popcount_u64`
  for exact symplectic commutation checks.
- `Tableau.apply_circuit` validates that every operation in `c` is a supported
  Clifford gate, `reset`, `barrier`, or **Z-basis** `measure` **before**
  mutating tableau state or advancing `rng` (non-Clifford gates fail closed with
  `err_non_clifford_gate`; X/Y measurements fail closed with `err_unsupported_basis`).
- `Detector` target indices reference final classical bit positions
  (`0 <= idx < c.num_cbits()`), rejecting empty, negative, duplicate, or
  out-of-range targets before shot 0. Calling `ShotBatch.syndrome_at(shot)` when
  `num_detectors() == 0` fails closed with `err_out_of_bounds`.
- `Syndrome.copy_bits_into` overwrites every bit in an equal-universe caller
  `BitSet` atomically without aliasing raw word pointers.
- Single owner; call `destroy()` idempotently under `-gc none`.
