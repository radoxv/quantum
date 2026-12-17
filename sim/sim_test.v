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

fn test_optin_fusion_and_alias_config_fail_closed() {
	lim := default_test_limits()
	// Default omitted fields preserve backward-compatible disabled + cdf_binary_v1.
	default_cfg := SimulatorConfig{
		mode:     .statevector
		limits:   lim
		fallback: .fail_closed
		rng_algo: .pcg32_v1
	}
	assert default_cfg.fusion_mode == .disabled
	assert default_cfg.sample_method == .cdf_binary_v1
	default_cfg.validate() or {
		errors.destroy_error(err)
		assert false
		return
	}

	// Explicit .unset on fusion_mode or sample_method fails closed with err_invalid_config.
	if _ := (SimulatorConfig{
		mode:        .statevector
		limits:      lim
		fallback:    .fail_closed
		rng_algo:    .pcg32_v1
		fusion_mode: .unset
	}).validate()
	{
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (SimulatorConfig{
		mode:          .statevector
		limits:        lim
		fallback:      .fail_closed
		rng_algo:      .pcg32_v1
		sample_method: .unset
	}).validate()
	{
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	// Gate fusion rejected in density_matrix mode.
	active_modes := [FusionMode.local_1q, .local_2q]!
	for fm in active_modes {
		if _ := (SimulatorConfig{
			mode:        .density_matrix
			limits:      lim
			fallback:    .fail_closed
			rng_algo:    .pcg32_v1
			fusion_mode: fm
		}).validate()
		{
			assert false
		} else {
			expect_err_code(err, err_invalid_config)
		}
	}

	// StateVector simulator with fusion enabled rejects sample_noisy fail-closed.
	clim := quantum.preset_circuit_limits(2, 16) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c := quantum.new_circuit(2, 2, clim) or {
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
	c.h(q0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.measure(q0, c0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut nm := noise.new_noise_model(noise.max_cptp_tolerance) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		nm.destroy()
	}
	mut s_fused := new_simulator(SimulatorConfig{
		mode:        .statevector
		limits:      lim
		fallback:    .fail_closed
		rng_algo:    .pcg32_v1
		fusion_mode: .local_2q
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		s_fused.destroy()
	}
	if mut ms := s_fused.sample_noisy(&c, &nm, 16, 1) {
		ms.destroy()
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	// alias_vose_v1 fails closed on non-terminal circuits (mid-circuit measure, reset, X/Y basis).
	mut s_alias := new_simulator(SimulatorConfig{
		mode:          .statevector
		limits:        lim
		fallback:      .fail_closed
		rng_algo:      .pcg32_v1
		sample_method: .alias_vose_v1
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		s_alias.destroy()
	}
	for kind in 0 .. 4 {
		mut cm := quantum.new_circuit(1, 1, clim) or {
			errors.destroy_error(err)
			assert false
			return
		}
		mq0 := cm.qubit(0) or {
			errors.destroy_error(err)
			cm.destroy()
			assert false
			return
		}
		mc0 := cm.cbit(0) or {
			errors.destroy_error(err)
			cm.destroy()
			assert false
			return
		}
		if kind == 0 {
			cm.measure(mq0, mc0) or { assert false }
			cm.x(mq0) or { assert false }
		} else if kind == 1 {
			cm.reset(mq0) or { assert false }
			cm.measure(mq0, mc0) or { assert false }
		} else if kind == 2 {
			cm.measure_in_basis(mq0, mc0, .x) or { assert false }
		} else {
			cm.measure_in_basis(mq0, mc0, .y) or { assert false }
		}
		if mut ms := s_alias.sample(&cm, 32, 7) {
			ms.destroy()
			cm.destroy()
			assert false
		} else {
			expect_err_code(err, err_invalid_config)
		}
		if mut ms := s_alias.sample_noisy(&cm, &nm, 32, 7) {
			ms.destroy()
			cm.destroy()
			assert false
		} else {
			expect_err_code(err, err_invalid_config)
		}
		cm.destroy()
	}
}

fn test_fused_plan_lifecycle_validation_and_fences() {
	lim := default_test_limits()
	// Uninitialized circuit rejected.
	zero_c := quantum.Circuit{}
	if mut p := fuse_local_gates(&zero_c, .local_2q) {
		p.destroy()
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}

	clim := quantum.preset_circuit_limits(3, 32) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut empty_c := quantum.new_circuit(2, 2, clim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		empty_c.destroy()
	}
	// .unset fusion mode fails closed.
	if mut p := fuse_local_gates(&empty_c, .unset) {
		p.destroy()
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	// Empty circuit works cleanly across all modes and destroys idempotently.
	all_modes := [FusionMode.disabled, .local_1q, .local_2q]!
	for fm in all_modes {
		mut p := fuse_local_gates(&empty_c, fm) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert p.is_valid()
		assert p.num_qubits() == 2
		assert p.num_cbits() == 2
		assert p.mode() == fm
		assert p.original_op_count() == 0
		assert p.block_count() == 0
		assert p.unitary_sweep_count() == 0
		p.destroy()
		p.destroy()
		assert !p.is_valid()
		assert p.block_count() == 0
		assert p.unitary_sweep_count() == 0
	}

	// Exact identity compaction vs barrier fence.
	mut c_id := quantum.new_circuit(2, 2, clim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c_id.destroy()
	}
	iq0 := c_id.qubit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	iq1 := c_id.qubit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_id.x(iq0) or { assert false }
	c_id.x(iq0) or { assert false }
	c_id.cx(iq0, iq1) or { assert false }
	c_id.cx(iq0, iq1) or { assert false }
	mut p_id := fuse_local_gates(&c_id, .local_2q) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		p_id.destroy()
	}
	assert p_id.unitary_sweep_count() == 0

	mut c_bar := quantum.new_circuit(2, 2, clim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c_bar.destroy()
	}
	bq0 := c_bar.qubit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	bq1 := c_bar.qubit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	// Opposite-wire barrier must still fence globally across all qubits.
	c_bar.x(bq0) or { assert false }
	c_bar.barrier(bq1) or { assert false }
	c_bar.x(bq0) or { assert false }
	mut p_bar := fuse_local_gates(&c_bar, .local_2q) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		p_bar.destroy()
	}
	assert p_bar.block_count() == 3
	assert p_bar.unitary_sweep_count() == 2

	// Oversized qubit or cbit dimensions fail closed with err_overflow before allocating pending/cbits.
	huge_q_lim := quantum.CircuitLimits{
		max_qubits:    536_870_912
		max_cbits:     1
		max_ops:       1
		max_registers: 1
	}
	mut c_huge_q := quantum.new_circuit(536_870_912, 1, huge_q_lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c_huge_q.destroy()
	}
	if mut p_hq := fuse_local_gates(&c_huge_q, .local_2q) {
		p_hq.destroy()
		assert false
	} else {
		expect_err_code(err, err_overflow)
	}
	huge_c_lim := quantum.CircuitLimits{
		max_qubits:    1
		max_cbits:     max_int
		max_ops:       1
		max_registers: 1
	}
	mut c_huge_c := quantum.new_circuit(1, max_int, huge_c_lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c_huge_c.destroy()
	}
	if mut p_hc := fuse_local_gates(&c_huge_c, .local_2q) {
		p_hc.destroy()
		assert false
	} else {
		expect_err_code(err, err_overflow)
	}
	if mut p_hc_dis := fuse_local_gates(&c_huge_c, .disabled) {
		p_hc_dis.destroy()
		assert false
	} else {
		expect_err_code(err, err_overflow)
	}

	// Atomic rejection on qubit mismatch leaves StateVector bit-for-bit untouched.
	mut sv3 := new_state_vector(3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv3.destroy()
	}
	sv3.apply_gate(quantum.Operation{
		kind: .h
		q0:   1
	}) or { assert false }
	snap := sv3.amps.clone()
	defer {
		unsafe {
			snap.free()
		}
	}
	mut rng := random.seeded(random.seed_from_u64(11), .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	if mut cb := sv3.apply_fused_plan(&p_bar, mut rng) {
		unsafe {
			cb.free()
		}
		assert false
	} else {
		expect_err_code(err, err_dimension_mismatch)
	}
	assert_statevector_bits_unchanged(&sv3, snap)
	if mut cb := sv3.apply_circuit_fused(&c_bar, .local_2q, mut rng) {
		unsafe {
			cb.free()
		}
		assert false
	} else {
		expect_err_code(err, err_dimension_mismatch)
	}
	assert_statevector_bits_unchanged(&sv3, snap)

	// FusionMode.disabled delegates with 0-ULP bit parity to apply_circuit.
	mut c2 := quantum.new_circuit(2, 2, clim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c2.destroy()
	}
	q20 := c2.qubit(0) or {
		assert false
		return
	}
	q21 := c2.qubit(1) or {
		assert false
		return
	}
	c2.rx(q20, 0.7) or { assert false }
	c2.ry(q21, -0.4) or { assert false }
	c2.cx(q20, q21) or { assert false }
	c2.rz(q21, 1.1) or { assert false }
	mut sv_a := new_state_vector(2, lim) or {
		assert false
		return
	}
	defer {
		sv_a.destroy()
	}
	mut sv_b := new_state_vector(2, lim) or {
		assert false
		return
	}
	defer {
		sv_b.destroy()
	}
	mut rng_a := random.seeded(random.seed_from_u64(5), .xoshiro256ss_v1) or {
		assert false
		return
	}
	mut rng_b := random.seeded(random.seed_from_u64(5), .xoshiro256ss_v1) or {
		assert false
		return
	}
	mut cb_a := sv_a.apply_circuit(&c2, mut rng_a) or {
		assert false
		return
	}
	defer {
		unsafe {
			cb_a.free()
		}
	}
	mut cb_b := sv_b.apply_circuit_fused(&c2, .disabled, mut rng_b) or {
		assert false
		return
	}
	defer {
		unsafe {
			cb_b.free()
		}
	}
	for i in 0 .. sv_a.dim() {
		aa := sv_a.amplitude(i) or {
			assert false
			return
		}
		ab := sv_b.amplitude(i) or {
			assert false
			return
		}
		assert math.f64_bits(aa.re) == math.f64_bits(ab.re)
		assert math.f64_bits(aa.im) == math.f64_bits(ab.im)
	}
}

fn test_alias_table_validation_atomicity_and_lifecycle() {
	// Invalid inputs fail closed.
	empty := []f64{}
	if mut t := new_alias_table(empty) {
		t.destroy()
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	bad_cases := [
		[-0.1, 1.1],
		[math.nan(), 1.0],
		[math.inf(1), 1.0],
		[math.inf(-1), 1.0],
		[0.0, 0.0, 0.0],
	]
	defer {
		for i in 0 .. bad_cases.len {
			unsafe {
				bad_cases[i].free()
			}
		}
		unsafe {
			bad_cases.free()
		}
	}
	for bc in bad_cases {
		if mut t := new_alias_table(bc) {
			t.destroy()
			assert false
		} else {
			expect_err_code(err, err_invalid_config)
		}
	}

	// Single-outcome table (n == 1) works without shift UB.
	one := [3.5]
	defer {
		unsafe {
			one.free()
		}
	}
	mut t1 := new_alias_table(one) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert t1.is_valid()
	assert t1.len() == 1
	p0 := t1.bucket_prob(0) or {
		assert false
		return
	}
	a0 := t1.bucket_alias(0) or {
		assert false
		return
	}
	assert p0 == 1.0 && a0 == 0
	mut rng := random.seeded(random.seed_from_u64(13), .pcg32_v1) or {
		assert false
		return
	}
	for _ in 0 .. 16 {
		idx := t1.sample_index(mut rng) or {
			assert false
			return
		}
		assert idx == 0
	}
	// Out-of-bounds queries fail closed.
	if _ := t1.bucket_prob(-1) {
		assert false
	} else {
		expect_err_code(err, err_out_of_bounds)
	}
	if _ := t1.bucket_alias(1) {
		assert false
	} else {
		expect_err_code(err, err_out_of_bounds)
	}
	// Empty dst fails closed atomically.
	mut empty_dst := []int{}
	if _ := t1.sample_into(mut empty_dst, mut rng) {
		assert false
	} else {
		expect_err_code(err, err_buffer_too_small)
	}
	// Uninitialized rng leaves dst untouched.
	mut dst := [99, 99, 99]
	defer {
		unsafe {
			dst.free()
		}
	}
	mut bad_rng := random.Rng{}
	if _ := t1.sample_into(mut dst, mut bad_rng) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
	assert dst[0] == 99 && dst[1] == 99 && dst[2] == 99
	// Valid sample_into writes all entries.
	written := t1.sample_into(mut dst, mut rng) or {
		assert false
		return
	}
	assert written == 3 && dst[0] == 0 && dst[1] == 0 && dst[2] == 0

	// Idempotent destroy and post-destroy rejection.
	t1.destroy()
	t1.destroy()
	assert !t1.is_valid()
	if _ := t1.sample_index(mut rng) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}

	// Non-identity projection + genuine 1->0 cbit overwrite changing bitstring:
	// |101> (q0=1, q1=0, q2=1): q0(1)->cb0, overwritten by q1(0)->cb0; q2(1)->cb1.
	// Expected noiseless bitstring: bit0=0, bit1=1, bit2=0 -> 2 (distinct from input 5).
	lim := default_test_limits()
	clim := quantum.preset_circuit_limits(3, 16) or {
		assert false
		return
	}
	mut c := quantum.new_circuit(3, 3, clim) or {
		assert false
		return
	}
	defer {
		c.destroy()
	}
	q0 := c.qubit(0) or {
		assert false
		return
	}
	q1 := c.qubit(1) or {
		assert false
		return
	}
	q2 := c.qubit(2) or {
		assert false
		return
	}
	cb0 := c.cbit(0) or {
		assert false
		return
	}
	cb1 := c.cbit(1) or {
		assert false
		return
	}
	c.x(q0) or { assert false }
	c.x(q2) or { assert false }
	c.measure(q0, cb0) or { assert false }
	c.measure(q1, cb0) or { assert false }
	c.measure(q2, cb1) or { assert false }
	mut s_al := new_simulator(SimulatorConfig{
		mode:          .statevector
		limits:        lim
		fallback:      .fail_closed
		rng_algo:      .xoshiro256ss_v1
		sample_method: .alias_vose_v1
	}) or {
		assert false
		return
	}
	defer {
		s_al.destroy()
	}
	mut ms := s_al.sample(&c, 256, 42) or {
		assert false
		return
	}
	defer {
		ms.destroy()
	}
	assert ms.count_of(2) == 256 && ms.unique_outcomes() == 1

	// Noisy terminal sampling with readout_error_p = 0.25 on cb0 (0) and cb1 (1):
	// P(2)=9/16, P(0)=3/16, P(3)=3/16, P(1)=1/16.
	mut nm := noise.new_noise_model(noise.max_cptp_tolerance) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		nm.destroy()
	}
	nm.set_readout_error(0.25) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut ms_noisy := s_al.sample_noisy(&c, &nm, 1024, 99) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		ms_noisy.destroy()
	}
	assert ms_noisy.shots() == 1024
	assert ms_noisy.count_of(2) > 480 && ms_noisy.count_of(0) > 120
		&& ms_noisy.count_of(3) > 120 && ms_noisy.count_of(1) > 25
	assert ms_noisy.count_of(0) + ms_noisy.count_of(1) + ms_noisy.count_of(2) +
		ms_noisy.count_of(3) == 1024

	// Exercise counts_map branch of alias_vose_v1 (shots < 2^nc / 4).
	mut ms_sparse := s_al.sample(&c, 1, 17) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		ms_sparse.destroy()
	}
	assert ms_sparse.count_of(2) == 1

	// Mismatched (nq, nc) shapes: (1, 64) writing cbit 63, (2, 16), and (8, 4).
	clim_wide := quantum.CircuitLimits{
		max_qubits:    8
		max_cbits:     64
		max_ops:       32
		max_registers: 16
	}
	mut c_64 := quantum.new_circuit(1, 64, clim_wide) or {
		assert false
		return
	}
	defer {
		c_64.destroy()
	}
	c_64.x(c_64.qubit(0) or {
		assert false
		return
	}) or { assert false }
	c_64.measure(c_64.qubit(0) or {
		assert false
		return
	}, c_64.cbit(63) or {
		assert false
		return
	}) or { assert false }
	mut ms_64 := s_al.sample(&c_64, 64, 5) or {
		assert false
		return
	}
	defer {
		ms_64.destroy()
	}
	assert ms_64.count_of(u64(1) << 63) == 64 && ms_64.unique_outcomes() == 1

	mut c_2_16 := quantum.new_circuit(2, 16, clim_wide) or {
		assert false
		return
	}
	defer {
		c_2_16.destroy()
	}
	c_2_16.x(c_2_16.qubit(1) or {
		assert false
		return
	}) or { assert false }
	c_2_16.measure(c_2_16.qubit(1) or {
		assert false
		return
	}, c_2_16.cbit(15) or {
		assert false
		return
	}) or { assert false }
	mut ms_2_16 := s_al.sample(&c_2_16, 64, 6) or {
		assert false
		return
	}
	defer {
		ms_2_16.destroy()
	}
	assert ms_2_16.count_of(u64(1) << 15) == 64

	mut c_8_4 := quantum.new_circuit(8, 4, clim_wide) or {
		assert false
		return
	}
	defer {
		c_8_4.destroy()
	}
	c_8_4.x(c_8_4.qubit(7) or {
		assert false
		return
	}) or { assert false }
	c_8_4.measure(c_8_4.qubit(7) or {
		assert false
		return
	}, c_8_4.cbit(3) or {
		assert false
		return
	}) or { assert false }
	mut ms_8_4 := s_al.sample(&c_8_4, 128, 7) or {
		assert false
		return
	}
	defer {
		ms_8_4.destroy()
	}
	assert ms_8_4.count_of(u64(1) << 3) == 128

	// Pinned versioned alias_vose_v1 golden draw sequences for n=5 (non-pow2) and n=8 (pow2).
	p5 := [0.0, 0.1, 0.0, 0.7, 0.2]
	p8 := [0.05, 0.15, 0.0, 0.30, 0.10, 0.0, 0.25, 0.15]
	defer {
		unsafe {
			p5.free()
			p8.free()
		}
	}
	mut t5 := new_alias_table(p5) or {
		assert false
		return
	}
	defer {
		t5.destroy()
	}
	mut t8 := new_alias_table(p8) or {
		assert false
		return
	}
	defer {
		t8.destroy()
	}
	exp5_pcg := [3, 3, 1, 1, 3, 3, 3, 1, 3, 3, 3, 3]!
	exp8_pcg := [1, 6, 6, 6, 7, 7, 3, 6, 3, 7, 1, 1]!
	exp5_xosh := [3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 4]!
	exp8_xosh := [0, 7, 6, 7, 3, 7, 3, 7, 6, 7, 0, 3]!
	mut got_buf := []int{len: 12}
	got_buf.flags.set(.noslices)
	defer {
		unsafe {
			got_buf.free()
		}
	}
	mut r_p5 := random.seeded(random.seed_from_u64(42), .pcg32_v1) or {
		assert false
		return
	}
	t5.sample_into(mut got_buf, mut r_p5) or { assert false }
	for i in 0 .. 12 {
		assert got_buf[i] == exp5_pcg[i]
	}
	mut r_p8 := random.seeded(random.seed_from_u64(42), .pcg32_v1) or {
		assert false
		return
	}
	t8.sample_into(mut got_buf, mut r_p8) or { assert false }
	for i in 0 .. 12 {
		assert got_buf[i] == exp8_pcg[i]
	}
	mut r_x5 := random.seeded(random.seed_from_u64(42), .xoshiro256ss_v1) or {
		assert false
		return
	}
	t5.sample_into(mut got_buf, mut r_x5) or { assert false }
	for i in 0 .. 12 {
		assert got_buf[i] == exp5_xosh[i]
	}
	mut r_x8 := random.seeded(random.seed_from_u64(42), .xoshiro256ss_v1) or {
		assert false
		return
	}
	t8.sample_into(mut got_buf, mut r_x8) or { assert false }
	for i in 0 .. 12 {
		assert got_buf[i] == exp8_xosh[i]
	}

	// Summary cardinality representability boundary check.
	check_summary_cardinality(max_summary_unique_outcomes) or {
		errors.destroy_error(err)
		assert false
	}
	if _ := check_summary_cardinality(max_summary_unique_outcomes + 1) {
		assert false
	} else {
		expect_err_code(err, err_budget_exceeded)
	}

	mut c_mid := quantum.new_circuit(2, 2, clim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c_mid.destroy()
	}
	mq0 := c_mid.qubit(0) or {
		assert false
		return
	}
	mq1 := c_mid.qubit(1) or {
		assert false
		return
	}
	c_mid.h(mq0) or { assert false }
	c_mid.t(mq0) or { assert false }
	c_mid.cx(mq0, mq1) or { assert false }
	c_mid.measure(mq0, c_mid.cbit(0) or {
		assert false
		return
	}) or { assert false }
	c_mid.reset(mq0) or { assert false }
	c_mid.x(mq0) or { assert false }
	c_mid.measure(mq0, c_mid.cbit(1) or {
		assert false
		return
	}) or { assert false }
	mut s_fmid := new_simulator(SimulatorConfig{
		mode:          .statevector
		limits:        lim
		fallback:      .fail_closed
		rng_algo:      .pcg32_v1
		fusion_mode:   .local_2q
		sample_method: .cdf_binary_v1
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		s_fmid.destroy()
	}
	mut ms_fmid := s_fmid.sample(&c_mid, 32, 123) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		ms_fmid.destroy()
	}
	assert ms_fmid.shots() == 32
	// cbit 1 is always 1 (after reset + x), so outcomes are 2 (10b) or 3 (11b).
	assert ms_fmid.count_of(2) + ms_fmid.count_of(3) == 32
}

fn test_hardening_density_measure_subnormal_no_nan_corruption() {
	// BUG-9: Subnormal p_out = 1e-320 causes 1.0 / p_out == +Inf, turning zero off-diagonals
	// into 0.0 * +Inf = NaN unless inv_p finiteness is verified before mutating dm.entries.
	lim := default_test_limits()
	mut dm := new_density_matrix(1, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		dm.destroy()
	}
	dm.entries[0] = quantum.Complex{
		re: 1e-320
		im: 0.0
	}
	dm.entries[1] = quantum.complex_zero()
	dm.entries[2] = quantum.complex_zero()
	dm.entries[3] = quantum.complex_zero()

	mut rng := random.seeded(random.seed_from_u64(1), .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	if _ := dm.measure_z_projective(0, mut rng) {
		assert false, 'subnormal outcome probability with non-finite 1/p_out must fail closed'
	} else {
		expect_err_code(err, err_norm_violation)
	}
	for i in 0 .. dm.entries.len {
		assert dm.entries[i].is_finite()
	}
	assert dm.entries[0].re == 1e-320

	// Adv M5a: Materially negative diagonal [-0.25, 1.25] must fail closed atomically.
	dm.entries[0] = quantum.Complex{
		re: -0.25
		im: 0.0
	}
	dm.entries[1] = quantum.complex_zero()
	dm.entries[2] = quantum.complex_zero()
	dm.entries[3] = quantum.Complex{
		re: 1.25
		im: 0.0
	}
	if _ := dm.measure_z_projective(0, mut rng) {
		assert false, 'materially negative diagonal probability must fail closed'
	} else {
		expect_err_code(err, err_norm_violation)
	}
	assert dm.entries[0].re == -0.25 && dm.entries[3].re == 1.25

	// Adv M5b: Retained entry overflow on scaling (p_out=1e-100, off-diag/entry=1e250) must fail atomically.
	mut dm2 := new_density_matrix(2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		dm2.destroy()
	}
	for i in 0 .. dm2.entries.len {
		dm2.entries[i] = quantum.complex_zero()
	}
	dm2.entries[0] = quantum.Complex{
		re: 1e-100
		im: 0.0
	}
	dm2.entries[2] = quantum.Complex{
		re: 1e250
		im: 0.0
	}
	if _ := dm2.measure_z_projective(0, mut rng) {
		assert false, 'overflowing scaled entry in retained density block must fail atomically'
	} else {
		expect_err_code(err, err_norm_violation)
	}
	assert dm2.entries[0].re == 1e-100 && dm2.entries[2].re == 1e250

	// Adv M6 + Rev Round-2 M2: Subnormal squared norm, extreme overflow amplitudes,
	// normal-total/subnormal-outcome branch, multi-qubit discarded-branch zeroing, and NaN atomicity.
	mut sv := new_state_vector(1, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv.destroy()
	}
	sv.amps[0] = quantum.Complex{
		re: 2e-162
		im: 0.0
	}
	sv.amps[1] = quantum.complex_zero()
	out := sv.measure_z(0, mut rng) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert out == 0
	nsq := sv.norm_sq() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.abs(nsq - 1.0) < 1e-12

	// Extreme overflow amplitudes [1e200, 1e200] (total overflows f64) renormalize cleanly via scaled path.
	mut saw_zero := false
	mut saw_one := false
	for trial in 0 .. 16 {
		sv.amps[0] = quantum.Complex{
			re: 1e200
			im: 0.0
		}
		sv.amps[1] = quantum.Complex{
			re: 1e200
			im: 0.0
		}
		mut rng_t := random.seeded(random.seed_from_u64(u64(trial + 10)), .xoshiro256ss_v1) or {
			errors.destroy_error(err)
			assert false
			return
		}
		o := sv.measure_z(0, mut rng_t) or {
			errors.destroy_error(err)
			assert false
			return
		}
		if o == 0 {
			saw_zero = true
		} else {
			saw_one = true
		}
		n2 := sv.norm_sq() or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert math.abs(n2 - 1.0) < 1e-12
	}
	assert saw_zero && saw_one

	// Normal total with subnormal selected branch: p0 = 2*(1.5e-154)^2 ~= 4.5e-308 (normal),
	// p1 = 2*(1e-154)^2 ~= 2.0e-308 < min_normal_prob (subnormal); exercise actual measure_z dispatch on outcome 1.
	mut sv2 := new_state_vector(2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv2.destroy()
	}
	mut hit_subnormal_outcome1 := false
	for seed_i in 1 .. 33 {
		sv2.amps[0] = quantum.Complex{
			re: 1.5e-154
			im: 0.0
		}
		sv2.amps[1] = quantum.Complex{
			re: 1.0e-154
			im: 0.0
		}
		sv2.amps[2] = quantum.Complex{
			re: 1.5e-154
			im: 0.0
		}
		sv2.amps[3] = quantum.Complex{
			re: 1.0e-154
			im: 0.0
		}
		mut rng_sub := random.seeded(random.seed_from_u64(u64(seed_i)), .xoshiro256ss_v1) or {
			errors.destroy_error(err)
			assert false
			return
		}
		o_sub := sv2.measure_z(0, mut rng_sub) or {
			errors.destroy_error(err)
			assert false
			return
		}
		if o_sub == 1 {
			hit_subnormal_outcome1 = true
			assert sv2.amps[0].re == 0.0 && sv2.amps[2].re == 0.0
			nsq2 := sv2.norm_sq() or {
				errors.destroy_error(err)
				assert false
				return
			}
			assert math.abs(nsq2 - 1.0) < 1e-12
			break
		}
	}
	assert hit_subnormal_outcome1

	// NaN amplitude in StateVector fails closed atomically without mutating amplitudes.
	sv.amps[0] = quantum.Complex{
		re: math.nan()
		im: 0.0
	}
	sv.amps[1] = quantum.Complex{
		re: 1.0
		im: 0.0
	}
	if _ := sv.measure_z(0, mut rng) {
		assert false, 'NaN amplitude must fail closed'
	} else {
		expect_err_code(err, err_norm_violation)
	}
	assert math.is_nan(sv.amps[0].re) && sv.amps[1].re == 1.0

	// Adv Round-2 M3 + Round-3 L2: Diagonal [0.25, 0.75, -5e-13, 0] passes global relative check
	// (-5e-13 >= -1e-12 * 1.0), but when outcome 0 (p_out=0.25) is drawn, the retained-branch check
	// (-5e-13 < -1e-12 * 0.25 = -2.5e-13) rejects atomically leaving dm2 untouched.
	mut hit_retained_neg := false
	for seed_i in 1 .. 33 {
		for i in 0 .. dm2.entries.len {
			dm2.entries[i] = quantum.complex_zero()
		}
		dm2.entries[0] = quantum.Complex{
			re: 0.25
			im: 0.0
		}
		dm2.entries[5] = quantum.Complex{
			re: 0.75
			im: 0.0
		}
		dm2.entries[10] = quantum.Complex{
			re: -5e-13
			im: 0.0
		}
		mut rng_d := random.seeded(random.seed_from_u64(u64(seed_i)), .xoshiro256ss_v1) or {
			errors.destroy_error(err)
			assert false
			return
		}
		if _ := dm2.measure_z_projective(0, mut rng_d) {
			// Outcome 1 (p_out = 0.75, retained entries [0.75, 0]) legitimately succeeded.
			continue
		} else {
			expect_err_code(err, err_norm_violation)
			assert dm2.entries[0].re == 0.25 && dm2.entries[5].re == 0.75
				&& dm2.entries[10].re == -5e-13
			hit_retained_neg = true
			break
		}
	}
	assert hit_retained_neg

	// Negligible negative roundoff on retained diagonal (-1e-16 vs p_out=1.0) clamps to 0.0 on collapse.
	for i in 0 .. dm2.entries.len {
		dm2.entries[i] = quantum.complex_zero()
	}
	dm2.entries[0] = quantum.Complex{
		re: 1.0
		im: 0.0
	}
	dm2.entries[10] = quantum.Complex{
		re: -1e-16
		im: 0.0
	}
	out_dm := dm2.measure_z_projective(0, mut rng) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert out_dm == 0 && dm2.entries[10].re == 0.0
	tr_dm := dm2.trace() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.abs(tr_dm.re - 1.0) < 1e-12
}
