# Module `quantum.estimate`

- **V6 Surface:** `quantum.estimate` (P2)
- **Import:** `import quantum.estimate`
- **Layer:** 1
- **Allowed runtime imports:** `quantum`, `base.errors`, `base.resources`, `math`
- **Error code range:** `210500..210599`

## Responsibility

Conditional fault-tolerant quantum resource estimation: extracts
`LogicalResources` from circuits, validates probabilistic `ErrorBudget`,
physical hardware `PhysicalModel` (strictly below QEC threshold), and
reproducible `Assumptions`, and produces interval `Estimate` reports with
explicit parameter sensitivity (`low <= nominal <= high`) rather than
unconditional hardware forecasts.

## Stable Error Codes

| Constant | Code | Category | Meaning |
| --- | --- | --- | --- |
| `err_invalid_config` | `210501` | `invalid_input` | Invalid `LogicalResources`, `PhysicalModel`, `Assumptions`, or `.unset` `QecScheme` |
| `err_uninitialized` | `210502` | `invalid_input` | Operation on zero-valued or destroyed `Assumptions`, `Estimate`, or `Circuit` |
| `err_invalid_budget` | `210503` | `invalid_input` | Non-positive, non-finite, or inconsistent `ErrorBudget` (`logical + t_states + rotations > total` or `total >= 1`) |
| `err_above_threshold` | `210504` | `conflict` | Physical error rate $p \ge p_{\text{th}}$ (no fault-tolerant exponential error suppression) |
| `err_non_finite_param` | `210505` | `invalid_input` | `NaN` or `+-Inf` physical or assumption parameter |
| `err_limit_exceeded` | `210506` | `limit_exceeded` | Required code distance exceeded ceiling (`max_code_distance`) or resource overflow |

## Public Types & Functions

- `pub fn is_hardware_forecast() bool` (always `false`)
- `pub const max_code_distance = 1001`
- Enum (`.unset` first): `QecScheme` (`.surface_code_planar`, `.floquet_honeycomb`).
- `LogicalResources` (`logical_qubits`, `t_count`, `clifford_count`, `rotation_count`, `measurement_count`, `t_depth`, `total_depth`, `validate() !`, `extract_logical_resources(c &quantum.Circuit) !LogicalResources`).
- `ErrorBudget` (`total`, `logical`, `t_states`, `rotations`, `validate() !`).
- `PhysicalModel` (`scheme`, `physical_error_rate`, `threshold_error_rate`, `cycle_time_ns`, `prefactor`, `magic_state_factory_qubits`, `magic_state_factory_cycles`, `validate() !`).
- `AssumptionsConfig` (`version`, `rotation_synthesis_factor`, `routing_overhead_factor`, `sensitivity_delta_rel`, `validate() !`), `Assumptions` (`new_assumptions`, `is_valid`, `version`, `rotation_synthesis_factor`, `routing_overhead_factor`, `sensitivity_delta_rel`, `validate`, `destroy`).
- `ResourceInterval` (`low`, `nominal`, `high`, `is_valid`).
- `Estimate` (`code_distance`, `logical_qubits`, `physical_qubits_per_logical`, `total_t_states`, `physical_qubits`, `runtime_ns`, `physical_qubit_cost`, `sensitivity_d_qubits_dp`, `assumptions_version`, `is_valid`, `destroy`).
- `estimate_resources(logical LogicalResources, budget ErrorBudget, model PhysicalModel, assumptions &Assumptions) !Estimate`
- `estimate_circuit(c &quantum.Circuit, budget ErrorBudget, model PhysicalModel, assumptions &Assumptions) !Estimate`

## Invariants & Boundaries

- **Fault-tolerant distance search:** enforces $0 < p < p_{\text{th}} < 1$ and
  finds the smallest odd $d \in [3, \text{max\_code\_distance}]$ satisfying
  $N_{\text{logical}} \cdot N_{\text{cycles}} \cdot d \cdot \text{prefactor} \cdot (p / p_{\text{th}})^{(d+1)/2} \le \text{budget.logical}$
  (where $N_{\text{cycles}} \cdot d$ is the total physical QEC round count; failing
  closed with `err_limit_exceeded` if no odd $d \le 1001$ suffices).
- **Toffoli (`CCX`) extraction:** `extract_logical_resources` accounts for each
  `CCX` gate as `7` T-gates + `8` Clifford gates (`t_depth` +4) matching the
  standard Clifford+T Toffoli decomposition in `quantum.compile`.
- **All three budget components enter the model:**
  - `budget.rotations`: each arbitrary rotation synthesizes
    $\lceil \text{rotation\_synthesis\_factor} \cdot \max(1.0, \log_2(N_{\text{rot}} / \text{budget.rotations})) \rceil$
    T-states (0 when `rotation_count == 0`).
  - `budget.t_states`: when `total_t_states > 0`, magic-state distillation rounds
    scale as $\max(1, \lceil \log_2(\text{total\_t\_states} / \text{budget.t\_states}) / 4 \rceil)$
    (0 factory qubits when `total_t_states == 0`).
  - `budget.logical`: sets the logical error ceiling driving code distance $d$.
  - Planar surface code uses $2 d^2$ physical qubits per logical; Floquet
    honeycomb uses $4 d^2$ physical qubits per logical (with $3d$ sub-rounds
    per logical cycle vs $d$ for planar surface code).
- **Non-inverting sensitivity intervals:** perturbed error rates are
  $p_{\text{low}} = p (1 - \delta)$ and
  $p_{\text{high}} = \text{if } p(1 + \delta) < p_{\text{th}} \{ p(1 + \delta) \} \text{ else } \{ p + 0.5 (p_{\text{th}} - p) \}$,
  guaranteeing strictly $0 < p_{\text{low}} < p < p_{\text{high}} < p_{\text{th}}$
  and finite `low <= nominal <= high`.
- Every `Estimate` tags its `physical_qubit_cost` as `resources.estimated_cost(...)`
  and records `assumptions_version`; never marketed as a physical hardware prediction.
- Single owner; call `destroy()` idempotently under `-gc none`.
