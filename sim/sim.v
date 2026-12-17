// Module sim implements the V6 `quantum.sim` surface: RAM-bounded classical
// StateVector (2^n) and DensityMatrix (4^n) simulation with explicit
// base.resources.Limit exponential budgets, CPTP noisy evolution, tensor/linalg
// interoperability, and explicit provider fallback policy.
module sim

import base.errors
import base.resources
import kernels.numeric
import kernels.random
import linalg
import math
import memory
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
	if l.max_statevector_qubits < 1 || l.max_statevector_qubits > 28 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_statevector_qubits must be in 1..28')
	}
	if l.max_density_qubits < 1 || l.max_density_qubits > 14 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_density_qubits must be in 1..14')
	}
	l.max_memory_bytes.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid max_memory_bytes limit')
	}
	if l.max_memory_bytes.kind() == .finite && l.max_memory_bytes.value() == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'finite max_memory_bytes must be positive')
	}
	if l.max_shots <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_shots must be positive')
	}
	if !math.is_finite(l.norm_tolerance) || l.norm_tolerance <= 0.0 || l.norm_tolerance > 0.1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'norm_tolerance must be in (0, 0.1]')
	}
}

fn calc_statevector_bytes(n int) !u64 {
	if n < 1 {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'num_qubits must be >= 1')
	}
	if n >= 60 {
		return errors.new_literal(err_overflow, .invalid_input, 'statevector dimension overflows u64')
	}
	dim := u64(1) << u64(n)
	bytes := memory.checked_mul_u64(dim, u64(16)) or {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'statevector byte size overflows u64')
	}
	return bytes
}

fn calc_density_bytes(n int) !u64 {
	if n < 1 {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'num_qubits must be >= 1')
	}
	if n >= 30 {
		return errors.new_literal(err_overflow, .invalid_input, 'density matrix dimension overflows u64')
	}
	dim := u64(1) << u64(n)
	entries := memory.checked_mul_u64(dim, dim) or {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'density matrix entry count overflows u64')
	}
	bytes := memory.checked_mul_u64(entries, u64(16)) or {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'density matrix byte size overflows u64')
	}
	return bytes
}

fn check_statevector_budget(n int, limits SimLimits) !(u64, bool) {
	limits.validate()!
	if n < 1 {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'num_qubits must be >= 1')
	}
	if n >= 60 {
		return max_u64, false
	}
	bytes := calc_statevector_bytes(n)!
	dim := u64(1) << u64(n)
	fits := n <= limits.max_statevector_qubits
		&& (limits.max_memory_bytes.kind() != .finite || bytes <= limits.max_memory_bytes.value())
		&& dim <= u64(max_int)
		&& memory.check_array_metadata_cap(int(dim), u64(sizeof(quantum.Complex)))
	return bytes, fits
}

fn check_density_budget(n int, limits SimLimits) !(u64, bool) {
	limits.validate()!
	if n < 1 {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'num_qubits must be >= 1')
	}
	if n >= 30 {
		return max_u64, false
	}
	bytes := calc_density_bytes(n)!
	dim := u64(1) << u64(n)
	entries := dim * dim
	fits := n <= limits.max_density_qubits
		&& (limits.max_memory_bytes.kind() != .finite || bytes <= limits.max_memory_bytes.value())
		&& entries <= u64(max_int)
		&& memory.check_array_metadata_cap(int(entries), u64(sizeof(quantum.Complex)))
	return bytes, fits
}

fn map_quantum_error(err IError) IError {
	code := errors.code_of(err)
	errors.destroy_error(err)
	if code == quantum.err_out_of_bounds {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit or classical bit index out of bounds')
	}
	return errors.new_literal(err_invalid_config, .invalid_input, 'invalid quantum operation or circuit')
}

fn map_numeric_error(err IError) IError {
	errors.destroy_error(err)
	return errors.new_literal(err_norm_violation, .corrupt, 'non-finite value in numeric reduction')
}

fn map_tensor_error(err IError) IError {
	errors.destroy_error(err)
	return errors.new_literal(err_invalid_config, .invalid_input, 'tensor or linalg operation failed')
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

// SimulatorConfig bundles mode, limits, fallback policy, seeded RNG algorithm,
// and opt-in local gate fusion and terminal sampling policies.
// Zero value fails validate() closed.
pub struct SimulatorConfig {
pub:
	mode          SimMode
	limits        SimLimits
	fallback      FallbackPolicy
	rng_algo      random.Algorithm
	fusion_mode   FusionMode   = .disabled
	sample_method SampleMethod = .cdf_binary_v1
}

// validate verifies all SimulatorConfig fields fail-closed.
pub fn (cfg SimulatorConfig) validate() ! {
	if cfg.mode == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'simulator mode is unset')
	}
	if cfg.fallback == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'fallback policy is unset')
	}
	if cfg.rng_algo == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'rng algorithm is unset')
	}
	if cfg.fusion_mode == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'fusion mode is unset')
	}
	if cfg.sample_method == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'sample method is unset')
	}
	if cfg.mode == .density_matrix && cfg.fusion_mode != .disabled {
		return errors.new_literal(err_invalid_config, .invalid_input, 'gate fusion is unsupported in density_matrix mode')
	}
	cfg.limits.validate()!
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
	_, fits := check_statevector_budget(num_qubits, limits)!
	if num_qubits >= 60 {
		return errors.new_literal(err_overflow, .invalid_input, 'statevector dimension overflows u64')
	}
	if !fits {
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'statevector exceeds qubit or RAM budget')
	}
	dim := int(u64(1) << u64(num_qubits))
	if !memory.check_array_metadata_cap(dim, u64(sizeof(quantum.Complex))) {
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'statevector exceeds array capacity')
	}
	mut amps := []quantum.Complex{len: dim}
	amps.flags.set(.noslices)
	amps[0] = quantum.complex_one()
	return StateVector{
		n_qubits:    num_qubits
		state_dim:   dim
		initialized: true
		amps:        amps
	}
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
	if !sv.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized statevector')
	}
	if basis_index < 0 || basis_index >= sv.state_dim {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'basis index out of bounds')
	}
	return sv.amps[basis_index]
}

// probability returns Born probability |amplitude(basis_index)|^2.
pub fn (sv &StateVector) probability(basis_index int) !f64 {
	amp := sv.amplitude(basis_index)!
	return amp.norm_sq()
}

// probabilities_into writes all 2^n Born probabilities into caller dst atomically.
pub fn (sv &StateVector) probabilities_into(mut dst []f64) !int {
	if !sv.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized statevector')
	}
	if dst.len < sv.state_dim {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer smaller than statevector dimension')
	}
	for i in 0 .. sv.state_dim {
		dst[i] = sv.amps[i].norm_sq()
	}
	return sv.state_dim
}

// norm_sq computes sum_x |alpha_x|^2 using kernels.numeric.sum_compensated.
pub fn (sv &StateVector) norm_sq() !f64 {
	if !sv.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized statevector')
	}
	mut sq := []f64{len: sv.state_dim}
	sq.flags.set(.noslices)
	defer {
		unsafe {
			sq.free()
		}
	}
	for i in 0 .. sv.state_dim {
		sq[i] = sv.amps[i].norm_sq()
	}
	return numeric.sum_compensated(sq, .reject) or { return map_numeric_error(err) }
}

// check_normalized verifies |norm_sq() - 1.0| <= tol and returns the residual.
pub fn (sv &StateVector) check_normalized(tol f64) !f64 {
	if !sv.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized statevector')
	}
	if !math.is_finite(tol) || tol <= 0.0 || tol > 0.1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'tolerance must be in (0, 0.1]')
	}
	nsq := sv.norm_sq()!
	res := math.abs(nsq - 1.0)
	if !math.is_finite(res) || res > tol {
		return errors.new_literal(err_norm_violation, .corrupt, 'statevector norm outside tolerance')
	}
	return res
}

// expectation_z computes <psi|Z_qubit|psi> in [-1, 1].
pub fn (sv &StateVector) expectation_z(qubit int) !f64 {
	if !sv.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized statevector')
	}
	if qubit < 0 || qubit >= sv.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit index out of bounds')
	}
	mut terms := []f64{len: sv.state_dim}
	terms.flags.set(.noslices)
	defer {
		unsafe {
			terms.free()
		}
	}
	mask := 1 << u64(qubit)
	for i in 0 .. sv.state_dim {
		p := sv.amps[i].norm_sq()
		terms[i] = if (i & mask) == 0 { p } else { -p }
	}
	mut val := numeric.sum_compensated(terms, .reject) or { return map_numeric_error(err) }
	if val > 1.0 && val <= 1.0 + 1e-12 {
		val = 1.0
	} else if val < -1.0 && val >= -1.0 - 1e-12 {
		val = -1.0
	}
	return val
}

// inner_product computes <sv|other> = sum_x conj(sv[x]) * other[x].
pub fn (sv &StateVector) inner_product(other &StateVector) !quantum.Complex {
	if !sv.is_valid() || !other.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized statevector')
	}
	if sv.n_qubits != other.n_qubits || sv.state_dim != other.state_dim {
		return errors.new_literal(err_dimension_mismatch, .invalid_input, 'statevector dimension mismatch')
	}
	mut acc := quantum.complex_zero()
	for i in 0 .. sv.state_dim {
		acc = acc.add(sv.amps[i].conj().mul(other.amps[i]))
	}
	if !acc.is_finite() {
		return errors.new_literal(err_norm_violation, .corrupt, 'non-finite inner product')
	}
	return acc
}

// fidelity computes pure-state fidelity |<sv|other>|^2 in [0, 1].
pub fn (sv &StateVector) fidelity(other &StateVector) !f64 {
	ip := sv.inner_product(other)!
	return ip.norm_sq()
}

