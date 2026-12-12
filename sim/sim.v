// Module sim implements the V6 `quantum.sim` surface: RAM-bounded classical
// StateVector (2^n) and DensityMatrix (4^n) simulation with explicit
// base.resources.Limit exponential budgets, CPTP noisy evolution, tensor/linalg
// interoperability, and explicit provider fallback policy.
module sim

import base.errors
import base.resources
import kernels.random
import quantum
import quantum.noise
import tensor

// Local stable error codes for quantum.sim (210200..210299).
pub const err_invalid_config = 210201
pub const err_uninitialized = 210202
pub const err_budget_exceeded = 210203
pub const err_fallback_required = 210204
pub const err_out_of_bounds = 210205
pub const err_dimension_mismatch = 210206
pub const err_buffer_too_small = 210207
pub const err_norm_violation = 210208
pub const err_overflow = 210209
pub const err_invalid_shots = 210210

// max_summary_cbits is the maximum classical register width representable in u64 bitstrings.
pub const max_summary_cbits = 64

// is_classical_simulation reports whether sim executes classically on host RAM.
// Always true: bounded classical simulation only.
pub fn is_classical_simulation() bool {
	return true
}

// SimMode selects statevector (2^n) or density-matrix (4^n) classical simulation.
// Zero value .unset fails closed.
pub enum SimMode {
	unset
	statevector
	density_matrix
}

// FallbackPolicy defines behavior when a circuit exceeds classical RAM budgets.
// Zero value .unset fails closed.
pub enum FallbackPolicy {
	unset
	fail_closed
	recommend_provider
}

// SimLimits defines explicit qubit, exponential RAM byte, shot, and norm tolerances.
// Zero value fails validate() closed.
pub struct SimLimits {
pub:
	max_statevector_qubits int
	max_density_qubits     int
	max_memory_bytes       resources.Limit
	max_shots              int
	norm_tolerance         f64
}

