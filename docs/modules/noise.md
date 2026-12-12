# Module `quantum.noise`

- **V6 Surface:** `quantum.noise` (P2)
- **Import:** `import quantum.noise`
- **Layer:** 1
- **Allowed runtime imports:** `quantum`, `base.clock`, `base.errors`, `kernels`, `kernels.numeric`, `kernels.random`, `kernels.stats`, `math`
- **Error code range:** `210600..210699`

## Responsibility

CPTP 1-qubit quantum noise `Channel` definitions with mathematical completeness
verification ($\sum_k K_k^\dagger K_k = I$), timestamped & coherence-checked
hardware `Calibration` (`base.clock.Timestamp`, $T_2 \le 2 T_1$), composable
`NoiseModel`, binomial and moment `ConfidenceInterval` quantification
(`kernels.stats.Moments`), and readout-confusion / linear ZNE error mitigation.

## Stable Error Codes

| Constant | Code | Category | Meaning |
| --- | --- | --- | --- |
| `err_invalid_config` | `210601` | `invalid_input` | `.unset` channel/CI/mitigation enum, invalid tolerance (`<= 0` or `> max_cptp_tolerance`), or invalid config |
| `err_uninitialized` | `210602` | `invalid_input` | Operation on zero-valued or destroyed `Calibration` or `NoiseModel` |
| `err_non_cptp_channel` | `210603` | `invalid_input` | Kraus operators fail $\sum_k K_k^\dagger K_k = I$ within tolerance or probabilities out of $[0, 1]$ |
| `err_invalid_calibration` | `210604` | `invalid_input` | Invalid timestamp, empty provider ID, negative times, or physical coherence violation $T_2 > 2 T_1$ |
| `err_non_finite_param` | `210605` | `invalid_input` | `NaN` or `+-Inf` channel, calibration, or mitigation parameter |
| `err_invalid_samples` | `210606` | `invalid_input` | Zero trials, `successes > trials`, or confidence level outside $(0, 1)$ |
| `err_singular_mitigation` | `210607` | `conflict` | Ill-conditioned readout confusion matrix (`1 - p01 - p10 <= tol`) or coincident ZNE noise scales |
| `err_out_of_bounds` | `210608` | `invalid_input` | Kraus operator index out of range |

## Public Types & Functions

- Constant: `max_cptp_tolerance = 1e-3`.
- Enums (`.unset` first): `ChannelKind` (`.depolarizing`, `.bit_flip`, `.phase_flip`, `.bit_phase_flip`, `.amplitude_damping`, `.phase_damping`, `.pauli_1q`, `.kraus_1q`), `CiMethod` (`.wilson`, `.normal_wald`, `.clopper_pearson_approx`), `MitigationKind` (`.none`, `.readout_confusion_2x2`, `.zero_noise_linear`).
- `KrausOp` (`k00`, `k01`, `k10`, `k11 quantum.Complex`, `is_finite`).
- `Channel` (`depolarizing`, `bit_flip`, `phase_flip`, `bit_phase_flip`, `amplitude_damping`, `phase_damping`, `pauli_channel`, `from_kraus_1q`, `is_valid`, `kind`, `kraus_count`, `kraus_at`, `verify_cptp`).
- `CalibrationConfig` (`provider_id`, `calibrated_at`, `max_age_sec`, `t1_ns`, `t2_ns`, `single_qubit_error`, `two_qubit_error`, `readout_error`, `validate() !`), `Calibration` (`new_calibration`, `is_valid`, `provider_id`, `calibrated_at`, `max_age_sec`, `t1_ns`, `t2_ns`, `single_qubit_error`, `two_qubit_error`, `readout_error`, `is_fresh_at`, `clone`, `destroy`).
- `NoiseModel` (`new_noise_model`, `is_valid`, `set_single_qubit_channel`, `set_two_qubit_depolarizing`, `set_readout_error`, `set_calibration`, `has_single_qubit_channel`, `single_qubit_channel`, `two_qubit_depolarizing_p`, `readout_error_p`, `has_calibration`, `calibration_is_fresh_at`, `validate`, `destroy`).
- `ConfidenceInterval` (`method`, `confidence_level`, `samples`, `estimate`, `lower`, `upper`, `is_valid`), `proportion_ci`, `mean_ci`.
- `MitigationResult` (`kind`, `raw_estimate`, `mitigated_estimate`, `uncertainty_half_width`, `condition_factor`, `is_valid`), `mitigate_readout_1q`, `extrapolate_zne_linear`.

## Invariants & Boundaries

- **Depolarizing convention:** `depolarizing(p)` for $p \in [0, 1]$ implements
  the total Pauli-error probability map
  $\mathcal{E}(\rho) = (1 - p)\rho + \frac{p}{3}(X\rho X + Y\rho Y + Z\rho Z)$
  ($p = 0.75$ gives $I/2$; $p = 1.0$ maps $|0\rangle\langle 0|$ to $P(1) = 2/3$).
  Two-qubit depolarizing in `NoiseModel` applies the symmetric 15-Pauli map
  $(1 - p)\rho + \frac{p}{15}\sum_{P \neq II} P\rho P$ for $p \in [0, 1]$.
- Every `Channel` stores up to 4 inline `KrausOp` scalar fields (`k0..k3`) with
  0 heap allocations and passes Frobenius completeness verification
  $\|\sum_k K_k^\dagger K_k - I\|_F \le \text{tol}$ with `0 < tol <= max_cptp_tolerance`
  (preventing unphysical zero-Kraus acceptance under huge tolerances).
- `Calibration` enforces $T_1 > 0$, $T_2 > 0$, $T_2 \le 2 T_1$, valid
  `clock.Timestamp`, and explicit freshness windows via `is_fresh_at`.
- `mitigate_readout_1q` validates probabilities in $[0, 1]$, `raw_half_width >= 0`,
  `min_det > 0`, fails closed when `det = 1 - p01 - p10 <= min_det`, and returns
  an explicitly **unconstrained** linear mitigated estimate (not silently clipped
  to $[0, 1]$) with amplified uncertainty `raw_half_width / det`.
- `proportion_ci` guarantees $0 \le \text{lower} \le \hat{p} \le \text{upper} \le 1$;
  `normal_wald` has documented zero width at `0/n` and `n/n`, whereas `wilson`
  and `clopper_pearson_approx` remain strictly non-degenerate at boundaries.
- Single owner for `Calibration` and `NoiseModel`; call `destroy()` idempotently
  under `-gc none`.