fn (mut sv StateVector) apply_1q_matrix(q0 int, u00 quantum.Complex, u01 quantum.Complex, u10 quantum.Complex, u11 quantum.Complex) {
	dim := sv.state_dim
	step := 1 << u64(q0)
	period := step << 1
	for base := 0; base < dim; base += period {
		for off := 0; off < step; off++ {
			i0 := base + off
			i1 := i0 + step
			a0 := sv.amps[i0]
			a1 := sv.amps[i1]
			sv.amps[i0] = u00.mul(a0).add(u01.mul(a1))
			sv.amps[i1] = u10.mul(a0).add(u11.mul(a1))
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_1q_z(q0 int) ! {
	if sv.n_qubits < 1 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid statevector qubit index')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	step := 1 << u64(q0)
	if step == 1 {
		for i := 1; i < dim; i += 2 {
			a := sv.amps[i]
			sv.amps[i] = quantum.Complex{
				re: -a.re
				im: -a.im
			}
		}
		return
	}
	period := step << 1
	for base := step; base < dim; base += period {
		end := base + step
		for i := base; i < end; i++ {
			a := sv.amps[i]
			sv.amps[i] = quantum.Complex{
				re: -a.re
				im: -a.im
			}
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_1q_s(q0 int) ! {
	if sv.n_qubits < 1 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid statevector qubit index')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	step := 1 << u64(q0)
	if step == 1 {
		for i := 1; i < dim; i += 2 {
			a := sv.amps[i]
			sv.amps[i] = quantum.Complex{
				re: -a.im
				im: a.re
			}
		}
		return
	}
	period := step << 1
	for base := step; base < dim; base += period {
		end := base + step
		for i := base; i < end; i++ {
			a := sv.amps[i]
			sv.amps[i] = quantum.Complex{
				re: -a.im
				im: a.re
			}
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_1q_sdg(q0 int) ! {
	if sv.n_qubits < 1 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid statevector qubit index')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	step := 1 << u64(q0)
	if step == 1 {
		for i := 1; i < dim; i += 2 {
			a := sv.amps[i]
			sv.amps[i] = quantum.Complex{
				re: a.im
				im: -a.re
			}
		}
		return
	}
	period := step << 1
	for base := step; base < dim; base += period {
		end := base + step
		for i := base; i < end; i++ {
			a := sv.amps[i]
			sv.amps[i] = quantum.Complex{
				re: a.im
				im: -a.re
			}
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_1q_phase(q0 int, lam f64) ! {
	if sv.n_qubits < 1 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid statevector qubit index')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	phase := quantum.Complex{
		re: math.cos(lam)
		im: math.sin(lam)
	}
	step := 1 << u64(q0)
	if step == 1 {
		for i := 1; i < dim; i += 2 {
			sv.amps[i] = phase.mul(sv.amps[i])
		}
		return
	}
	period := step << 1
	for base := step; base < dim; base += period {
		end := base + step
		for i := base; i < end; i++ {
			sv.amps[i] = phase.mul(sv.amps[i])
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_1q_rz(q0 int, theta f64) ! {
	if sv.n_qubits < 1 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid statevector qubit index')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	half := theta * 0.5
	c := math.cos(half)
	s := math.sin(half)
	p0 := quantum.Complex{
		re: c
		im: -s
	}
	p1 := quantum.Complex{
		re: c
		im: s
	}
	step := 1 << u64(q0)
	if step == 1 {
		for i := 0; i < dim; i += 2 {
			sv.amps[i] = p0.mul(sv.amps[i])
			sv.amps[i + 1] = p1.mul(sv.amps[i + 1])
		}
		return
	}
	period := step << 1
	for base := 0; base < dim; base += period {
		mid := base + step
		for i := base; i < mid; i++ {
			sv.amps[i] = p0.mul(sv.amps[i])
		}
		end := mid + step
		for i := mid; i < end; i++ {
			sv.amps[i] = p1.mul(sv.amps[i])
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_1q_x(q0 int) ! {
	if sv.n_qubits < 1 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid statevector qubit index')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	step := 1 << u64(q0)
	if step == 1 {
		for i0 := 0; i0 < dim; i0 += 2 {
			tmp := sv.amps[i0]
			sv.amps[i0] = sv.amps[i0 + 1]
			sv.amps[i0 + 1] = tmp
		}
		return
	}
	period := step << 1
	for base := 0; base < dim; base += period {
		end := base + step
		for i0 := base; i0 < end; i0++ {
			i1 := i0 + step
			tmp := sv.amps[i0]
			sv.amps[i0] = sv.amps[i1]
			sv.amps[i1] = tmp
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_1q_y(q0 int) ! {
	if sv.n_qubits < 1 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid statevector qubit index')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	step := 1 << u64(q0)
	if step == 1 {
		for i0 := 0; i0 < dim; i0 += 2 {
			a0 := sv.amps[i0]
			a1 := sv.amps[i0 + 1]
			sv.amps[i0] = quantum.Complex{
				re: a1.im
				im: -a1.re
			}
			sv.amps[i0 + 1] = quantum.Complex{
				re: -a0.im
				im: a0.re
			}
		}
		return
	}
	period := step << 1
	for base := 0; base < dim; base += period {
		end := base + step
		for i0 := base; i0 < end; i0++ {
			i1 := i0 + step
			a0 := sv.amps[i0]
			a1 := sv.amps[i1]
			sv.amps[i0] = quantum.Complex{
				re: a1.im
				im: -a1.re
			}
			sv.amps[i1] = quantum.Complex{
				re: -a0.im
				im: a0.re
			}
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_2q_cx(q0 int, q1 int) ! {
	if sv.n_qubits < 2 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits || q1 < 0
		|| q1 >= sv.n_qubits || q0 == q1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid two-qubit gate indices')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	lo := if q0 < q1 { q0 } else { q1 }
	hi := if q0 < q1 { q1 } else { q0 }
	lo_step := 1 << u64(lo)
	lo_period := lo_step << 1
	hi_step := 1 << u64(hi)
	hi_period := hi_step << 1
	t_step := 1 << u64(q1)
	hi_init := if q0 > q1 { hi_step } else { 0 }
	lo_init := if q0 < q1 { lo_step } else { 0 }
	if lo_step == 1 {
		for b_hi := hi_init; b_hi < dim; b_hi += hi_period {
			b_hi_end := b_hi + hi_step
			for i0 := b_hi + lo_init; i0 < b_hi_end; i0 += 2 {
				i1 := i0 + t_step
				tmp := sv.amps[i0]
				sv.amps[i0] = sv.amps[i1]
				sv.amps[i1] = tmp
			}
		}
		return
	}
	for b_hi := hi_init; b_hi < dim; b_hi += hi_period {
		b_hi_end := b_hi + hi_step
		for b_mid := b_hi + lo_init; b_mid < b_hi_end; b_mid += lo_period {
			end := b_mid + lo_step
			for i0 := b_mid; i0 < end; i0++ {
				i1 := i0 + t_step
				tmp := sv.amps[i0]
				sv.amps[i0] = sv.amps[i1]
				sv.amps[i1] = tmp
			}
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_2q_cy(q0 int, q1 int) ! {
	if sv.n_qubits < 2 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits || q1 < 0
		|| q1 >= sv.n_qubits || q0 == q1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid two-qubit gate indices')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	lo := if q0 < q1 { q0 } else { q1 }
	hi := if q0 < q1 { q1 } else { q0 }
	lo_step := 1 << u64(lo)
	lo_period := lo_step << 1
	hi_step := 1 << u64(hi)
	hi_period := hi_step << 1
	t_step := 1 << u64(q1)
	hi_init := if q0 > q1 { hi_step } else { 0 }
	lo_init := if q0 < q1 { lo_step } else { 0 }
	if lo_step == 1 {
		for b_hi := hi_init; b_hi < dim; b_hi += hi_period {
			b_hi_end := b_hi + hi_step
			for i0 := b_hi + lo_init; i0 < b_hi_end; i0 += 2 {
				i1 := i0 + t_step
				a0 := sv.amps[i0]
				a1 := sv.amps[i1]
				sv.amps[i0] = quantum.Complex{
					re: a1.im
					im: -a1.re
				}
				sv.amps[i1] = quantum.Complex{
					re: -a0.im
					im: a0.re
				}
			}
		}
		return
	}
	for b_hi := hi_init; b_hi < dim; b_hi += hi_period {
		b_hi_end := b_hi + hi_step
		for b_mid := b_hi + lo_init; b_mid < b_hi_end; b_mid += lo_period {
			end := b_mid + lo_step
			for i0 := b_mid; i0 < end; i0++ {
				i1 := i0 + t_step
				a0 := sv.amps[i0]
				a1 := sv.amps[i1]
				sv.amps[i0] = quantum.Complex{
					re: a1.im
					im: -a1.re
				}
				sv.amps[i1] = quantum.Complex{
					re: -a0.im
					im: a0.re
				}
			}
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_2q_cz(q0 int, q1 int) ! {
	if sv.n_qubits < 2 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits || q1 < 0
		|| q1 >= sv.n_qubits || q0 == q1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid two-qubit gate indices')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	lo := if q0 < q1 { q0 } else { q1 }
	hi := if q0 < q1 { q1 } else { q0 }
	lo_step := 1 << u64(lo)
	lo_period := lo_step << 1
	hi_step := 1 << u64(hi)
	hi_period := hi_step << 1
	if lo_step == 1 {
		for b_hi := hi_step; b_hi < dim; b_hi += hi_period {
			b_hi_end := b_hi + hi_step
			for i := b_hi + 1; i < b_hi_end; i += 2 {
				a := sv.amps[i]
				sv.amps[i] = quantum.Complex{
					re: -a.re
					im: -a.im
				}
			}
		}
		return
	}
	for b_hi := hi_step; b_hi < dim; b_hi += hi_period {
		b_hi_end := b_hi + hi_step
		for b_mid := b_hi + lo_step; b_mid < b_hi_end; b_mid += lo_period {
			end := b_mid + lo_step
			for i := b_mid; i < end; i++ {
				a := sv.amps[i]
				sv.amps[i] = quantum.Complex{
					re: -a.re
					im: -a.im
				}
			}
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_2q_swap(q0 int, q1 int) ! {
	if sv.n_qubits < 2 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits || q1 < 0
		|| q1 >= sv.n_qubits || q0 == q1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid two-qubit gate indices')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	lo := if q0 < q1 { q0 } else { q1 }
	hi := if q0 < q1 { q1 } else { q0 }
	lo_step := 1 << u64(lo)
	lo_period := lo_step << 1
	hi_step := 1 << u64(hi)
	hi_period := hi_step << 1
	delta := hi_step - lo_step
	if lo_step == 1 {
		for b_hi := 0; b_hi < dim; b_hi += hi_period {
			b_hi_end := b_hi + hi_step
			for i0 := b_hi + 1; i0 < b_hi_end; i0 += 2 {
				i1 := i0 + delta
				tmp := sv.amps[i0]
				sv.amps[i0] = sv.amps[i1]
				sv.amps[i1] = tmp
			}
		}
		return
	}
	for b_hi := 0; b_hi < dim; b_hi += hi_period {
		b_hi_end := b_hi + hi_step
		for b_mid := b_hi + lo_step; b_mid < b_hi_end; b_mid += lo_period {
			end := b_mid + lo_step
			for i0 := b_mid; i0 < end; i0++ {
				i1 := i0 + delta
				tmp := sv.amps[i0]
				sv.amps[i0] = sv.amps[i1]
				sv.amps[i1] = tmp
			}
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_3q_ccx(q0 int, q1 int, q2 int) ! {
	if sv.n_qubits < 3 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits || q1 < 0
		|| q1 >= sv.n_qubits || q2 < 0 || q2 >= sv.n_qubits || q0 == q1 || q0 == q2
		|| q1 == q2 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid three-qubit gate indices')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	mut b0 := q0
	mut b1 := q1
	mut b2 := q2
	if b0 > b1 {
		b0, b1 = b1, b0
	}
	if b1 > b2 {
		b1, b2 = b2, b1
	}
	if b0 > b1 {
		b0, b1 = b1, b0
	}
	s0 := 1 << u64(b0)
	p0 := s0 << 1
	s1 := 1 << u64(b1)
	p1 := s1 << 1
	s2 := 1 << u64(b2)
	p2 := s2 << 1
	t_step := 1 << u64(q2)
	init2 := if b2 == q2 { 0 } else { s2 }
	init1 := if b1 == q2 { 0 } else { s1 }
	init0 := if b0 == q2 { 0 } else { s0 }
	if s0 == 1 {
		for k2 := init2; k2 < dim; k2 += p2 {
			k2_end := k2 + s2
			for k1 := k2 + init1; k1 < k2_end; k1 += p1 {
				k1_end := k1 + s1
				for i0 := k1 + init0; i0 < k1_end; i0 += 2 {
					i1 := i0 + t_step
					tmp := sv.amps[i0]
					sv.amps[i0] = sv.amps[i1]
					sv.amps[i1] = tmp
				}
			}
		}
		return
	}
	for k2 := init2; k2 < dim; k2 += p2 {
		k2_end := k2 + s2
		for k1 := k2 + init1; k1 < k2_end; k1 += p1 {
			k1_end := k1 + s1
			for k0 := k1 + init0; k0 < k1_end; k0 += p0 {
				end := k0 + s0
				for i0 := k0; i0 < end; i0++ {
					i1 := i0 + t_step
					tmp := sv.amps[i0]
					sv.amps[i0] = sv.amps[i1]
					sv.amps[i1] = tmp
				}
			}
		}
	}
}

fn (mut sv StateVector) apply_unitary_unchecked(op quantum.Operation) ! {
	match op.kind {
		.id {
			return
		}
		.x {
			sv.apply_1q_x(op.q0)!
		}
		.y {
			sv.apply_1q_y(op.q0)!
		}
		.z {
			sv.apply_1q_z(op.q0)!
		}
		.s {
			sv.apply_1q_s(op.q0)!
		}
		.sdg {
			sv.apply_1q_sdg(op.q0)!
		}
		.t {
			sv.apply_1q_phase(op.q0, math.pi / 4.0)!
		}
		.tdg {
			sv.apply_1q_phase(op.q0, -math.pi / 4.0)!
		}
		.rz {
			if !math.is_finite(op.theta) {
				return errors.new_literal(err_invalid_config, .invalid_input, 'non-finite rotation angle')
			}
			sv.apply_1q_rz(op.q0, op.theta)!
		}
		.phase {
			if !math.is_finite(op.lam) {
				return errors.new_literal(err_invalid_config, .invalid_input, 'non-finite phase angle')
			}
			sv.apply_1q_phase(op.q0, op.lam)!
		}
		.h, .sx, .rx, .ry, .u3 {
			u00, u01, u10, u11 := quantum.single_qubit_matrix(op) or {
				return map_quantum_error(err)
			}
			sv.apply_1q_matrix(op.q0, u00, u01, u10, u11)
		}
		.cx {
			sv.apply_2q_cx(op.q0, op.q1)!
		}
		.cy {
			sv.apply_2q_cy(op.q0, op.q1)!
		}
		.cz {
			sv.apply_2q_cz(op.q0, op.q1)!
		}
		.swap {
			sv.apply_2q_swap(op.q0, op.q1)!
		}
		.ccx {
			sv.apply_3q_ccx(op.q0, op.q1, op.q2)!
		}
		else {
			return errors.new_literal(err_invalid_config, .invalid_input, 'unsupported unitary gate')
		}
	}
}

// apply_gate evolves sv by a single unitary Operation; rejects measurements/invalid ops atomically.
pub fn (mut sv StateVector) apply_gate(op quantum.Operation) ! {
	if !sv.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized statevector')
	}
	op.validate_for(sv.n_qubits, 0) or { return map_quantum_error(err) }
	if !op.kind.is_unitary() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'apply_gate requires a unitary operation')
	}
	sv.apply_unitary_unchecked(op)!
}

const min_normal_prob = 2.2250738585072014e-308
const diag_neg_tol = 1e-12

fn (mut sv StateVector) renormalize_branch_scaled(mask int, want_bit int) ! {
	mut max_out := 0.0
	for idx in 0 .. sv.state_dim {
		if (idx & mask) == want_bit {
			ar := math.abs(sv.amps[idx].re)
			ai := math.abs(sv.amps[idx].im)
			if ar > max_out {
				max_out = ar
			}
			if ai > max_out {
				max_out = ai
			}
		}
	}
	if !math.is_finite(max_out) || max_out <= 0.0 {
		return errors.new_literal(err_norm_violation, .corrupt, 'zero outcome probability during measurement')
	}
	mut out_sq := 0.0
	for idx in 0 .. sv.state_dim {
		if (idx & mask) == want_bit {
			re_s := sv.amps[idx].re / max_out
			im_s := sv.amps[idx].im / max_out
			out_sq += re_s * re_s + im_s * im_s
		}
	}
	inv_sqrt_s := 1.0 / math.sqrt(out_sq)
	if !math.is_finite(inv_sqrt_s) {
		return errors.new_literal(err_norm_violation, .corrupt, 'non-finite renormalization factor during measurement')
	}
	for idx in 0 .. sv.state_dim {
		if (idx & mask) == want_bit {
			sv.amps[idx] = quantum.Complex{
				re: (sv.amps[idx].re / max_out) * inv_sqrt_s
				im: (sv.amps[idx].im / max_out) * inv_sqrt_s
			}
		} else {
			sv.amps[idx] = quantum.complex_zero()
		}
	}
}

fn (mut sv StateVector) measure_z_scaled(qubit int, mut rng random.Rng) !int {
	mask := 1 << u64(qubit)
	mut max_abs := 0.0
	for idx in 0 .. sv.state_dim {
		a := sv.amps[idx]
		if !a.is_finite() {
			return errors.new_literal(err_norm_violation, .corrupt, 'non-finite amplitude during measurement')
		}
		ar := math.abs(a.re)
		ai := math.abs(a.im)
		if ar > max_abs {
			max_abs = ar
		}
		if ai > max_abs {
			max_abs = ai
		}
	}
	if !math.is_finite(max_abs) || max_abs <= 0.0 {
		return errors.new_literal(err_norm_violation, .corrupt, 'zero or non-finite state norm during measurement')
	}
	mut sp0 := 0.0
	mut sp1 := 0.0
	for idx in 0 .. sv.state_dim {
		re_s := sv.amps[idx].re / max_abs
		im_s := sv.amps[idx].im / max_abs
		p := re_s * re_s + im_s * im_s
		if (idx & mask) == 0 {
			sp0 += p
		} else {
			sp1 += p
		}
	}
	stotal := sp0 + sp1
	if !math.is_finite(stotal) || stotal <= 0.0 {
		return errors.new_literal(err_norm_violation, .corrupt, 'zero or non-finite state norm during measurement')
	}
	u := rng.next_f64_unit() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'rng failure during measurement')
	}
	outcome := if u < sp1 / stotal { 1 } else { 0 }
	want_bit := if outcome == 1 { mask } else { 0 }
	sv.renormalize_branch_scaled(mask, want_bit)!
	return outcome
}

fn (mut sv StateVector) measure_z(qubit int, mut rng random.Rng) !int {
	mask := 1 << u64(qubit)
	mut p0 := 0.0
	mut p1 := 0.0
	for idx in 0 .. sv.state_dim {
		p := sv.amps[idx].norm_sq()
		if (idx & mask) == 0 {
			p0 += p
		} else {
			p1 += p
		}
	}
	total := p0 + p1
	if !math.is_finite(total) || total < min_normal_prob {
		return sv.measure_z_scaled(qubit, mut rng)
	}
	u := rng.next_f64_unit() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'rng failure during measurement')
	}
	prob1 := p1 / total
	outcome := if u < prob1 { 1 } else { 0 }
	p_out := if outcome == 1 { p1 } else { p0 }
	if !math.is_finite(p_out) || p_out <= 0.0 {
		return errors.new_literal(err_norm_violation, .corrupt, 'zero outcome probability during measurement')
	}
	want_bit := if outcome == 1 { mask } else { 0 }
	if p_out < min_normal_prob {
		sv.renormalize_branch_scaled(mask, want_bit)!
		return outcome
	}
	inv_sqrt := 1.0 / math.sqrt(p_out)
	if !math.is_finite(inv_sqrt) {
		return errors.new_literal(err_norm_violation, .corrupt, 'non-finite renormalization factor during measurement')
	}
	for idx in 0 .. sv.state_dim {
		if (idx & mask) == want_bit {
			sv.amps[idx] = sv.amps[idx].scale(inv_sqrt)
		} else {
			sv.amps[idx] = quantum.complex_zero()
		}
	}
	return outcome
}

// apply_circuit executes all unitary, reset, barrier, and projective measurement ops in c
// using seeded rng, returning classical bit outcomes (0 or 1).
pub fn (mut sv StateVector) apply_circuit(c &quantum.Circuit, mut rng random.Rng) ![]u8 {
	if !sv.is_valid() || !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized statevector or circuit')
	}
	if !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rng')
	}
	c.validate() or { return map_quantum_error(err) }
	if c.num_qubits() != sv.n_qubits {
		return errors.new_literal(err_dimension_mismatch, .invalid_input, 'circuit qubit count does not match statevector')
	}
	n_ops := c.op_count()
	for i in 0 .. n_ops {
		op := c.op_at(i) or { return map_quantum_error(err) }
		op.validate_for(c.num_qubits(), c.num_cbits()) or { return map_quantum_error(err) }
	}
	mut cbits := []u8{len: c.num_cbits()}
	cbits.flags.set(.noslices)
	mut ok := false
	defer {
		if !ok {
			unsafe {
				cbits.free()
			}
		}
	}
	for i in 0 .. n_ops {
		op := c.op_at(i) or { return map_quantum_error(err) }
		if op.kind.is_unitary() {
			sv.apply_unitary_unchecked(op)!
		} else if op.kind == .barrier {
			continue
		} else if op.kind == .reset {
			bit := sv.measure_z(op.q0, mut rng)!
			if bit == 1 {
				sv.apply_unitary_unchecked(quantum.Operation{
					kind: .x
					q0:   op.q0
				})!
			}
		} else if op.kind == .measure {
			match op.basis {
				.z {
					cbits[op.cbit] = u8(sv.measure_z(op.q0, mut rng)!)
				}
				.x {
					sv.apply_unitary_unchecked(quantum.Operation{
						kind: .h
						q0:   op.q0
					})!
					cbits[op.cbit] = u8(sv.measure_z(op.q0, mut rng)!)
					sv.apply_unitary_unchecked(quantum.Operation{
						kind: .h
						q0:   op.q0
					})!
				}
				.y {
					sv.apply_unitary_unchecked(quantum.Operation{
						kind: .sdg
						q0:   op.q0
					})!
					sv.apply_unitary_unchecked(quantum.Operation{
						kind: .h
						q0:   op.q0
					})!
					cbits[op.cbit] = u8(sv.measure_z(op.q0, mut rng)!)
					sv.apply_unitary_unchecked(quantum.Operation{
						kind: .h
						q0:   op.q0
					})!
					sv.apply_unitary_unchecked(quantum.Operation{
						kind: .s
						q0:   op.q0
					})!
				}
				.unset {
					return errors.new_literal(err_invalid_config, .invalid_input, 'measurement basis is unset')
				}
			}
		}
	}
	ok = true
	return cbits
}

// to_tensor exports amplitudes into a [2^n, 2] row-major tensor.Tensor[f64] ([re, im]).
pub fn (sv &StateVector) to_tensor() !tensor.Tensor[f64] {
	if !sv.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized statevector')
	}
	mut flat := []f64{len: sv.state_dim * 2}
	flat.flags.set(.noslices)
	defer {
		unsafe {
			flat.free()
		}
	}
	for i in 0 .. sv.state_dim {
		flat[2 * i] = sv.amps[i].re
		flat[2 * i + 1] = sv.amps[i].im
	}
	shp := tensor.shape_2d(i64(sv.state_dim), 2) or { return map_tensor_error(err) }
	return tensor.from_slice[f64](flat, shp, .row_major) or { return map_tensor_error(err) }
}

// tensor_l2_norm computes the Euclidean state norm via to_tensor() and linalg.vector_norm.
pub fn (sv &StateVector) tensor_l2_norm() !f64 {
	mut t := sv.to_tensor()!
	defer {
		t.destroy()
	}
	v := t.as_view() or { return map_tensor_error(err) }
	s1 := tensor.shape_1d(i64(sv.state_dim * 2)) or { return map_tensor_error(err) }
	v1 := v.reshape_view(s1) or { return map_tensor_error(err) }
	return linalg.vector_norm(v1, .l2, .reject) or { return map_tensor_error(err) }
}

// destroy releases owned amplitude storage idempotently under -gc none.
pub fn (mut sv StateVector) destroy() {
	if sv.initialized {
		unsafe {
			sv.amps.free()
		}
	}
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
	_, fits := check_density_budget(num_qubits, limits)!
	if num_qubits >= 30 {
		return errors.new_literal(err_overflow, .invalid_input, 'density matrix dimension overflows u64')
	}
	if !fits {
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'density matrix exceeds qubit or RAM budget')
	}
	dim := int(u64(1) << u64(num_qubits))
	total := dim * dim
	if !memory.check_array_metadata_cap(total, u64(sizeof(quantum.Complex))) {
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'density matrix exceeds array capacity')
	}
	mut entries := []quantum.Complex{len: total}
	entries.flags.set(.noslices)
	entries[0] = quantum.complex_one()
	return DensityMatrix{
		n_qubits:    num_qubits
		state_dim:   dim
		initialized: true
		entries:     entries
	}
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
	if !dm.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized density matrix')
	}
	if row < 0 || row >= dm.state_dim || col < 0 || col >= dm.state_dim {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'density matrix index out of bounds')
	}
	return dm.entries[row * dm.state_dim + col]
}

// probability returns diagonal probability Re(rho[basis_index, basis_index]).
pub fn (dm &DensityMatrix) probability(basis_index int) !f64 {
	e := dm.entry(basis_index, basis_index)!
	return e.re
}

// probabilities_into writes all 2^n diagonal probabilities into caller dst atomically.
pub fn (dm &DensityMatrix) probabilities_into(mut dst []f64) !int {
	if !dm.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized density matrix')
	}
	if dst.len < dm.state_dim {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer smaller than density matrix dimension')
	}
	for i in 0 .. dm.state_dim {
		dst[i] = dm.entries[i * dm.state_dim + i].re
	}
	return dm.state_dim
}

// trace computes Tr(rho) = sum_i rho[i, i].
pub fn (dm &DensityMatrix) trace() !quantum.Complex {
	if !dm.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized density matrix')
	}
	mut re_vals := []f64{len: dm.state_dim}
	re_vals.flags.set(.noslices)
	defer {
		unsafe {
			re_vals.free()
		}
	}
	mut im_vals := []f64{len: dm.state_dim}
	im_vals.flags.set(.noslices)
	defer {
		unsafe {
			im_vals.free()
		}
	}
	for i in 0 .. dm.state_dim {
		e := dm.entries[i * dm.state_dim + i]
		re_vals[i] = e.re
		im_vals[i] = e.im
	}
	tr_re := numeric.sum_compensated(re_vals, .reject) or { return map_numeric_error(err) }
	tr_im := numeric.sum_compensated(im_vals, .reject) or { return map_numeric_error(err) }
	return quantum.Complex{
		re: tr_re
		im: tr_im
	}
}

// purity computes Tr(rho^2) in [1/2^n, 1].
pub fn (dm &DensityMatrix) purity() !f64 {
	if !dm.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized density matrix')
	}
	total := dm.state_dim * dm.state_dim
	mut sq := []f64{len: total}
	sq.flags.set(.noslices)
	defer {
		unsafe {
			sq.free()
		}
	}
	for i in 0 .. total {
		sq[i] = dm.entries[i].norm_sq()
	}
	return numeric.sum_compensated(sq, .reject) or { return map_numeric_error(err) }
}

// is_hermitian reports whether |rho[i,j] - conj(rho[j,i])| <= tol for all i, j.
pub fn (dm &DensityMatrix) is_hermitian(tol f64) !bool {
	if !dm.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized density matrix')
	}
	if !math.is_finite(tol) || tol <= 0.0 || tol > 0.1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'tolerance must be in (0, 0.1]')
	}
	for i in 0 .. dm.state_dim {
		for j in i .. dm.state_dim {
			a := dm.entries[i * dm.state_dim + j]
			b := dm.entries[j * dm.state_dim + i].conj()
			if !a.is_finite() || !b.is_finite() {
				return errors.new_literal(err_norm_violation, .corrupt, 'non-finite density matrix entry')
			}
			if a.sub(b).abs() > tol {
				return false
			}
		}
	}
	return true
}

fn (mut dm DensityMatrix) apply_1q_matrix(q0 int, u00 quantum.Complex, u01 quantum.Complex, u10 quantum.Complex, u11 quantum.Complex) {
	dim := dm.state_dim
	step := 1 << u64(q0)
	period := step << 1
	// Left multiply: U * rho
	for col in 0 .. dim {
		for base := 0; base < dim; base += period {
			for off := 0; off < step; off++ {
				r0 := base + off
				r1 := r0 + step
				idx0 := r0 * dim + col
				idx1 := r1 * dim + col
				a0 := dm.entries[idx0]
				a1 := dm.entries[idx1]
				dm.entries[idx0] = u00.mul(a0).add(u01.mul(a1))
				dm.entries[idx1] = u10.mul(a0).add(u11.mul(a1))
			}
		}
	}
	// Right multiply: (U * rho) * U^dag
	c00 := u00.conj()
	c01 := u01.conj()
	c10 := u10.conj()
	c11 := u11.conj()
	for row in 0 .. dim {
		row_off := row * dim
		for base := 0; base < dim; base += period {
			for off := 0; off < step; off++ {
				c0 := base + off
				c1 := c0 + step
				idx0 := row_off + c0
				idx1 := row_off + c1
				m0 := dm.entries[idx0]
				m1 := dm.entries[idx1]
				dm.entries[idx0] = m0.mul(c00).add(m1.mul(c01))
				dm.entries[idx1] = m0.mul(c10).add(m1.mul(c11))
			}
		}
	}
}

fn (mut dm DensityMatrix) apply_unitary_unchecked(op quantum.Operation) ! {
	dim := dm.state_dim
	match op.kind.arity() {
		1 {
			u00, u01, u10, u11 := quantum.single_qubit_matrix(op) or {
				return map_quantum_error(err)
			}
			dm.apply_1q_matrix(op.q0, u00, u01, u10, u11)
		}
		2 {
			match op.kind {
				.cx {
					cmask := 1 << u64(op.q0)
					tmask := 1 << u64(op.q1)
					for col in 0 .. dim {
						for r in 0 .. dim {
							if (r & cmask) != 0 && (r & tmask) == 0 {
								p := r | tmask
								i0 := r * dim + col
								i1 := p * dim + col
								tmp := dm.entries[i0]
								dm.entries[i0] = dm.entries[i1]
								dm.entries[i1] = tmp
							}
						}
					}
					for row in 0 .. dim {
						row_off := row * dim
						for c in 0 .. dim {
							if (c & cmask) != 0 && (c & tmask) == 0 {
								p := c | tmask
								i0 := row_off + c
								i1 := row_off + p
								tmp := dm.entries[i0]
								dm.entries[i0] = dm.entries[i1]
								dm.entries[i1] = tmp
							}
						}
					}
				}
				.cz {
					mask := (1 << u64(op.q0)) | (1 << u64(op.q1))
					for r in 0 .. dim {
						r_neg := (r & mask) == mask
						row_off := r * dim
						for c in 0 .. dim {
							c_neg := (c & mask) == mask
							if r_neg != c_neg {
								dm.entries[row_off + c] = dm.entries[row_off + c].scale(-1.0)
							}
						}
					}
				}
				.cy {
					cmask := 1 << u64(op.q0)
					tmask := 1 << u64(op.q1)
					// Left: Y * rho
					for col in 0 .. dim {
						for r in 0 .. dim {
							if (r & cmask) != 0 && (r & tmask) == 0 {
								p := r | tmask
								i0 := r * dim + col
								i1 := p * dim + col
								a0 := dm.entries[i0]
								a1 := dm.entries[i1]
								dm.entries[i0] = quantum.Complex{
									re: a1.im
									im: -a1.re
								}
								dm.entries[i1] = quantum.Complex{
									re: -a0.im
									im: a0.re
								}
							}
						}
					}
					// Right: (Y * rho) * Y^dag (note Y^dag = Y, row * Y = [i*m1, -i*m0])
					for row in 0 .. dim {
						row_off := row * dim
						for c in 0 .. dim {
							if (c & cmask) != 0 && (c & tmask) == 0 {
								p := c | tmask
								i0 := row_off + c
								i1 := row_off + p
								m0 := dm.entries[i0]
								m1 := dm.entries[i1]
								dm.entries[i0] = quantum.Complex{
									re: -m1.im
									im: m1.re
								}
								dm.entries[i1] = quantum.Complex{
									re: m0.im
									im: -m0.re
								}
							}
						}
					}
				}
				.swap {
					amask := 1 << u64(op.q0)
					bmask := 1 << u64(op.q1)
					for col in 0 .. dim {
						for r in 0 .. dim {
							if (r & amask) != 0 && (r & bmask) == 0 {
								p := (r ^ amask) | bmask
								i0 := r * dim + col
								i1 := p * dim + col
								tmp := dm.entries[i0]
								dm.entries[i0] = dm.entries[i1]
								dm.entries[i1] = tmp
							}
						}
					}
					for row in 0 .. dim {
						row_off := row * dim
						for c in 0 .. dim {
							if (c & amask) != 0 && (c & bmask) == 0 {
								p := (c ^ amask) | bmask
								i0 := row_off + c
								i1 := row_off + p
								tmp := dm.entries[i0]
								dm.entries[i0] = dm.entries[i1]
								dm.entries[i1] = tmp
							}
						}
					}
				}
				else {
					return errors.new_literal(err_invalid_config, .invalid_input, 'unsupported two-qubit gate')
				}
			}
		}
		3 {
			if op.kind != .ccx {
				return errors.new_literal(err_invalid_config, .invalid_input, 'unsupported three-qubit gate')
			}
			cmask := (1 << u64(op.q0)) | (1 << u64(op.q1))
			tmask := 1 << u64(op.q2)
			for col in 0 .. dim {
				for r in 0 .. dim {
					if (r & cmask) == cmask && (r & tmask) == 0 {
						p := r | tmask
						i0 := r * dim + col
						i1 := p * dim + col
						tmp := dm.entries[i0]
						dm.entries[i0] = dm.entries[i1]
						dm.entries[i1] = tmp
					}
				}
			}
			for row in 0 .. dim {
				row_off := row * dim
				for c in 0 .. dim {
					if (c & cmask) == cmask && (c & tmask) == 0 {
						p := c | tmask
						i0 := row_off + c
						i1 := row_off + p
						tmp := dm.entries[i0]
						dm.entries[i0] = dm.entries[i1]
						dm.entries[i1] = tmp
					}
				}
			}
		}
		else {
			return errors.new_literal(err_invalid_config, .invalid_input, 'unsupported gate arity')
		}
	}
}

// apply_gate evolves rho -> U rho U^dag for a unitary gate Operation.
pub fn (mut dm DensityMatrix) apply_gate(op quantum.Operation) ! {
	if !dm.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized density matrix')
	}
	op.validate_for(dm.n_qubits, 0) or { return map_quantum_error(err) }
	if !op.kind.is_unitary() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'apply_gate requires a unitary operation')
	}
	dm.apply_unitary_unchecked(op)!
}

// apply_channel evolves rho -> sum_k K_k rho K_k^dag for a validated 1-qubit CPTP Channel.
pub fn (mut dm DensityMatrix) apply_channel(qubit int, ch noise.Channel) ! {
	if !dm.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized density matrix')
	}
	if qubit < 0 || qubit >= dm.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit index out of bounds')
	}
	if !ch.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'uninitialized noise channel')
	}
	_ = ch.verify_cptp(noise.max_cptp_tolerance) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'noise channel failed CPTP check')
	}
	dim := dm.state_dim
	total := dim * dim
	mut acc := []quantum.Complex{len: total}
	acc.flags.set(.noslices)
	mut swapped := false
	defer {
		if !swapped {
			unsafe {
				acc.free()
			}
		}
	}
	step := 1 << u64(qubit)
	period := step << 1
	k_count := ch.kraus_count()
	for ki in 0 .. k_count {
		k := ch.kraus_at(ki) or {
			errors.destroy_error(err)
			return errors.new_literal(err_invalid_config, .invalid_input, 'invalid kraus index')
		}
		ck00 := k.k00.conj()
		ck01 := k.k01.conj()
		ck10 := k.k10.conj()
		ck11 := k.k11.conj()
		for rbase := 0; rbase < dim; rbase += period {
			for roff := 0; roff < step; roff++ {
				r0 := rbase + roff
				r1 := r0 + step
				r0_off := r0 * dim
				r1_off := r1 * dim
				for cbase := 0; cbase < dim; cbase += period {
					for coff := 0; coff < step; coff++ {
						c0 := cbase + coff
						c1 := c0 + step
						rho00 := dm.entries[r0_off + c0]
						rho01 := dm.entries[r0_off + c1]
						rho10 := dm.entries[r1_off + c0]
						rho11 := dm.entries[r1_off + c1]

						t00 := k.k00.mul(rho00).add(k.k01.mul(rho10))
						t01 := k.k00.mul(rho01).add(k.k01.mul(rho11))
						t10 := k.k10.mul(rho00).add(k.k11.mul(rho10))
						t11 := k.k10.mul(rho01).add(k.k11.mul(rho11))

						o00 := t00.mul(ck00).add(t01.mul(ck01))
						o01 := t00.mul(ck10).add(t01.mul(ck11))
						o10 := t10.mul(ck00).add(t11.mul(ck01))
						o11 := t10.mul(ck10).add(t11.mul(ck11))

						acc[r0_off + c0] = acc[r0_off + c0].add(o00)
						acc[r0_off + c1] = acc[r0_off + c1].add(o01)
						acc[r1_off + c0] = acc[r1_off + c0].add(o10)
						acc[r1_off + c1] = acc[r1_off + c1].add(o11)
					}
				}
			}
		}
	}
	unsafe {
		dm.entries.free()
	}
	dm.entries = acc
	swapped = true
}

fn (mut dm DensityMatrix) apply_2q_depolarizing(q0 int, q1 int, p f64) {
	if p <= 0.0 {
		return
	}
	dim := dm.state_dim
	m0 := 1 << u64(q0)
	m1 := 1 << u64(q1)
	keep := 1.0 - (16.0 * p) / 15.0
	mix := (4.0 * p) / 15.0
	for r_rest in 0 .. dim {
		if (r_rest & m0) != 0 || (r_rest & m1) != 0 {
			continue
		}
		for c_rest in 0 .. dim {
			if (c_rest & m0) != 0 || (c_rest & m1) != 0 {
				continue
			}
			r00 := r_rest
			r01 := r_rest | m0
			r10 := r_rest | m1
			r11 := r_rest | m0 | m1
			c00 := c_rest
			c01 := c_rest | m0
			c10 := c_rest | m1
			c11 := c_rest | m0 | m1

			tr := dm.entries[r00 * dim + c00].add(dm.entries[r01 * dim + c01]).add(dm.entries[r10 * dim + c10]).add(dm.entries[r11 * dim + c11]).scale(mix)
			for i in 0 .. 4 {
				ri_idx := match i {
					0 { r00 }
					1 { r01 }
					2 { r10 }
					else { r11 }
				}
				ri := ri_idx * dim
				for j in 0 .. 4 {
					cj_idx := match j {
						0 { c00 }
						1 { c01 }
						2 { c10 }
						else { c11 }
					}
					idx := ri + cj_idx
					scaled := dm.entries[idx].scale(keep)
					dm.entries[idx] = if i == j { scaled.add(tr) } else { scaled }
				}
			}
		}
	}
}

fn (mut dm DensityMatrix) dephase_z(qubit int) {
	dim := dm.state_dim
	mask := 1 << u64(qubit)
	for r in 0 .. dim {
		rbit := r & mask
		row_off := r * dim
		for c in 0 .. dim {
			if (c & mask) != rbit {
				dm.entries[row_off + c] = quantum.complex_zero()
			}
		}
	}
}

fn (mut dm DensityMatrix) reset_qubit(qubit int) {
	dim := dm.state_dim
	mask := 1 << u64(qubit)
	z := quantum.complex_zero()
	for r0 in 0 .. dim {
		if (r0 & mask) != 0 {
			continue
		}
		r1 := r0 | mask
		r0_off := r0 * dim
		r1_off := r1 * dim
		for c0 in 0 .. dim {
			if (c0 & mask) != 0 {
				continue
			}
			c1 := c0 | mask
			dm.entries[r0_off + c0] = dm.entries[r0_off + c0].add(dm.entries[r1_off + c1])
			dm.entries[r0_off + c1] = z
			dm.entries[r1_off + c0] = z
			dm.entries[r1_off + c1] = z
		}
	}
}

fn (mut dm DensityMatrix) measure_z_projective(qubit int, mut rng random.Rng) !int {
	dim := dm.state_dim
	mask := 1 << u64(qubit)
	mut p0 := 0.0
	mut p1 := 0.0
	mut min_diag := 0.0
	for idx in 0 .. dim {
		e := dm.entries[idx * dim + idx]
		if !e.is_finite() {
			return errors.new_literal(err_norm_violation, .corrupt, 'non-finite diagonal entry during density measurement')
		}
		if e.re < min_diag {
			min_diag = e.re
		}
		p := if e.re < 0.0 { 0.0 } else { e.re }
		if (idx & mask) == 0 {
			p0 += p
		} else {
			p1 += p
		}
	}
	total := p0 + p1
	if !math.is_finite(total) || total <= 0.0 {
		return errors.new_literal(err_norm_violation, .corrupt, 'zero or non-finite trace during density measurement')
	}
	if min_diag < -diag_neg_tol * total {
		return errors.new_literal(err_norm_violation, .corrupt, 'negative diagonal probability during density measurement')
	}
	u := rng.next_f64_unit() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'rng failure during measurement')
	}
	prob1 := p1 / total
	outcome := if u < prob1 { 1 } else { 0 }
	p_out := if outcome == 1 { p1 } else { p0 }
	if !math.is_finite(p_out) || p_out <= 0.0 {
		return errors.new_literal(err_norm_violation, .corrupt, 'zero outcome probability during measurement')
	}
	inv_p := 1.0 / p_out
	if !math.is_finite(inv_p) {
		return errors.new_literal(err_norm_violation, .corrupt, 'non-finite renormalization factor during density measurement')
	}
	want_bit := if outcome == 1 { mask } else { 0 }
	for r in 0 .. dim {
		if (r & mask) != want_bit {
			continue
		}
		row_off := r * dim
		diag_re := dm.entries[row_off + r].re
		if diag_re < -diag_neg_tol * p_out {
			return errors.new_literal(err_norm_violation, .corrupt, 'negative retained diagonal probability during density measurement')
		}
		for c in 0 .. dim {
			if (c & mask) == want_bit {
				entry := dm.entries[row_off + c]
				if !entry.is_finite() || !entry.scale(inv_p).is_finite() {
					return errors.new_literal(err_norm_violation, .corrupt, 'non-finite renormalized entry during density measurement')
				}
			}
		}
	}
	z := quantum.complex_zero()
	for r in 0 .. dim {
		row_off := r * dim
		r_keep := (r & mask) == want_bit
		for c in 0 .. dim {
			if r_keep && (c & mask) == want_bit {
				mut scaled := dm.entries[row_off + c].scale(inv_p)
				if r == c && scaled.re < 0.0 {
					scaled = quantum.Complex{
						re: 0.0
						im: scaled.im
					}
				}
				dm.entries[row_off + c] = scaled
			} else {
				dm.entries[row_off + c] = z
			}
		}
	}
	return outcome
}

// apply_circuit_noisy evolves dm through c applying model's gate noise channels.
pub fn (mut dm DensityMatrix) apply_circuit_noisy(c &quantum.Circuit, model &noise.NoiseModel) ! {
	if !dm.is_valid() || !c.is_valid() || !model.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized density matrix, circuit, or noise model')
	}
	model.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid noise model')
	}
	c.validate() or { return map_quantum_error(err) }
	if c.num_qubits() != dm.n_qubits {
		return errors.new_literal(err_dimension_mismatch, .invalid_input, 'circuit qubit count does not match density matrix')
	}
	n_ops := c.op_count()
	for i in 0 .. n_ops {
		op := c.op_at(i) or { return map_quantum_error(err) }
		op.validate_for(c.num_qubits(), c.num_cbits()) or { return map_quantum_error(err) }
	}
	has_1q := model.has_single_qubit_channel()
	ch_1q := if has_1q {
		model.single_qubit_channel() or {
			errors.destroy_error(err)
			return errors.new_literal(err_invalid_config, .invalid_input, 'invalid 1q noise channel')
		}
	} else {
		noise.Channel{}
	}
	p2q := model.two_qubit_depolarizing_p()
	for i in 0 .. n_ops {
		op := c.op_at(i) or { return map_quantum_error(err) }
		if op.kind.is_unitary() {
			dm.apply_unitary_unchecked(op)!
			arity := op.kind.arity()
			if arity == 1 && has_1q {
				dm.apply_channel(op.q0, ch_1q)!
			} else if arity == 2 && p2q > 0.0 {
				dm.apply_2q_depolarizing(op.q0, op.q1, p2q)
			}
		} else if op.kind == .barrier {
			continue
		} else if op.kind == .reset {
			dm.reset_qubit(op.q0)
		} else if op.kind == .measure {
			match op.basis {
				.z {
					dm.dephase_z(op.q0)
				}
				.x {
					dm.apply_unitary_unchecked(quantum.Operation{
						kind: .h
						q0:   op.q0
					})!
					dm.dephase_z(op.q0)
					dm.apply_unitary_unchecked(quantum.Operation{
						kind: .h
						q0:   op.q0
					})!
				}
				.y {
					dm.apply_unitary_unchecked(quantum.Operation{
						kind: .sdg
						q0:   op.q0
					})!
					dm.apply_unitary_unchecked(quantum.Operation{
						kind: .h
						q0:   op.q0
					})!
					dm.dephase_z(op.q0)
					dm.apply_unitary_unchecked(quantum.Operation{
						kind: .h
						q0:   op.q0
					})!
					dm.apply_unitary_unchecked(quantum.Operation{
						kind: .s
						q0:   op.q0
					})!
				}
				.unset {
					return errors.new_literal(err_invalid_config, .invalid_input, 'measurement basis is unset')
				}
			}
		}
	}
}

// to_tensor exports rho into a [2^n, 2^n, 2] row-major tensor.Tensor[f64] ([re, im]).
pub fn (dm &DensityMatrix) to_tensor() !tensor.Tensor[f64] {
	if !dm.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized density matrix')
	}
	total_elems := dm.state_dim * dm.state_dim
	mut flat := []f64{len: total_elems * 2}
	flat.flags.set(.noslices)
	defer {
		unsafe {
			flat.free()
		}
	}
	for i in 0 .. total_elems {
		flat[2 * i] = dm.entries[i].re
		flat[2 * i + 1] = dm.entries[i].im
	}
	shp := tensor.shape_3d(i64(dm.state_dim), i64(dm.state_dim), 2) or {
		return map_tensor_error(err)
	}
	return tensor.from_slice[f64](flat, shp, .row_major) or { return map_tensor_error(err) }
}

// destroy releases owned matrix storage idempotently under -gc none.
pub fn (mut dm DensityMatrix) destroy() {
	if dm.initialized {
		unsafe {
			dm.entries.free()
		}
	}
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
	if !ms.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized measurement summary')
	}
	if index < 0 || index >= ms.outcomes.len {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'outcome index out of bounds')
	}
	return ms.outcomes[index]
}

