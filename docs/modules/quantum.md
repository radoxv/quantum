# Module `quantum` (Root)

- **V6 Surface:** `quantum` (P2)
- **Import:** `import quantum`
- **Layer:** 0
- **Allowed runtime imports:** `base.errors`, `math`, `memory`, `sync.stdatomic`
- **Error code range:** `210000..210099`

## Responsibility

Portable gate-based quantum circuit intermediate representation (`Circuit`),
exact `Complex` value arithmetic, circuit-scoped `QubitId` and `ClassicalBitId`
handles, quantum/classical register layout (`RegisterRange`), gate and
measurement `Operation` descriptors, 1-qubit unitary matrix evaluation, and
structural circuit validation with explicit `CircuitLimits`.

## Stable Error Codes

| Constant | Code | Category | Meaning |
| --- | --- | --- | --- |
| `err_invalid_config` | `210001` | `invalid_input` | Invalid `CircuitLimits`, zero/negative qubit count, or invalid register size/name |
| `err_uninitialized` | `210002` | `invalid_input` | Operation on zero-valued or destroyed `Circuit` or invalid handle |
| `err_out_of_bounds` | `210003` | `invalid_input` | Qubit, classical bit, register, or operation index out of range |
| `err_cross_circuit_handle` | `210004` | `conflict` | `QubitId` or `ClassicalBitId` passed to a different `Circuit` than its owner |
| `err_duplicate_qubit` | `210005` | `invalid_input` | Multi-qubit gate received identical control/target qubit indices |
| `err_invalid_gate` | `210006` | `invalid_input` | `.unset` gate/basis, invalid arity, or unsupported unitary query |
| `err_non_finite_param` | `210007` | `invalid_input` | `NaN` or `+-Inf` rotation angle or complex component |
| `err_limit_exceeded` | `210008` | `limit_exceeded` | Qubit, classical bit, operation, or register count exceeded `CircuitLimits` |
| `err_duplicate_register` | `210009` | `conflict` | Register name already exists in the circuit |
| `err_buffer_too_small` | `210010` | `invalid_input` | Caller `dst` slice too small in `copy_ops_into` |

## Public Types & Functions

- `pub const version = '0.1.0'`, `pub const max_register_name_bytes = 64`
- `pub fn has_physical_qubit_hardware() bool` (always `false`)
- `Complex` (`re`, `im`): `new_complex`, `complex_zero`, `complex_one`, `complex_i`, `add`, `sub`, `mul`, `conj`, `scale`, `norm_sq`, `abs`, `is_finite`, `approx_eq`.
- Enums (`.unset` first): `GateKind` (`arity`, `param_count`, `is_clifford`, `is_unitary`, `is_measurement`, `name`), `Basis`, `RegisterKind`.
- Handles & layout: `QubitId` (`is_valid`, `index`, `circuit_id`), `ClassicalBitId` (`is_valid`, `index`, `circuit_id`), `RegisterRange` (`is_valid`, `kind`, `start`, `size`, `circuit_id`).
- `Operation` (`validate_for(num_qubits, num_cbits) !`), `single_qubit_matrix(op Operation) !(Complex, Complex, Complex, Complex)`.
- `CircuitLimits` (`max_qubits`, `max_cbits`, `max_ops`, `max_registers`, `validate() !`), `preset_circuit_limits(max_qubits, max_ops) !CircuitLimits`.
- `Circuit` (`new_circuit`, `is_valid`, `id`, `num_qubits`, `num_cbits`, `limits`, `qubit`, `cbit`, `register_quantum`, `register_classical`, `register_count`, `register_at`, `copy_register_name_into`, `add_op`, `id_gate`, `x`, `y`, `z`, `h`, `s`, `sdg`, `t`, `tdg`, `sx`, `rx`, `ry`, `rz`, `phase`, `u3`, `cx`, `cy`, `cz`, `swap`, `ccx`, `reset`, `barrier`, `measure`, `measure_in_basis`, `op_count`, `op_at`, `copy_ops_into`, `depth`, `gate_count`, `is_clifford_only`, `has_measurements`, `validate`, `clone`, `destroy`).

## Invariants & Boundaries

- **Bit-endianness convention:** little-endian qubit indexing across the entire
  repository — qubit `q` corresponds to bit `(basis_index >> q) & 1` (qubit 0 is LSB).
- Every `Circuit` receives a process-unique nonzero `circuit_id` from an atomic
  counter; `QubitId.is_valid()` checks structural handle shape (`cid != 0 && idx >= 0`),
  while liveness and circuit ownership are enforced when passed to a `Circuit`.
- Register names must be valid ASCII OpenQASM identifiers (`[a-z][a-zA-Z0-9_]*`,
  `1..max_register_name_bytes`) for reversible serialization; rejected register
  calls leave offsets and existing entries untouched.
- Multi-qubit gates (`cx`, `cy`, `cz`, `swap`, `ccx`) enforce pairwise-distinct
  qubit indices before mutating `Circuit.ops`.
- All rotation angles (`theta`, `phi`, `lam`) must be finite IEEE-754 `f64`
  values; `NaN` and `+-Inf` fail closed atomically.
- Single owner; call `Circuit.destroy()` idempotently under `-gc none`.
