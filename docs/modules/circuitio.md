# Module `quantum.circuitio`

- **V6 Surface:** `quantum.io` (P2) — renamed to `circuitio` to avoid shadowing `vlib/io` (matching `tasks.byteio`)
- **Import:** `import quantum.circuitio`
- **Layer:** 1
- **Allowed runtime imports:** `quantum`, `base.errors`, `codec`, `codec.json`, `math`, `strconv`
- **Error code range:** `210100..210199`

## Responsibility

Bounded OpenQASM 2.0 and OpenQASM 3.0 circuit parser (`parse_qasm`) and writer
(`write_qasm_into`, `to_qasm`), QIR execution profile checker (`QirProfile`,
`check_circuit`), JSON IR profile manifest export via `codec.json`
(`write_qir_manifest_json_into`), and structured source-located diagnostics
explicitly separating unsupported features from invalid syntax.

## Stable Error Codes

| Constant | Code | Category | Meaning |
| --- | --- | --- | --- |
| `err_invalid_config` | `210101` | `invalid_input` | `.unset` `FormatProfile`, invalid `IoLimits`, or invalid `QirProfile` |
| `err_uninitialized` | `210102` | `invalid_input` | Operation on zero-valued or destroyed `Circuit`, `ParseResult`, or `Diagnostic` |
| `err_limit_exceeded` | `210103` | `limit_exceeded` | Input bytes, output bytes, line count, or circuit limits exceeded |
| `err_buffer_too_small` | `210104` | `invalid_input` | Caller `dst` buffer too small in `write_qasm_into` or `write_qir_manifest_json_into` |
| `err_syntax_invalid` | `210105` | `invalid_input` | Malformed OpenQASM header, token, qubit index, angle expression, or semicolon |
| `err_unsupported_feature` | `210106` | `unsupported` | Unsupported OpenQASM control flow (`if`/`for`/`while`/`switch`), custom `gate`, or unrecognized gate |
| `err_profile_violation` | `210107` | `conflict` | Circuit violates declared `QirProfile` constraints (qubit/cbit ceiling, reset, mid-circuit measure, non-Z basis) |
| `err_semantic_invalid` | `210108` | `invalid_input` | Valid syntax referencing undeclared register, out-of-range index, or duplicate qubit in multi-qubit gate |

## Public Types & Functions

- Enums (`.unset` first): `FormatProfile` (`.openqasm_2`, `.openqasm_3`, `.qir_base_profile`, `.qir_adaptive_profile`), `DiagnosticSeverity` (`.info_ok`, `.warning`, `.error`), `DiagnosticKind` (`.none_valid`, `.syntax_invalid`, `.unsupported_gate`, `.unsupported_control_flow`, `.profile_violation`, `.limit_exceeded`, `.semantic_invalid`).
- `Diagnostic` (`severity`, `kind`, `line`, `column`, `code`, `message`, `is_valid`, `destroy`).
- `IoLimits` (`max_input_bytes`, `max_output_bytes`, `max_lines`, `max_diagnostics`, `circuit_limits`, `validate() !`).
- `QirProfile` (`profile`, `major_version`, `minor_version`, `max_qubits`, `max_cbits`, `allow_mid_circuit_measure`, `allow_reset`, `allow_dynamic_control_flow`, `validate() !`, `check_circuit(c &quantum.Circuit) !ProfileCheckReport`, `enforce_circuit(c &quantum.Circuit) !`), presets `preset_qir_base_profile(max_qubits, max_cbits) !QirProfile`, `preset_qir_adaptive_profile(max_qubits, max_cbits) !QirProfile`.
- `ProfileCheckReport` (`compatible`, `mid_circuit_measures`, `reset_count`, `violation_code`, `is_valid`).
- `ParseResult` (`is_valid`, `profile`, `num_qubits`, `op_count`, `clone_circuit`, `take_circuit`, `diagnostic_count`, `diagnostic_at`, `destroy`).
- `write_qasm_into(c &quantum.Circuit, profile FormatProfile, mut dst []u8, limits IoLimits) !int`
- `to_qasm(c &quantum.Circuit, profile FormatProfile, limits IoLimits) !string`
- `parse_qasm(src string, profile FormatProfile, limits IoLimits) !ParseResult`
- `diagnose_qasm(src string, profile FormatProfile, limits IoLimits) !Diagnostic` (returns `Diagnostic{severity: .info_ok, kind: .none_valid}` on valid input, or the primary source-located error `Diagnostic` on malformed/unsupported input; fails only on invalid `profile`/`limits`)
- `write_qir_manifest_json_into(c &quantum.Circuit, profile QirProfile, mut dst []u8, limits IoLimits) !int`

## Invariants & Boundaries

- `QirProfile.validate()` enforces that `.qir_base_profile` forbids
  `allow_mid_circuit_measure`, `allow_reset`, and `allow_dynamic_control_flow`.
  `check_circuit` always returns a `ProfileCheckReport` on valid inputs;
  `enforce_circuit` fails closed with `err_profile_violation` when incompatible.
- `ParseResult` encapsulates its owned `Circuit` privately (`clone_circuit()` /
  invalidating `take_circuit()`) to prevent shallow-copy double-free under `-gc none`.
- **Supported OpenQASM subset & dialect isolation:** `.openqasm_2` requires
  `OPENQASM 2.0;`, `qreg`/`creg`, `measure q[i] -> c[j];`, and optional
  `include "qelib1.inc";` (also accepts OpenQASM 2 built-ins `U(...)` and `CX`);
  `.openqasm_3` requires `OPENQASM 3;` or `OPENQASM 3.0;`, `qubit[n]`/`bit[n]`,
  `c[j] = measure q[i];`, and optional `include "stdgates.inc";`. Cross-dialect
  syntax fails closed (`err_syntax_invalid`); unsupported includes, bare register
  broadcasts (`h q;`, `measure q -> c;`), custom `gate` declarations, and
  control flow (`if`/`for`/`while`/`switch`) fail closed with
  `err_unsupported_feature` and 1-based `(line, column)`.
- Angle formatting and parsing use `strconv.f64_to_str_l` and `strconv.atof64`
  (normalizing `-0.0` to `0.0`) for exact binary64 round-trip fidelity.
- Input byte and line bounds are checked before parser allocation.
- `write_qasm_into` and `write_qir_manifest_json_into` stage output and check
  `dst.len` before mutating a single byte of `dst` (error atomicity).
- OpenQASM 2.0/3.0 measurement serialization requires Z-basis measurements; X/Y
  basis measurements fail closed with `err_unsupported_feature`.