// count_of returns the shot count observed for bitstring (0 if absent).
pub fn (ms &MeasurementSummary) count_of(bitstring u64) u64 {
	if !ms.is_valid() {
		return 0
	}
	mut lo := 0
	mut hi := ms.outcomes.len - 1
	for lo <= hi {
		mid := lo + (hi - lo) / 2
		v := ms.outcomes[mid].bitstring
		if v == bitstring {
			return ms.outcomes[mid].count
		}
		if v < bitstring {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return 0
}

// empirical_prob returns count_of(bitstring) / shots().
pub fn (ms &MeasurementSummary) empirical_prob(bitstring u64) f64 {
	if !ms.is_valid() || ms.n_shots == 0 {
		return 0.0
	}
	return f64(ms.count_of(bitstring)) / f64(ms.n_shots)
}

// destroy releases owned outcome storage idempotently under -gc none.
pub fn (mut ms MeasurementSummary) destroy() {
	if ms.initialized {
		unsafe {
			ms.outcomes.free()
		}
	}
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
	cfg.validate()!
	return Simulator{
		cfg:         cfg
		initialized: true
	}
}

// is_valid reports whether s is initialized and not destroyed.
pub fn (s &Simulator) is_valid() bool {
	return s.initialized
}

// check_budget evaluates whether circuit c fits s's classical memory and qubit limits.
pub fn (s &Simulator) check_budget(c &quantum.Circuit) !BudgetCheck {
	if !s.is_valid() || !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized simulator or circuit')
	}
	c.validate() or { return map_quantum_error(err) }
	n := c.num_qubits()
	if s.cfg.mode == .statevector {
		bytes, fits := check_statevector_budget(n, s.cfg.limits)!
		return BudgetCheck{
			mode:               .statevector
			fits_budget:        fits
			required_bytes:     bytes
			recommend_provider: !fits && s.cfg.fallback == .recommend_provider
		}
	}
	bytes, fits := check_density_budget(n, s.cfg.limits)!
	return BudgetCheck{
		mode:               .density_matrix
		fits_budget:        fits
		required_bytes:     bytes
		recommend_provider: !fits && s.cfg.fallback == .recommend_provider
	}
}

fn is_terminal_z_only_int(c &quantum.Circuit) !int {
	mut seen_measure := false
	n_ops := c.op_count()
	for i in 0 .. n_ops {
		op := c.op_at(i) or { return map_quantum_error(err) }
		op.validate_for(c.num_qubits(), c.num_cbits()) or { return map_quantum_error(err) }
		if op.kind == .reset {
			return 0
		}
		if op.kind == .measure {
			if op.basis != .z {
				return 0
			}
			seen_measure = true
		} else if op.kind.is_unitary() && seen_measure {
			return 0
		}
	}
	return 1
}

fn (dm &DensityMatrix) check_hermitian_int(tol f64) !int {
	if !dm.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized density matrix')
	}
	if !math.is_finite(tol) || tol <= 0.0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'tolerance must be positive finite')
	}
	dim := dm.state_dim
	for r in 0 .. dim {
		for c in r .. dim {
			a := dm.entries[r * dim + c]
			b := dm.entries[c * dim + r].conj()
			if !a.is_finite() || !b.is_finite() || a.sub(b).abs() > tol {
				return 0
			}
		}
	}
	return 1
}