// validate verifies positive qubit/shot ceilings, explicit memory limit, and tolerance in (0, 0.1].
pub fn (l SimLimits) validate() ! {
	_ = l
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// BudgetCheck reports whether a circuit fits the configured classical simulation budget.
// Pure value type with zero heap allocations.
pub struct BudgetCheck {
pub:
	mode               SimMode
	fits_budget        bool
	required_bytes     u64
	recommend_provider bool
}

// SimulatorConfig bundles mode, limits, fallback policy, and seeded RNG algorithm.
// Zero value fails validate() closed.
pub struct SimulatorConfig {
pub:
	mode     SimMode
	limits   SimLimits
	fallback FallbackPolicy
	rng_algo random.Algorithm
}

// validate verifies all SimulatorConfig fields fail-closed.
pub fn (cfg SimulatorConfig) validate() ! {
	_ = cfg
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// StateVector stores 2^n complex amplitudes for pure-state classical simulation.
// Single owner; call destroy() idempotently under -gc none.
pub struct StateVector {
	n_qubits    int
	state_dim   int
	initialized bool
mut:
	amps []quantum.Complex
}

// new_state_vector allocates |0...0> for num_qubits after checking 2^n * 16 against limits.
pub fn new_state_vector(num_qubits int, limits SimLimits) !StateVector {
	_ = num_qubits
	_ = limits
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// is_valid reports whether sv is initialized and not destroyed.
pub fn (sv &StateVector) is_valid() bool {
	return sv.initialized && sv.state_dim > 0
}

// num_qubits returns the qubit count n.
pub fn (sv &StateVector) num_qubits() int {
	return sv.n_qubits
}

// dim returns the Hilbert-space dimension 2^n.
pub fn (sv &StateVector) dim() int {
	return sv.state_dim
}

// amplitude returns the complex amplitude at computational basis index 0 <= basis_index < dim().
pub fn (sv &StateVector) amplitude(basis_index int) !quantum.Complex {
	_ = sv
	_ = basis_index
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// probability returns Born probability |amplitude(basis_index)|^2.
pub fn (sv &StateVector) probability(basis_index int) !f64 {
	_ = sv
	_ = basis_index
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// probabilities_into writes all 2^n Born probabilities into caller dst atomically.
pub fn (sv &StateVector) probabilities_into(mut dst []f64) !int {
	_ = sv
	_ = dst
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// norm_sq computes sum_x |alpha_x|^2 using kernels.numeric.sum_compensated.
pub fn (sv &StateVector) norm_sq() !f64 {
	_ = sv
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// check_normalized verifies |norm_sq() - 1.0| <= tol and returns the residual.
pub fn (sv &StateVector) check_normalized(tol f64) !f64 {
	_ = sv
	_ = tol
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// expectation_z computes <psi|Z_qubit|psi> in [-1, 1].
pub fn (sv &StateVector) expectation_z(qubit int) !f64 {
	_ = sv
	_ = qubit
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// inner_product computes <sv|other> = sum_x conj(sv[x]) * other[x].
pub fn (sv &StateVector) inner_product(other &StateVector) !quantum.Complex {
	_ = sv
	_ = other
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// fidelity computes pure-state fidelity |<sv|other>|^2 in [0, 1].
pub fn (sv &StateVector) fidelity(other &StateVector) !f64 {
	_ = sv
	_ = other
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// apply_gate evolves sv by a single unitary Operation; rejects measurements/invalid ops atomically.
pub fn (mut sv StateVector) apply_gate(op quantum.Operation) ! {
	_ = sv
	_ = op
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// apply_circuit executes all unitary, reset, barrier, and projective measurement ops in c
// using seeded rng, returning classical bit outcomes (0 or 1).
pub fn (mut sv StateVector) apply_circuit(c &quantum.Circuit, mut rng random.Rng) ![]u8 {
	_ = sv
	_ = c
	_ = rng
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// to_tensor exports amplitudes into a [2^n, 2] row-major tensor.Tensor[f64] ([re, im]).
pub fn (sv &StateVector) to_tensor() !tensor.Tensor[f64] {
	_ = sv
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// tensor_l2_norm computes the Euclidean state norm via to_tensor() and linalg.vector_norm.
pub fn (sv &StateVector) tensor_l2_norm() !f64 {
	_ = sv
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy releases owned amplitude storage idempotently under -gc none.
pub fn (mut sv StateVector) destroy() {
	sv = StateVector{}
}

// DensityMatrix stores a 2^n x 2^n (4^n) Hermitian unit-trace density operator rho.
// Single owner; call destroy() idempotently under -gc none.
pub struct DensityMatrix {
	n_qubits    int
	state_dim   int
	initialized bool
mut:
	entries []quantum.Complex
}

// new_density_matrix allocates |0...0><0...0| after checking 4^n * 16 against limits.
pub fn new_density_matrix(num_qubits int, limits SimLimits) !DensityMatrix {
	_ = num_qubits
	_ = limits
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// is_valid reports whether dm is initialized and not destroyed.
pub fn (dm &DensityMatrix) is_valid() bool {
	return dm.initialized && dm.state_dim > 0
}

// num_qubits returns the qubit count n.
pub fn (dm &DensityMatrix) num_qubits() int {
	return dm.n_qubits
}

// dim returns the Hilbert-space dimension 2^n (matrix is dim x dim).
pub fn (dm &DensityMatrix) dim() int {
	return dm.state_dim
}

// entry returns matrix element rho[row, col].
pub fn (dm &DensityMatrix) entry(row int, col int) !quantum.Complex {
	_ = dm
	_ = row
	_ = col
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// probability returns diagonal probability Re(rho[basis_index, basis_index]).
pub fn (dm &DensityMatrix) probability(basis_index int) !f64 {
	_ = dm
	_ = basis_index
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// probabilities_into writes all 2^n diagonal probabilities into caller dst atomically.
pub fn (dm &DensityMatrix) probabilities_into(mut dst []f64) !int {
	_ = dm
	_ = dst
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// trace computes Tr(rho) = sum_i rho[i, i].
pub fn (dm &DensityMatrix) trace() !quantum.Complex {
	_ = dm
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// purity computes Tr(rho^2) in [1/2^n, 1].
pub fn (dm &DensityMatrix) purity() !f64 {
	_ = dm
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// is_hermitian reports whether |rho[i,j] - conj(rho[j,i])| <= tol for all i, j.
pub fn (dm &DensityMatrix) is_hermitian(tol f64) !bool {
	_ = dm
	_ = tol
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// apply_gate evolves rho -> U rho U^dag for a unitary gate Operation.
pub fn (mut dm DensityMatrix) apply_gate(op quantum.Operation) ! {
	_ = dm
	_ = op
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// apply_channel evolves rho -> sum_k K_k rho K_k^dag for a validated 1-qubit CPTP Channel.
pub fn (mut dm DensityMatrix) apply_channel(qubit int, ch noise.Channel) ! {
	_ = dm
	_ = qubit
	_ = ch
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// apply_circuit_noisy evolves dm through c applying model's gate noise channels.
pub fn (mut dm DensityMatrix) apply_circuit_noisy(c &quantum.Circuit, model &noise.NoiseModel) ! {
	_ = dm
	_ = c
	_ = model
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// to_tensor exports rho into a [2^n, 2^n, 2] row-major tensor.Tensor[f64] ([re, im]).
pub fn (dm &DensityMatrix) to_tensor() !tensor.Tensor[f64] {
	_ = dm
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy releases owned matrix storage idempotently under -gc none.
pub fn (mut dm DensityMatrix) destroy() {
	dm = DensityMatrix{}
}

// OutcomeCount pairs one measured classical bitstring with its observed shot count.
// Pure value type with zero heap allocations.
pub struct OutcomeCount {
pub:
	bitstring u64
	count     u64
}

// MeasurementSummary holds deterministic seeded Born-rule sampling counts.
// Single owner; call destroy() idempotently under -gc none.
pub struct MeasurementSummary {
	n_cbits     int
	n_shots     u64
	rng_seed    u64
	initialized bool
mut:
	outcomes []OutcomeCount
}

// is_valid reports whether ms is initialized and not destroyed.
pub fn (ms &MeasurementSummary) is_valid() bool {
	return ms.initialized && ms.n_shots > 0
}

// num_cbits returns the classical register bit width.
pub fn (ms &MeasurementSummary) num_cbits() int {
	return ms.n_cbits
}

// shots returns the total number of sampled shots.
pub fn (ms &MeasurementSummary) shots() u64 {
	return ms.n_shots
}

// seed returns the deterministic seed recorded for ms.
pub fn (ms &MeasurementSummary) seed() u64 {
	return ms.rng_seed
}

// unique_outcomes returns the number of distinct bitstrings observed.
pub fn (ms &MeasurementSummary) unique_outcomes() int {
	return ms.outcomes.len
}

// outcome_at returns the OutcomeCount at 0 <= index < unique_outcomes().
pub fn (ms &MeasurementSummary) outcome_at(index int) !OutcomeCount {
	_ = ms
	_ = index
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// count_of returns the shot count observed for bitstring (0 if absent).
pub fn (ms &MeasurementSummary) count_of(bitstring u64) u64 {
	_ = ms
	_ = bitstring
	return 0
}

// empirical_prob returns count_of(bitstring) / shots().
pub fn (ms &MeasurementSummary) empirical_prob(bitstring u64) f64 {
	_ = ms
	_ = bitstring
	return 0.0
}

// destroy releases owned outcome storage idempotently under -gc none.
pub fn (mut ms MeasurementSummary) destroy() {
	ms = MeasurementSummary{}
}

// Simulator executes circuits classically under explicit RAM budgets and fallback policy.
// Single owner; call destroy() idempotently under -gc none.
pub struct Simulator {
	cfg         SimulatorConfig
	initialized bool
}

// new_simulator validates cfg and constructs a classical Simulator.
pub fn new_simulator(cfg SimulatorConfig) !Simulator {
	_ = cfg
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// is_valid reports whether s is initialized and not destroyed.
pub fn (s &Simulator) is_valid() bool {
	return s.initialized
}

// check_budget evaluates whether circuit c fits s's classical memory and qubit limits.
pub fn (s &Simulator) check_budget(c &quantum.Circuit) !BudgetCheck {
	_ = s
	_ = c
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// sample runs c noiselessly for shots trials with deterministic seed, returning counts.
pub fn (s &Simulator) sample(c &quantum.Circuit, shots int, seed u64) !MeasurementSummary {
	_ = s
	_ = c
	_ = shots
	_ = seed
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// sample_noisy runs c under density-matrix noise model for shots trials with deterministic seed.
pub fn (s &Simulator) sample_noisy(c &quantum.Circuit, model &noise.NoiseModel, shots int, seed u64) !MeasurementSummary {
	_ = s
	_ = c
	_ = model
	_ = shots
	_ = seed
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy invalidates s idempotently under -gc none.
pub fn (mut s Simulator) destroy() {
	s = Simulator{}
}
