module sim

import base.errors
import base.resources
import kernels.random
import math
import quantum
import quantum.noise

fn expect_err_code(err IError, expected_code int) {
	code := errors.code_of(err)
	errors.destroy_error(err)
	assert code == expected_code
}

fn default_test_limits() SimLimits {
	return SimLimits{
		max_statevector_qubits: 12
		max_density_qubits:     6
		max_memory_bytes:       resources.finite_limit(64 * 1024 * 1024)
		max_shots:              4096
		norm_tolerance:         1e-9
	}
}

fn test_limits_and_config_validation() {
	assert is_classical_simulation()
	assert max_summary_cbits == 64

	if _ := (SimLimits{}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (SimLimits{
		max_statevector_qubits: 29
		max_density_qubits:     4
		max_memory_bytes:       resources.unlimited_limit()
		max_shots:              100
		norm_tolerance:         1e-9
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (SimLimits{
		max_statevector_qubits: 10
		max_density_qubits:     15
		max_memory_bytes:       resources.unlimited_limit()
		max_shots:              100
		norm_tolerance:         1e-9
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (SimLimits{
		max_statevector_qubits: 10
		max_density_qubits:     4
		max_memory_bytes:       resources.finite_limit(0)
		max_shots:              100
		norm_tolerance:         1e-9
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	if _ := (SimulatorConfig{}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := new_simulator(SimulatorConfig{}) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
}

fn test_statevector_gates_endianness_and_tensor() {
	lim := default_test_limits()
	mut sv := new_state_vector(2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv.destroy()
	}
	assert sv.is_valid()
	assert sv.num_qubits() == 2
	assert sv.dim() == 4

	// Little-endian: X(0)|00> = |01> (index 1).
	sv.apply_gate(quantum.Operation{
		kind: .x
		q0:   0
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	p1 := sv.probability(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.abs(p1 - 1.0) < 1e-12
	ez0 := sv.expectation_z(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	ez1 := sv.expectation_z(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.abs(ez0 - (-1.0)) < 1e-12
	assert math.abs(ez1 - 1.0) < 1e-12

	// Bell state |Phi+> = (|00> + |11>)/sqrt(2)
	mut bell := new_state_vector(2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		bell.destroy()
	}
	bell.apply_gate(quantum.Operation{
		kind: .h
		q0:   0
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	bell.apply_gate(quantum.Operation{
		kind: .cx
		q0:   0
		q1:   1
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	res := bell.check_normalized(1e-12) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert res < 1e-12
	l2 := bell.tensor_l2_norm() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.abs(l2 - 1.0) < 1e-12

	fid := sv.fidelity(&bell) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.abs(fid) < 1e-12

	// Undersized probabilities_into leaves dst untouched
	mut dst := [9.0, 9.0]
	defer {
		unsafe {
			dst.free()
		}
	}
	if _ := bell.probabilities_into(mut dst) {
		assert false
	} else {
		expect_err_code(err, err_buffer_too_small)
	}
	assert dst[0] == 9.0 && dst[1] == 9.0

	// Idempotent destroy
	bell.destroy()
	bell.destroy()
	assert !bell.is_valid()
}

fn test_statevector_midcircuit_measure_and_reset() {
	lim := default_test_limits()
	clim := quantum.preset_circuit_limits(2, 16) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c := quantum.new_circuit(1, 2, clim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c.destroy()
	}
	q0 := c.qubit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c0 := c.cbit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c1 := c.cbit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	// X -> measure_x? Wait: H|0>=|+>, measure_in_basis(.x) gives 0 deterministically, reset -> |0>, X -> measure_z gives 1.
	c.h(q0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.measure_in_basis(q0, c0, .x) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.reset(q0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.x(q0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.measure(q0, c1) or {
		errors.destroy_error(err)
		assert false
		return
	}

	mut sv := new_state_vector(1, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv.destroy()
	}
	mut rng := random.seeded(random.seed_from_u64(7), .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut bits := sv.apply_circuit(&c, mut rng) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		unsafe {
			bits.free()
		}
	}
	assert bits.len == 2
	assert bits[0] == 0
	assert bits[1] == 1
}

fn helper_is_hermitian(dm &DensityMatrix, tol f64) bool {
	return dm.is_hermitian(tol) or {
		errors.destroy_error(err)
		false
	}
}

fn test_density_matrix_and_noisy_sampling() {
	lim := default_test_limits()
	mut dm := new_density_matrix(2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		dm.destroy()
	}
	ch := noise.depolarizing(0.75) or {
		errors.destroy_error(err)
		assert false
		return
	}
	dm.apply_channel(0, ch) or {
		errors.destroy_error(err)
		assert false
		return
	}
	tr := dm.trace() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.abs(tr.re - 1.0) < 1e-12
	assert math.abs(tr.im) < 1e-12
	assert helper_is_hermitian(&dm, 1e-12)
	pur := dm.purity() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.abs(pur - 0.5) < 1e-12

	mut t := dm.to_tensor() or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		t.destroy()
	}
	assert t.rank() == 3

	// Noisy sampling with readout error
	clim := quantum.preset_circuit_limits(2, 8) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c := quantum.new_circuit(1, 1, clim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c.destroy()
	}
	q0 := c.qubit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c0 := c.cbit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.measure(q0, c0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut nm := noise.new_noise_model(1e-6) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		nm.destroy()
	}
	nm.set_readout_error(0.4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut s := new_simulator(SimulatorConfig{
		mode:     .statevector
		limits:   lim
		fallback: .fail_closed
		rng_algo: .pcg32_v1
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		s.destroy()
	}
	mut ms := s.sample_noisy(&c, &nm, 200, 99) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		ms.destroy()
	}
	assert ms.is_valid()
	assert ms.shots() == 200
	assert ms.count_of(0) + ms.count_of(1) == 200
	assert ms.count_of(0) > 70 && ms.count_of(1) > 40
}

fn test_budget_overflow_and_provider_fallback_agreement() {
	lim := SimLimits{
		max_statevector_qubits: 12
		max_density_qubits:     6
		max_memory_bytes:       resources.unlimited_limit()
		max_shots:              1024
		norm_tolerance:         1e-9
	}

	// Direct allocation still returns err_overflow when n >= 60 (sv) or n >= 30 (dm).
	if mut sv := new_state_vector(60, lim) {
		sv.destroy()
		assert false
	} else {
		expect_err_code(err, err_overflow)
	}
	if mut dm := new_density_matrix(30, lim) {
		dm.destroy()
		assert false
	} else {
		expect_err_code(err, err_overflow)
	}

	// Simulator.check_budget and .recommend_provider fallback fire cleanly without err_overflow.
	clim60 := quantum.preset_circuit_limits(60, 4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c60 := quantum.new_circuit(60, 1, clim60) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c60.destroy()
	}
	mut s_sv := new_simulator(SimulatorConfig{
		mode:     .statevector
		limits:   lim
		fallback: .recommend_provider
		rng_algo: .pcg32_v1
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		s_sv.destroy()
	}
	bc_sv := s_sv.check_budget(&c60) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !bc_sv.fits_budget
	assert bc_sv.required_bytes == max_u64
	assert bc_sv.recommend_provider
	if mut ms := s_sv.sample(&c60, 10, 1) {
		ms.destroy()
		assert false
	} else {
		expect_err_code(err, err_fallback_required)
	}

	clim30 := quantum.preset_circuit_limits(30, 4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c30 := quantum.new_circuit(30, 1, clim30) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c30.destroy()
	}
	mut s_dm := new_simulator(SimulatorConfig{
		mode:     .density_matrix
		limits:   lim
		fallback: .recommend_provider
		rng_algo: .pcg32_v1
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		s_dm.destroy()
	}
	bc_dm := s_dm.check_budget(&c30) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !bc_dm.fits_budget
	assert bc_dm.required_bytes == max_u64
	assert bc_dm.recommend_provider
	if mut ms := s_dm.sample(&c30, 10, 1) {
		ms.destroy()
		assert false
	} else {
		expect_err_code(err, err_fallback_required)
	}
}

fn assert_statevector_bits_unchanged(sv &StateVector, snap []quantum.Complex) {
	assert sv.dim() == snap.len
	for i in 0 .. snap.len {
		a := sv.amplitude(i) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert math.f64_bits(a.re) == math.f64_bits(snap[i].re)
		assert math.f64_bits(a.im) == math.f64_bits(snap[i].im)
	}
}

fn test_statevector_specialized_gates_fail_closed_and_atomic() {
	lim := default_test_limits()
	mut sv := new_state_vector(3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv.destroy()
	}
	// Prepare non-trivial 3-qubit complex state before testing rejections.
	setup_ops := [
		quantum.Operation{
			kind: .h
			q0:   0
		},
		quantum.Operation{
			kind:  .ry
			q0:    1
			theta: 0.7
		},
		quantum.Operation{
			kind: .s
			q0:   0
		},
		quantum.Operation{
			kind: .cx
			q0:   0
			q1:   2
		},
		quantum.Operation{
			kind: .phase
			q0:   2
			lam:  0.42
		},
	]!
	for op in setup_ops {
		sv.apply_gate(op) or {
			errors.destroy_error(err)
			assert false
			return
		}
	}
	mut snap := []quantum.Complex{len: sv.dim()}
	snap.flags.set(.noslices)
	defer {
		unsafe {
			snap.free()
		}
	}
	for i in 0 .. sv.dim() {
		snap[i] = sv.amplitude(i) or {
			errors.destroy_error(err)
			assert false
			return
		}
	}

	// Duplicate qubits in 2q and 3q specialized kernels must fail closed atomically.
	dup_ops := [
		quantum.Operation{
			kind: .cx
			q0:   0
			q1:   0
		},
		quantum.Operation{
			kind: .cy
			q0:   1
			q1:   1
		},
		quantum.Operation{
			kind: .cz
			q0:   2
			q1:   2
		},
		quantum.Operation{
			kind: .swap
			q0:   1
			q1:   1
		},
		quantum.Operation{
			kind: .ccx
			q0:   0
			q1:   0
			q2:   1
		},
		quantum.Operation{
			kind: .ccx
			q0:   0
			q1:   1
			q2:   0
		},
		quantum.Operation{
			kind: .ccx
			q0:   1
			q1:   0
			q2:   0
		},
		quantum.Operation{
			kind: .ccx
			q0:   2
			q1:   2
			q2:   2
		},
	]!
	for op in dup_ops {
		if _ := sv.apply_gate(op) {
			assert false
		} else {
			expect_err_code(err, err_invalid_config)
		}
		assert_statevector_bits_unchanged(&sv, snap)
	}

	// Out-of-range qubits must fail closed with err_out_of_bounds atomically.
	oob_ops := [
		quantum.Operation{
			kind: .z
			q0:   -1
		},
		quantum.Operation{
			kind: .z
			q0:   3
		},
		quantum.Operation{
			kind: .x
			q0:   3
		},
		quantum.Operation{
			kind:  .rz
			q0:    3
			theta: 0.5
		},
		quantum.Operation{
			kind: .phase
			q0:   -1
			lam:  0.5
		},
		quantum.Operation{
			kind: .cx
			q0:   -1
			q1:   1
		},
		quantum.Operation{
			kind: .cx
			q0:   0
			q1:   3
		},
		quantum.Operation{
			kind: .cz
			q0:   3
			q1:   0
		},
		quantum.Operation{
			kind: .swap
			q0:   0
			q1:   -1
		},
		quantum.Operation{
			kind: .ccx
			q0:   0
			q1:   1
			q2:   3
		},
		quantum.Operation{
			kind: .ccx
			q0:   -1
			q1:   1
			q2:   2
		},
	]!
	for op in oob_ops {
		if _ := sv.apply_gate(op) {
			assert false
		} else {
			expect_err_code(err, err_out_of_bounds)
		}
		assert_statevector_bits_unchanged(&sv, snap)
	}

	// Non-finite parameters (NaN, +Inf, -Inf across theta/phi/lam) and non-unitary/.unset ops must fail closed atomically.
	bad_param_ops := [
		quantum.Operation{
			kind:  .rz
			q0:    0
			theta: math.nan()
		},
		quantum.Operation{
			kind:  .rz
			q0:    0
			theta: math.inf(1)
		},
		quantum.Operation{
			kind:  .rz
			q0:    0
			theta: math.inf(-1)
		},
		quantum.Operation{
			kind: .phase
			q0:   1
			lam:  math.nan()
		},
		quantum.Operation{
			kind: .phase
			q0:   1
			lam:  math.inf(1)
		},
		quantum.Operation{
			kind: .phase
			q0:   1
			lam:  math.inf(-1)
		},
		quantum.Operation{
			kind: .phase
			q0:   1
			phi:  math.nan()
		},
		quantum.Operation{
			kind:  .z
			q0:    0
			theta: math.nan()
		},
		quantum.Operation{
			kind: .x
			q0:   0
			phi:  math.inf(-1)
		},
		quantum.Operation{
			kind: .cx
			q0:   0
			q1:   1
			lam:  math.inf(1)
		},
		quantum.Operation{
			kind:  .ccx
			q0:    0
			q1:    1
			q2:    2
			theta: math.nan()
		},
		quantum.Operation{
			kind: .ccx
			q0:   0
			q1:   1
			q2:   2
			phi:  math.inf(1)
		},
		quantum.Operation{
			kind: .ccx
			q0:   0
			q1:   1
			q2:   2
			lam:  math.inf(-1)
		},
		quantum.Operation{},
		quantum.Operation{
			kind: .reset
			q0:   0
		},
		quantum.Operation{
			kind: .barrier
			q0:   0
		},
	]!
	for op in bad_param_ops {
		if _ := sv.apply_gate(op) {
			assert false
		} else {
			expect_err_code(err, err_invalid_config)
		}
		assert_statevector_bits_unchanged(&sv, snap)
	}
	// Measurement op rejected by apply_gate (num_cbits == 0 -> err_out_of_bounds) atomically.
	if _ := sv.apply_gate(quantum.Operation{
		kind:  .measure
		q0:    0
		cbit:  0
		basis: .z
	})
	{
		assert false
	} else {
		expect_err_code(err, err_out_of_bounds)
	}
	assert_statevector_bits_unchanged(&sv, snap)
}