fn sample_cdf_index(cdf []f64, total f64, mut rng random.Rng) !int {
	u := rng.next_f64_unit() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'rng failure during sampling')
	}
	target := u * total
	mut lo := 0
	mut hi := cdf.len - 1
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if cdf[mid] <= target {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// max_summary_unique_outcomes caps distinct bitstrings in MeasurementSummary safely
// below V map metadata representability limits.
const max_summary_unique_outcomes = 1 << 24

fn check_summary_cardinality(distinct int) ! {
	if distinct < 0 || distinct > max_summary_unique_outcomes
		|| (distinct > 0 && !memory.check_array_metadata_cap(distinct, u64(sizeof(OutcomeCount)))) {
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'distinct measurement outcomes exceed representable summary limit')
	}
}

fn record_outcome_count(mut counts_map map[u64]u64, bs u64) ! {
	if counts_map.len >= max_summary_unique_outcomes {
		prev := counts_map[bs]
		if prev == 0 {
			return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'distinct measurement outcomes exceed representable summary limit')
		}
		counts_map[bs] = prev + 1
		return
	}
	counts_map[bs] = counts_map[bs] + 1
}

fn sift_down_outcomes(mut outcomes []OutcomeCount, start int, end int) {
	mut root := start
	for {
		child := root * 2 + 1
		if child > end {
			break
		}
		mut swap_idx := root
		if outcomes[swap_idx].bitstring < outcomes[child].bitstring {
			swap_idx = child
		}
		if child + 1 <= end && outcomes[swap_idx].bitstring < outcomes[child + 1].bitstring {
			swap_idx = child + 1
		}
		if swap_idx == root {
			break
		}
		tmp := outcomes[root]
		outcomes[root] = outcomes[swap_idx]
		outcomes[swap_idx] = tmp
		root = swap_idx
	}
}

