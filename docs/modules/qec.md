# Module `quantum.qec`

- **V6 Surface:** `quantum.qec` (P2)
- **Import:** `import quantum.qec`
- **Layer:** 2
- **Allowed runtime imports:** `quantum`, `quantum.noise`, `quantum.stabilizer`, `base.errors`, `collections.bitset`, `kernels.bits`, `kernels.random`, `math`, `observe`
- **Error code range:** `210700..210799`

## Responsibility

Quantum error-correction code specifications (`CodeSpec`: Repetition
$[[d, 1, d]]$ for odd $d \ge 3$ and Steane $[[7, 1, 3]]$ CSS code), syndrome
computation over `collections.bitset.BitSet` and `stabilizer.Syndrome`,
validated built-in minimum-weight decoders plus audited external decoder adapter
(`DecoderProviderRef`), and `LogicalErrorRate` benchmarking with binomial
confidence intervals, latency, and throughput.

## Stable Error Codes

| Constant | Code | Category | Meaning |
| --- | --- | --- | --- |
| `err_invalid_config` | `210701` | `invalid_input` | Invalid code distance (even or `< 3`), `.unset` family/decoder kind, or invalid `DecoderConfig` |
| `err_uninitialized` | `210702` | `invalid_input` | Operation on zero-valued or destroyed `CodeSpec` or `Decoder` |
| `err_unreviewed_provider` | `210703` | `conflict` | External `DecoderProviderRef` rejected because `caller_attests_review == false`, callback missing, or zero-syndrome check failed |
| `err_dimension_mismatch` | `210704` | `invalid_input` | Bitset, syndrome, or reference flip vector length disagrees with `CodeSpec` |
| `err_out_of_bounds` | `210705` | `invalid_input` | Check index or data-qubit index out of range |
| `err_limit_exceeded` | `210706` | `limit_exceeded` | Shot count exceeds `DecoderConfig.max_shots` or decoder iteration cap exceeded |
| `err_provider_failed` | `210707` | `unavailable` | External `DecoderProviderRef` returned an error or invalid correction |
| `err_incompatible_decoder` | `210708` | `conflict` | Built-in decoder kind does not match `CodeSpec.family` |
| `err_unsupported_sector` | `210709` | `unsupported` | Requested `ErrorSector` is not corrected by this `CodeSpec` (e.g. `.phase_flip_z` on bit-flip repetition) |
| `err_invalid_clock` | `210710` | `invalid_input` | Uninitialized `observe.ClockRef` or monotonic clock regression during `evaluate` |

## Public Types & Functions

- `pub fn is_safety_certified() bool` (always `false`)
- Enums (`.unset` first): `ErrorSector` (`.bit_flip_x`, `.phase_flip_z`), `CodeFamily` (`.repetition_bit_flip`, `.repetition_phase_flip`, `.steane_7_1_3`), `DecoderKind` (`.repetition_min_weight`, `.steane_lookup`, `.external_provider`), `DecodeStatus` (`.converged`, `.uncorrectable`, `.limit_exceeded`).
- `CodeSpec` (`new_repetition_code`, `new_repetition_phase_code`, `new_steane_code`, `is_valid`, `family`, `version`, `distance`, `num_data_qubits`, `num_checks`, `num_logical_qubits`, `validate`, `compute_syndrome`, `logical_parity`, `clone`, `destroy`).
- `DecodeReply` (`status`, `iterations`), `DecodeFn`, `DecoderProviderRef` (`self`, `name`, `version`, `caller_attests_review`, `decode_fn`, `validate() !`).
- `DecodeOutcome` (`status`, `correction_weight`, `logical_flip`, `iterations`, `is_valid`).
- `DecoderConfig` (`kind`, `sector`, `max_iterations`, `max_shots`, `confidence_level`, `ci_method`, `provider`, `validate() !`).
- `LogicalErrorRate` (`logical_errors`, `total_shots`, `rate`, `ci`, `timing_available`, `mean_latency_ns`, `throughput_shots_per_sec`, `is_valid`).
- `Decoder` (`new_decoder`, `is_valid`, `spec_family`, `spec_distance`, `sector`, `decode`, `evaluate`, `destroy`).

## Invariants & Boundaries

- **Explicit CSS error sectors:** Repetition $[[d, 1, d]]$ corrects its named
  sector only (`.bit_flip_x` or `.phase_flip_z`); Steane $[[7, 1, 3]]$ supports
  both `.bit_flip_x` and `.phase_flip_z` Hamming $[7, 4, 3]$ CSS sectors
  (covering all 21 weight-1 Pauli errors: 7 X + 7 Z + 7 Y = X+Z) under a
  code-capacity noise model.
- **External decoder isolation & verification:** `caller_attests_review` is an
  explicit caller attestation (not independent audit proof or sandbox isolation).
  `new_decoder` runs a zero-syndrome conformance smoke-check on external
  adapters (requiring both zero residual syndrome AND zero logical parity), and
  `Decoder.decode` invokes `DecodeFn` on an isolated scratch `BitSet`, verifies
  `status`, `iterations <= max_iterations`, and syndrome satisfaction
  `H * scratch == syndrome` on `.converged`, and commits `scratch` to `dst` ONLY
  on `.converged` (clearing `dst` and returning zero weight/no flip on
  `.uncorrectable`/`.limit_exceeded`, and leaving `dst` untouched on any error).
- **Non-transfer benchmarking & timing safety:** `Decoder.evaluate` borrows
  `syndromes` read-only (never retaining or destroying elements), counts
  `.uncorrectable` and `.limit_exceeded` as logical errors in `logical_errors /
  total_shots`, rejects monotonic clock regression with `err_invalid_clock`,
  and reports `timing_available = false, throughput_shots_per_sec = 0.0` when
  elapsed time is `0` ns (never `Inf`/`NaN`).
- Research and benchmarking library only (`is_safety_certified() == false`).
- Single owner; call `destroy()` idempotently under `-gc none`.
