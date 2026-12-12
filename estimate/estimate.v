// Module estimate implements the V6 `quantum.estimate` surface: conditional
// fault-tolerant resource estimation with explicit error budgets, below-threshold
// physical models, reproducible assumptions, and sensitivity intervals.
module estimate

import base.errors
import base.resources
import math
import quantum

// Local stable error codes for quantum.estimate (210500..210599).
pub const err_invalid_config = 210501
pub const err_uninitialized = 210502
pub const err_invalid_budget = 210503
pub const err_above_threshold = 210504
pub const err_non_finite_param = 210505
pub const err_limit_exceeded = 210506

// max_code_distance caps surface/Floquet code distance searches to prevent runaway estimates.
pub const max_code_distance = 1001

// is_hardware_forecast reports whether estimates are unconditional hardware predictions.
// Always false: estimates are conditional on explicit assumptions and physical models.
pub fn is_hardware_forecast() bool {
	return false
}

// QecScheme selects the fault-tolerant error-correction architecture model.
// Zero value .unset fails closed.
pub enum QecScheme {
	unset
	surface_code_planar
	floquet_honeycomb
}

// LogicalResources summarizes logical gate counts, qubit width, and circuit depths.
// Zero value fails validate() closed.
pub struct LogicalResources {
pub:
	logical_qubits    int
	t_count           u64
	clifford_count    u64
	rotation_count    u64
	measurement_count u64
	t_depth           u64
	total_depth       u64
}

// validate ensures logical_qubits > 0 and total_depth >= t_depth.
pub fn (r LogicalResources) validate() ! {
	_ = r
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// extract_logical_resources counts logical qubits, T/Clifford/rotation/measurement ops,
// T-depth, and total depth from circuit c.
pub fn extract_logical_resources(c &quantum.Circuit) !LogicalResources {
	_ = c
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// ErrorBudget allocates total tolerable failure probability across logical, T-state,
// and rotation synthesis components. Zero value fails validate() closed.
pub struct ErrorBudget {
pub:
	total     f64
	logical   f64
	t_states  f64
	rotations f64
}

// validate checks finiteness, positivity, total < 1.0, and logical + t_states + rotations <= total.
pub fn (b ErrorBudget) validate() ! {
	_ = b
	return errors.new_literal(err_invalid_budget, .unsupported, 'not implemented')
}

// PhysicalModel specifies QEC scheme, physical error rate p < p_th, cycle time,
// and magic-state factory overheads. Zero value fails validate() closed.
pub struct PhysicalModel {
pub:
	scheme                     QecScheme
	physical_error_rate        f64
	threshold_error_rate       f64
	cycle_time_ns              u64
	prefactor                  f64
	magic_state_factory_qubits u64
	magic_state_factory_cycles u64
}

// validate verifies below-threshold physics (0 < physical_error_rate < threshold_error_rate < 1)
// and positive finite model parameters.
pub fn (m PhysicalModel) validate() ! {
	_ = m
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// AssumptionsConfig supplies versioned reproducible modeling factors and sensitivity delta.
// Zero value fails validate() closed.
pub struct AssumptionsConfig {
pub:
	version                   string
	rotation_synthesis_factor f64
	routing_overhead_factor   f64
	sensitivity_delta_rel     f64
}

// validate verifies non-empty version, positive synthesis/routing factors, and delta in (0, 0.5).
pub fn (c AssumptionsConfig) validate() ! {
	_ = c
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// Assumptions holds owned versioned modeling assumptions for reproducible resource estimation.
// Single owner; call destroy() idempotently under -gc none.
pub struct Assumptions {
	initialized bool
mut:
	ver        string
	rot_factor f64
	route_mult f64
	sens_delta f64
}

// new_assumptions validates cfg and clones its version label into an owned Assumptions value.
pub fn new_assumptions(cfg AssumptionsConfig) !Assumptions {
	_ = cfg
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// is_valid reports whether a is initialized and not destroyed.
pub fn (a &Assumptions) is_valid() bool {
	return a.initialized
}

// version returns a borrowed view of the assumptions schema/model version label.
pub fn (a &Assumptions) version() string {
	return a.ver
}

// rotation_synthesis_factor returns the T-gate multiplier per arbitrary rotation synthesis.
pub fn (a &Assumptions) rotation_synthesis_factor() f64 {
	return a.rot_factor
}

// routing_overhead_factor returns the lattice-surgery/routing qubit multiplier (>= 1.0).
pub fn (a &Assumptions) routing_overhead_factor() f64 {
	return a.route_mult
}

// sensitivity_delta_rel returns the relative error-rate perturbation used for interval bounds.
pub fn (a &Assumptions) sensitivity_delta_rel() f64 {
	return a.sens_delta
}

// validate checks that a is initialized and all parameters remain valid.
pub fn (a &Assumptions) validate() ! {
	_ = a
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy releases owned assumption strings idempotently under -gc none.
pub fn (mut a Assumptions) destroy() {
	a = Assumptions{}
}

// ResourceInterval reports an ordered conditional estimate interval (low <= nominal <= high).
// Pure value type with zero heap allocations.
pub struct ResourceInterval {
	ready bool
pub:
	low     f64
	nominal f64
	high    f64
}

// is_valid reports whether ri is initialized with finite low <= nominal <= high.
pub fn (ri ResourceInterval) is_valid() bool {
	return ri.ready && math.is_finite(ri.low) && math.is_finite(ri.nominal)
		&& math.is_finite(ri.high) && ri.low <= ri.nominal && ri.nominal <= ri.high
}

// Estimate owns the conditional fault-tolerant physical resource report and sensitivity.
// Single owner; call destroy() idempotently under -gc none.
pub struct Estimate {
	initialized bool
pub:
	code_distance               int
	logical_qubits              int
	physical_qubits_per_logical u64
	total_t_states              u64
	physical_qubits             ResourceInterval
	runtime_ns                  ResourceInterval
	physical_qubit_cost         resources.Cost
	sensitivity_d_qubits_dp     f64
mut:
	assump_ver string
}

// is_valid reports whether e is initialized and not destroyed.
pub fn (e &Estimate) is_valid() bool {
	return e.initialized && e.code_distance >= 3
}

// assumptions_version returns a borrowed view of the Assumptions version used to compute e.
pub fn (e &Estimate) assumptions_version() string {
	return e.assump_ver
}

// destroy releases owned estimate metadata idempotently under -gc none.
pub fn (mut e Estimate) destroy() {
	e = Estimate{}
}

// estimate_resources computes a conditional fault-tolerant Estimate from logical resources,
// error budget, below-threshold physical model, and versioned assumptions.
pub fn estimate_resources(logical LogicalResources, budget ErrorBudget, model PhysicalModel, assumptions &Assumptions) !Estimate {
	_ = logical
	_ = budget
	_ = model
	_ = assumptions
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// estimate_circuit extracts LogicalResources from c and runs estimate_resources.
pub fn estimate_circuit(c &quantum.Circuit, budget ErrorBudget, model PhysicalModel, assumptions &Assumptions) !Estimate {
	_ = c
	_ = budget
	_ = model
	_ = assumptions
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}