fn build_measurement_summary(n_cbits int, shots int, seed u64, counts_map map[u64]u64) MeasurementSummary {
	mut outcomes := []OutcomeCount{cap: counts_map.len}
	outcomes.flags.set(.noslices)
	for bs, cnt in counts_map {
		outcomes << OutcomeCount{
			bitstring: bs
			count:     cnt
		}
	}
	// In-place O(U log U) heapsort by bitstring ascending (zero heap allocations).
	n := outcomes.len
	if n > 1 {
		for start := (n - 2) / 2; start >= 0; start-- {
			sift_down_outcomes(mut outcomes, start, n - 1)
		}
		for end := n - 1; end > 0; end-- {
			tmp := outcomes[end]
			outcomes[end] = outcomes[0]
			outcomes[0] = tmp
			sift_down_outcomes(mut outcomes, 0, end - 1)
		}
	}
	return MeasurementSummary{
		n_cbits:     n_cbits
		n_shots:     u64(shots)
		rng_seed:    seed
		initialized: true
		outcomes:    outcomes
	}
}

// sample runs c noiselessly for shots trials with deterministic seed, returning counts.
pub fn (s &Simulator) sample(c &quantum.Circuit, shots int, seed u64) !MeasurementSummary {
	if !s.is_valid() || !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized simulator or circuit')
	}
	c.validate() or { return map_quantum_error(err) }
	if shots <= 0 || shots > s.cfg.limits.max_shots {
		return errors.new_literal(err_invalid_shots, .invalid_input, 'shots must be in 1..max_shots')
	}
	if c.num_cbits() > max_summary_cbits {
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'circuit classical bits exceed max_summary_cbits')
	}
	bc := s.check_budget(c)!
	if !bc.fits_budget {
		if s.cfg.fallback == .recommend_provider {
			return errors.new_literal(err_fallback_required, .unavailable, 'circuit exceeds classical budget; provider fallback recommended')
		}
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'circuit exceeds classical RAM or qubit budget')
	}
	if s.cfg.mode == .density_matrix {
		mut nm := noise.new_noise_model(noise.max_cptp_tolerance) or {
			errors.destroy_error(err)
			return errors.new_literal(err_invalid_config, .invalid_input, 'failed to initialize zero noise model')
		}
		res := s.sample_noisy(c, &nm, shots, seed) or {
			nm.destroy()
			return err
		}
		nm.destroy()
		return res
	}
	terminal_only := (is_terminal_z_only_int(c)!) == 1
	if s.cfg.sample_method == .alias_vose_v1 && !terminal_only {
		return errors.new_literal(err_invalid_config, .invalid_input, 'alias_vose_v1 requires terminal Z-only measurements')
	}
	mut rng := random.seeded(random.seed_from_u64(seed), s.cfg.rng_algo) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'failed to initialize seeded rng')
	}
	n_ops := c.op_count()
	if terminal_only {
		mut sv := new_state_vector(c.num_qubits(), s.cfg.limits)!
		if s.cfg.fusion_mode == .disabled {
			for i in 0 .. n_ops {
				op := c.op_at(i) or {
					sv.destroy()
					return map_quantum_error(err)
				}
				if op.kind.is_unitary() {
					sv.apply_unitary_unchecked(op) or {
						sv.destroy()
						return err
					}
				}
			}
		} else {
			mut plan := fuse_local_gates(c, s.cfg.fusion_mode) or {
				sv.destroy()
				return err
			}
			sv.apply_fused_unitaries(&plan) or {
				plan.destroy()
				sv.destroy()
				return err
			}
			plan.destroy()
		}
		_ = sv.check_normalized(s.cfg.limits.norm_tolerance) or {
			sv.destroy()
			return err
		}
		if s.cfg.sample_method == .alias_vose_v1 {
			mut probs := []f64{len: sv.state_dim}
			probs.flags.set(.noslices)
			for i in 0 .. sv.state_dim {
				probs[i] = sv.amps[i].norm_sq()
			}
			sv.destroy()
			mut table := new_alias_table(probs) or {
				unsafe {
					probs.free()
				}
				return err
			}
			unsafe {
				probs.free()
			}
			defer {
				table.destroy()
			}
			mut mp := extract_terminal_measures(c)!
			defer {
				mp.destroy()
			}
			nc := c.num_cbits()
			use_hist := nc > 0 && nc <= 16 && nc <= c.num_qubits()
				&& u64(shots) >= (u64(1) << u64(nc)) / 4
			if use_hist {
				hist_len := int(u64(1) << u64(nc))
				mut hist := []u64{len: hist_len}
				hist.flags.set(.noslices)
				defer {
					unsafe {
						hist.free()
					}
				}
				for _ in 0 .. shots {
					idx := table.sample_index_unchecked(mut rng)!
					bs := project_terminal_bitstring(idx, mp.pairs, mp.is_identity)
					hist[int(bs)]++
				}
				return build_measurement_summary_from_hist(nc, shots, seed, hist)
			}
			mut counts_map := map[u64]u64{}
			defer {
				unsafe {
					counts_map.free()
				}
			}
			for _ in 0 .. shots {
				idx := table.sample_index_unchecked(mut rng)!
				bs := project_terminal_bitstring(idx, mp.pairs, mp.is_identity)
				record_outcome_count(mut counts_map, bs)!
			}
			return build_measurement_summary(nc, shots, seed, counts_map)
		}
		mut counts_map := map[u64]u64{}
		defer {
			unsafe {
				counts_map.free()
			}
		}
		mut cdf := []f64{len: sv.state_dim}
		cdf.flags.set(.noslices)
		mut total := 0.0
		for i in 0 .. sv.state_dim {
			total += sv.amps[i].norm_sq()
			cdf[i] = total
		}
		sv.destroy()
		if !math.is_finite(total) || total <= 0.0 {
			unsafe {
				cdf.free()
			}
			return errors.new_literal(err_norm_violation, .corrupt, 'non-finite or zero state norm')
		}
		for _ in 0 .. shots {
			idx := sample_cdf_index(cdf, total, mut rng) or {
				unsafe {
					cdf.free()
				}
				return err
			}
			mut bs := u64(0)
			for i in 0 .. n_ops {
				op := c.op_at(i) or {
					unsafe {
						cdf.free()
					}
					return map_quantum_error(err)
				}
				if op.kind == .measure {
					bit := (u64(idx) >> u64(op.q0)) & 1
					if bit == 1 {
						bs |= (u64(1) << u64(op.cbit))
					} else {
						bs &= ~(u64(1) << u64(op.cbit))
					}
				}
			}
			counts_map[bs] = counts_map[bs] + 1
		}
		unsafe {
			cdf.free()
		}
		return build_measurement_summary(c.num_cbits(), shots, seed, counts_map)
	}
	mut counts_map := map[u64]u64{}
	defer {
		unsafe {
			counts_map.free()
		}
	}
	mut sv := new_state_vector(c.num_qubits(), s.cfg.limits)!
	if s.cfg.fusion_mode == .disabled {
		for shot in 0 .. shots {
			if shot > 0 {
				for i in 0 .. sv.state_dim {
					sv.amps[i] = quantum.complex_zero()
				}
				sv.amps[0] = quantum.complex_one()
			}
			mut cbits := sv.apply_circuit(c, mut rng) or {
				sv.destroy()
				return err
			}
			mut bs := u64(0)
			for k in 0 .. cbits.len {
				if cbits[k] != 0 {
					bs |= (u64(1) << u64(k))
				}
			}
			unsafe {
				cbits.free()
			}
			counts_map[bs] = counts_map[bs] + 1
		}
	} else {
		mut plan := fuse_local_gates(c, s.cfg.fusion_mode) or {
			sv.destroy()
			return err
		}
		for shot in 0 .. shots {
			if shot > 0 {
				for i in 0 .. sv.state_dim {
					sv.amps[i] = quantum.complex_zero()
				}
				sv.amps[0] = quantum.complex_one()
			}
			mut cbits := sv.apply_fused_plan(&plan, mut rng) or {
				plan.destroy()
				sv.destroy()
				return err
			}
			mut bs := u64(0)
			for k in 0 .. cbits.len {
				if cbits[k] != 0 {
					bs |= (u64(1) << u64(k))
				}
			}
			unsafe {
				cbits.free()
			}
			counts_map[bs] = counts_map[bs] + 1
		}
		plan.destroy()
	}
	sv.destroy()
	return build_measurement_summary(c.num_cbits(), shots, seed, counts_map)
}

// sample_noisy runs c under density-matrix noise model for shots trials with deterministic seed.
pub fn (s &Simulator) sample_noisy(c &quantum.Circuit, model &noise.NoiseModel, shots int, seed u64) !MeasurementSummary {
	if !s.is_valid() || !c.is_valid() || !model.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized simulator, circuit, or noise model')
	}
	if s.cfg.fusion_mode != .disabled {
		return errors.new_literal(err_invalid_config, .invalid_input, 'gate fusion is unsupported during noisy density-matrix sampling')
	}
	model.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid noise model')
	}
	c.validate() or { return map_quantum_error(err) }
	if shots <= 0 || shots > s.cfg.limits.max_shots {
		return errors.new_literal(err_invalid_shots, .invalid_input, 'shots must be in 1..max_shots')
	}
	if c.num_cbits() > max_summary_cbits {
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'circuit classical bits exceed max_summary_cbits')
	}
	_, fits := check_density_budget(c.num_qubits(), s.cfg.limits)!
	if !fits {
		if s.cfg.fallback == .recommend_provider {
			return errors.new_literal(err_fallback_required, .unavailable, 'circuit exceeds density-matrix budget; provider fallback recommended')
		}
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'circuit exceeds density-matrix RAM or qubit budget')
	}
	terminal_only := (is_terminal_z_only_int(c)!) == 1
	if s.cfg.sample_method == .alias_vose_v1 && !terminal_only {
		return errors.new_literal(err_invalid_config, .invalid_input, 'alias_vose_v1 requires terminal Z-only measurements')
	}
	mut rng := random.seeded(random.seed_from_u64(seed), s.cfg.rng_algo) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'failed to initialize seeded rng')
	}
	mut counts_map := map[u64]u64{}
	defer {
		unsafe {
			counts_map.free()
		}
	}
	n_ops := c.op_count()
	p_ro := model.readout_error_p()
	tol := s.cfg.limits.norm_tolerance
	if terminal_only {
		mut dm := new_density_matrix(c.num_qubits(), s.cfg.limits)!
		dm.apply_circuit_noisy(c, model) or {
			dm.destroy()
			return err
		}
		tr := dm.trace() or {
			dm.destroy()
			return err
		}
		if !math.is_finite(tr.re) || !math.is_finite(tr.im) || math.abs(tr.re - 1.0) > tol
			|| math.abs(tr.im) > tol {
			dm.destroy()
			return errors.new_literal(err_norm_violation, .corrupt, 'density matrix trace outside tolerance')
		}
		herm := dm.check_hermitian_int(tol) or {
			dm.destroy()
			return err
		}
		if herm == 0 {
			dm.destroy()
			return errors.new_literal(err_norm_violation, .corrupt, 'density matrix failed Hermiticity check')
		}
		if s.cfg.sample_method == .alias_vose_v1 {
			mut probs := []f64{len: dm.state_dim}
			probs.flags.set(.noslices)
			mut total := 0.0
			for i in 0 .. dm.state_dim {
				mut p := dm.entries[i * dm.state_dim + i].re
				if p < 0.0 && p >= -tol {
					p = 0.0
				} else if p < 0.0 || !math.is_finite(p) {
					dm.destroy()
					unsafe {
						probs.free()
					}
					return errors.new_literal(err_norm_violation, .corrupt, 'negative or non-finite diagonal probability')
				}
				total += p
				probs[i] = p
			}
			dm.destroy()
			if !math.is_finite(total) || total <= 0.0 {
				unsafe {
					probs.free()
				}
				return errors.new_literal(err_norm_violation, .corrupt, 'non-finite or zero density trace')
			}
			mut table := new_alias_table(probs) or {
				unsafe {
					probs.free()
				}
				return err
			}
			unsafe {
				probs.free()
			}
			defer {
				table.destroy()
			}
			mut mp := extract_terminal_measures(c)!
			defer {
				mp.destroy()
			}
			for _ in 0 .. shots {
				idx := table.sample_index_unchecked(mut rng)!
				mut bs := u64(0)
				if p_ro == 0.0 {
					bs = project_terminal_bitstring(idx, mp.pairs, mp.is_identity)
				} else {
					uidx := u64(idx)
					for i in 0 .. mp.pairs.len {
						pair := mp.pairs[i]
						mut bit := (uidx >> u64(pair.q0)) & 1
						u_ro := rng.next_f64_unit() or {
							errors.destroy_error(err)
							return errors.new_literal(err_invalid_config, .invalid_input, 'rng failure during readout noise')
						}
						if u_ro < p_ro {
							bit ^= 1
						}
						if bit == 1 {
							bs |= (u64(1) << u64(pair.cbit))
						} else {
							bs &= ~(u64(1) << u64(pair.cbit))
						}
					}
				}
				record_outcome_count(mut counts_map, bs)!
			}
			return build_measurement_summary(c.num_cbits(), shots, seed, counts_map)
		}
		mut cdf := []f64{len: dm.state_dim}
		cdf.flags.set(.noslices)
		mut total := 0.0
		for i in 0 .. dm.state_dim {
			mut p := dm.entries[i * dm.state_dim + i].re
			if p < 0.0 && p >= -tol {
				p = 0.0
			} else if p < 0.0 || !math.is_finite(p) {
				dm.destroy()
				unsafe {
					cdf.free()
				}
				return errors.new_literal(err_norm_violation, .corrupt, 'negative or non-finite diagonal probability')
			}
			total += p
			cdf[i] = total
		}
		dm.destroy()
		if !math.is_finite(total) || total <= 0.0 {
			unsafe {
				cdf.free()
			}
			return errors.new_literal(err_norm_violation, .corrupt, 'non-finite or zero density trace')
		}
		for _ in 0 .. shots {
			idx := sample_cdf_index(cdf, total, mut rng) or {
				unsafe {
					cdf.free()
				}
				return err
			}
			mut bs := u64(0)
			for i in 0 .. n_ops {
				op := c.op_at(i) or {
					unsafe {
						cdf.free()
					}
					return map_quantum_error(err)
				}
				if op.kind == .measure {
					mut bit := (u64(idx) >> u64(op.q0)) & 1
					if p_ro > 0.0 {
						u_ro := rng.next_f64_unit() or {
							errors.destroy_error(err)
							unsafe {
								cdf.free()
							}
							return errors.new_literal(err_invalid_config, .invalid_input, 'rng failure during readout noise')
						}
						if u_ro < p_ro {
							bit ^= 1
						}
					}
					if bit == 1 {
						bs |= (u64(1) << u64(op.cbit))
					} else {
						bs &= ~(u64(1) << u64(op.cbit))
					}
				}
			}
			counts_map[bs] = counts_map[bs] + 1
		}
		unsafe {
			cdf.free()
		}
	} else {
		mut dm := new_density_matrix(c.num_qubits(), s.cfg.limits)!
		has_1q := model.has_single_qubit_channel()
		ch_1q := if has_1q {
			model.single_qubit_channel() or {
				errors.destroy_error(err)
				dm.destroy()
				return errors.new_literal(err_invalid_config, .invalid_input, 'invalid 1q noise channel')
			}
		} else {
			noise.Channel{}
		}
		p2q := model.two_qubit_depolarizing_p()
		for shot in 0 .. shots {
			if shot > 0 {
				for i in 0 .. dm.entries.len {
					dm.entries[i] = quantum.complex_zero()
				}
				dm.entries[0] = quantum.complex_one()
			}
			mut bs := u64(0)
			for i in 0 .. n_ops {
				op := c.op_at(i) or {
					dm.destroy()
					return map_quantum_error(err)
				}
				if op.kind.is_unitary() {
					dm.apply_unitary_unchecked(op) or {
						dm.destroy()
						return err
					}
					arity := op.kind.arity()
					if arity == 1 && has_1q {
						dm.apply_channel(op.q0, ch_1q) or {
							dm.destroy()
							return err
						}
					} else if arity == 2 && p2q > 0.0 {
						dm.apply_2q_depolarizing(op.q0, op.q1, p2q)
					}
				} else if op.kind == .barrier {
					continue
				} else if op.kind == .reset {
					dm.reset_qubit(op.q0)
				} else if op.kind == .measure {
					mut bit := 0
					match op.basis {
						.z {
							bit = dm.measure_z_projective(op.q0, mut rng) or {
								dm.destroy()
								return err
							}
						}
						.x {
							dm.apply_unitary_unchecked(quantum.Operation{
								kind: .h
								q0:   op.q0
							}) or {
								dm.destroy()
								return err
							}
							bit = dm.measure_z_projective(op.q0, mut rng) or {
								dm.destroy()
								return err
							}
							dm.apply_unitary_unchecked(quantum.Operation{
								kind: .h
								q0:   op.q0
							}) or {
								dm.destroy()
								return err
							}
						}
						.y {
							dm.apply_unitary_unchecked(quantum.Operation{
								kind: .sdg
								q0:   op.q0
							}) or {
								dm.destroy()
								return err
							}
							dm.apply_unitary_unchecked(quantum.Operation{
								kind: .h
								q0:   op.q0
							}) or {
								dm.destroy()
								return err
							}
							bit = dm.measure_z_projective(op.q0, mut rng) or {
								dm.destroy()
								return err
							}
							dm.apply_unitary_unchecked(quantum.Operation{
								kind: .h
								q0:   op.q0
							}) or {
								dm.destroy()
								return err
							}
							dm.apply_unitary_unchecked(quantum.Operation{
								kind: .s
								q0:   op.q0
							}) or {
								dm.destroy()
								return err
							}
						}
						.unset {
							dm.destroy()
							return errors.new_literal(err_invalid_config, .invalid_input, 'measurement basis is unset')
						}
					}
					if p_ro > 0.0 {
						u_ro := rng.next_f64_unit() or {
							errors.destroy_error(err)
							dm.destroy()
							return errors.new_literal(err_invalid_config, .invalid_input, 'rng failure during readout noise')
						}
						if u_ro < p_ro {
							bit ^= 1
						}
					}
					if bit == 1 {
						bs |= (u64(1) << u64(op.cbit))
					} else {
						bs &= ~(u64(1) << u64(op.cbit))
					}
				}
			}
			counts_map[bs] = counts_map[bs] + 1
		}
		dm.destroy()
	}
	return build_measurement_summary(c.num_cbits(), shots, seed, counts_map)
}

// destroy invalidates s idempotently under -gc none.
pub fn (mut s Simulator) destroy() {
	s = Simulator{}
}
