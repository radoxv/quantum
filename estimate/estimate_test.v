module estimate

import base.errors
import math
import quantum

fn expect_err_code(err IError, expected_code int) {
	code := errors.code_of(err)
	errors.destroy_error(err)
	assert code == expected_code
}

fn default_test_assumptions() Assumptions {
	return new_assumptions(AssumptionsConfig{
		version:                   'test-v1'
		rotation_synthesis_factor: 3.0
		routing_overhead_factor:   1.5
		sensitivity_delta_rel:     0.1
	}) or {
		errors.destroy_error(err)
		panic('unexpected assumptions error')
	}
}

fn default_test_budget() ErrorBudget {
	return ErrorBudget{
		total:     0.01
		logical:   0.004
		t_states:  0.003
		rotations: 0.003
	}
}

fn default_test_model(scheme QecScheme) PhysicalModel {
	return PhysicalModel{
		scheme:                     scheme
		physical_error_rate:        0.001
		threshold_error_rate:       0.01
		cycle_time_ns:              1000
		prefactor:                  0.1
		magic_state_factory_qubits: 1200
		magic_state_factory_cycles: 15
	}
}

fn test_is_hardware_forecast_false() {
	assert !is_hardware_forecast()
}

fn test_extract_logical_resources_and_t_depth() {
	lim := quantum.preset_circuit_limits(4, 32) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c := quantum.new_circuit(2, 1, lim) or {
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
	q1 := c.qubit(1) or {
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
	c.t(q0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.cx(q0, q1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.tdg(q1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.rx(q0, 0.5) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.barrier(q0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.measure(q0, c0) or {
		errors.destroy_error(err)
		assert false
		return
	}

	lr := extract_logical_resources(&c) or {
		errors.destroy_error(err)
		assert false
		return
	}
	lr.validate() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert lr.logical_qubits == 2
	assert lr.t_count == 2
	assert lr.clifford_count == 2
	assert lr.rotation_count == 1
	assert lr.measurement_count == 1
	assert lr.t_depth == 2
	assert lr.total_depth == 5

	zero_c := quantum.Circuit{}
	if _ := extract_logical_resources(&zero_c) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
}

fn test_validation_rejections() {
	// LogicalResources
	if _ := (LogicalResources{
		logical_qubits: 0
		total_depth:    1
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (LogicalResources{
		logical_qubits: 2
		t_depth:        5
		total_depth:    4
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	// ErrorBudget
	if _ := (ErrorBudget{
		total:     math.nan()
		logical:   0.001
		t_states:  0.001
		rotations: 0.001
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_non_finite_param)
	}
	if _ := (ErrorBudget{
		total:     0.01
		logical:   0.005
		t_states:  0.004
		rotations: 0.002
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_budget)
	}
	if _ := (ErrorBudget{
		total:     1.0
		logical:   0.1
		t_states:  0.1
		rotations: 0.1
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_budget)
	}

	// PhysicalModel
	if _ := (PhysicalModel{}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (PhysicalModel{
		scheme:                     .surface_code_planar
		physical_error_rate:        math.inf(1)
		threshold_error_rate:       0.01
		cycle_time_ns:              1000
		prefactor:                  0.1
		magic_state_factory_qubits: 100
		magic_state_factory_cycles: 10
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_non_finite_param)
	}
	if _ := (PhysicalModel{
		scheme:                     .surface_code_planar
		physical_error_rate:        0.01
		threshold_error_rate:       0.01
		cycle_time_ns:              1000
		prefactor:                  0.1
		magic_state_factory_qubits: 100
		magic_state_factory_cycles: 10
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_above_threshold)
	}

	// AssumptionsConfig & Assumptions lifecycle
	if _ := new_assumptions(AssumptionsConfig{
		version:                   'v1'
		rotation_synthesis_factor: math.nan()
		routing_overhead_factor:   1.2
		sensitivity_delta_rel:     0.1
	}) {
		assert false
	} else {
		expect_err_code(err, err_non_finite_param)
	}
	if _ := new_assumptions(AssumptionsConfig{
		version:                   ''
		rotation_synthesis_factor: 3.0
		routing_overhead_factor:   1.2
		sensitivity_delta_rel:     0.1
	}) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := new_assumptions(AssumptionsConfig{
		version:                   'v1'
		rotation_synthesis_factor: 3.0
		routing_overhead_factor:   0.9
		sensitivity_delta_rel:     0.1
	}) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := new_assumptions(AssumptionsConfig{
		version:                   'v1'
		rotation_synthesis_factor: 3.0
		routing_overhead_factor:   1.2
		sensitivity_delta_rel:     0.5
	}) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
}

fn test_assumptions_and_estimate_lifecycle() {
	mut a := default_test_assumptions()
	assert a.is_valid()
	assert a.version() == 'test-v1'
	assert a.rotation_synthesis_factor() == 3.0
	assert a.routing_overhead_factor() == 1.5
	assert a.sensitivity_delta_rel() == 0.1
	a.validate() or {
		errors.destroy_error(err)
		assert false
		return
	}

	logical := LogicalResources{
		logical_qubits: 10
		t_count:        100
		clifford_count: 50
		rotation_count: 10
		t_depth:        20
		total_depth:    60
	}
	budget := default_test_budget()
	model := default_test_model(.surface_code_planar)

	mut est := estimate_resources(logical, budget, model, &a) or {
		errors.destroy_error(err)
		a.destroy()
		assert false
		return
	}
	assert est.is_valid()
	assert est.code_distance >= 3 && est.code_distance % 2 == 1
	assert est.logical_qubits == 10
	assert est.physical_qubits_per_logical == u64(2) * u64(est.code_distance) * u64(est.code_distance)
	assert est.total_t_states > 100
	assert est.physical_qubits.is_valid()
	assert est.runtime_ns.is_valid()
	assert est.physical_qubit_cost.kind() == .estimated
	assert est.assumptions_version() == 'test-v1'
	assert math.is_finite(est.sensitivity_d_qubits_dp)

	est.destroy()
	assert !est.is_valid()
	est.destroy()

	a.destroy()
	assert !a.is_valid()
	a.destroy()

	if _ := a.validate() {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
	if _ := estimate_resources(logical, budget, model, &a) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
}

fn test_zero_t_and_rotations_and_floquet_and_distance_limit() {
	mut a := default_test_assumptions()
	defer {
		a.destroy()
	}
	budget := default_test_budget()
	// Zero T-states and zero rotations -> 0 factory qubits/cycles
	clifford_only := LogicalResources{
		logical_qubits: 4
		clifford_count: 20
		total_depth:    10
	}
	planar := default_test_model(.surface_code_planar)
	floquet := default_test_model(.floquet_honeycomb)
	mut ep := estimate_resources(clifford_only, budget, planar, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		ep.destroy()
	}
	mut ef := estimate_resources(clifford_only, budget, floquet, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		ef.destroy()
	}
	assert ep.total_t_states == 0
	assert ef.total_t_states == 0
	assert ef.code_distance == ep.code_distance
	assert ef.physical_qubits_per_logical == ep.physical_qubits_per_logical * 2
	assert ef.runtime_ns.nominal == ep.runtime_ns.nominal * 3.0

	// Distance ceiling exceeded
	impossible_model := PhysicalModel{
		scheme:                     .surface_code_planar
		physical_error_rate:        0.009999
		threshold_error_rate:       0.01
		cycle_time_ns:              1000
		prefactor:                  1.0
		magic_state_factory_qubits: 100
		magic_state_factory_cycles: 10
	}
	tiny_budget := ErrorBudget{
		total:     0.01
		logical:   1e-15
		t_states:  1e-4
		rotations: 1e-4
	}
	if _ := estimate_resources(LogicalResources{
		logical_qubits: 100
		t_count:        1000
		total_depth:    1000
	}, tiny_budget, impossible_model, &a) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
}

fn test_estimate_circuit_end_to_end() {
	lim := quantum.preset_circuit_limits(4, 16) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c := quantum.new_circuit(2, 1, lim) or {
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
	q1 := c.qubit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.h(q0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.t(q0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.cx(q0, q1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut a := default_test_assumptions()
	defer {
		a.destroy()
	}
	mut est := estimate_circuit(&c, default_test_budget(), default_test_model(.surface_code_planar),
		&a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		est.destroy()
	}
	assert est.is_valid()
	assert est.total_t_states == 1
	assert est.logical_qubits == 2
}

fn test_toffoli_decomposition_t_count_and_factory() {
	lim := quantum.preset_circuit_limits(4, 16) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c := quantum.new_circuit(3, 0, lim) or {
		errors.destroy_error(err)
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
	c.ccx(q0, q1, q2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	lr := extract_logical_resources(&c) or {
		errors.destroy_error(err)
		assert false
		return
	}
	lr.validate() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert lr.t_count == 7
	assert lr.clifford_count == 8
	assert lr.t_depth == 4

	mut a := default_test_assumptions()
	defer {
		a.destroy()
	}
	mut est := estimate_circuit(&c, default_test_budget(), default_test_model(.surface_code_planar),
		&a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		est.destroy()
	}
	assert est.total_t_states == 7
	data_qubits := math.ceil(f64(est.logical_qubits) * f64(est.physical_qubits_per_logical) * a.routing_overhead_factor())
	assert est.physical_qubits.nominal > data_qubits
}

fn test_nominal_surface_code_exact_distance_and_qubits() {
	mut a := default_test_assumptions()
	defer {
		a.destroy()
	}
	logical := LogicalResources{
		logical_qubits: 10
		t_count:        100
		clifford_count: 200
		total_depth:    50
	}
	budget := ErrorBudget{
		total:     0.01
		logical:   0.004
		t_states:  0.003
		rotations: 0.003
	}
	model := PhysicalModel{
		scheme:                     .surface_code_planar
		physical_error_rate:        0.001
		threshold_error_rate:       0.01
		cycle_time_ns:              1000
		prefactor:                  0.1
		magic_state_factory_qubits: 2000
		magic_state_factory_cycles: 20
	}
	mut est := estimate_resources(logical, budget, model, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		est.destroy()
	}
	assert est.code_distance == 11
	assert math.abs(est.physical_qubits.nominal - 11630.0) < 1e-12
	assert est.physical_qubits.low <= est.physical_qubits.nominal
		&& est.physical_qubits.nominal <= est.physical_qubits.high
}

fn test_hardening_eval_underflow_and_budget_ratio_overflow() {
	mut a := default_test_assumptions()
	defer {
		a.destroy()
	}

	// BUG-8a: math.pow(1e-8, 41) = 1e-328 underflows to 0.0 while coeff = 1e6*d*1e300 is finite;
	// true error at d=81 is 8.1e-21 >> 1e-100, requiring d >= 103.
	logical_uf := LogicalResources{
		logical_qubits: 1000
		total_depth:    1000
	}
	budget_uf := ErrorBudget{
		total:     1e-90
		logical:   1e-100
		t_states:  1e-100
		rotations: 1e-100
	}
	model_uf := PhysicalModel{
		scheme:                     .surface_code_planar
		physical_error_rate:        1e-10
		threshold_error_rate:       0.01
		cycle_time_ns:              1000
		prefactor:                  1e300
		magic_state_factory_qubits: 100
		magic_state_factory_cycles: 10
	}
	mut est_uf := estimate_resources(logical_uf, budget_uf, model_uf, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		est_uf.destroy()
	}
	assert est_uf.code_distance == 103

	// Adv H1: Nonzero subnormal pow (p=1.3e-162, p_th=0.5 => (2.6e-162)^2 rounds down ~30%);
	// true d=3 error is 2.028e-23 > budget 1.7e-23, so d=5 is required.
	mut est_sub := estimate_resources(LogicalResources{
		logical_qubits: 1
		total_depth:    1
	}, ErrorBudget{
		total:     1e-20
		logical:   1.7e-23
		t_states:  1e-24
		rotations: 1e-24
	}, PhysicalModel{
		scheme:                     .surface_code_planar
		physical_error_rate:        1.3e-162
		threshold_error_rate:       0.5
		cycle_time_ns:              1000
		prefactor:                  1e300
		magic_state_factory_qubits: 100
		magic_state_factory_cycles: 10
	}, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		est_sub.destroy()
	}
	assert est_sub.code_distance == 5

	// BUG-8b + Rev M2: Pin exact total_t_states == 3_100_000_000 and exact 262 factory rounds.
	logical_rot := LogicalResources{
		logical_qubits: 4
		rotation_count: 1_000_000
		total_depth:    1000
	}
	budget_rot := ErrorBudget{
		total:     1e-5
		logical:   1e-6
		t_states:  1e-305
		rotations: 1e-305
	}
	model_rot := default_test_model(.surface_code_planar)
	mut est_rot := estimate_resources(logical_rot, budget_rot, model_rot, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		est_rot.destroy()
	}
	assert est_rot.is_valid()
	assert est_rot.total_t_states == 3_100_000_000
	expected_data := math.ceil(f64(est_rot.logical_qubits) * f64(est_rot.physical_qubits_per_logical) * a.routing_overhead_factor())
	expected_factory := f64(u64(262) * model_rot.magic_state_factory_qubits)
	assert math.abs(est_rot.physical_qubits.nominal - (expected_data + expected_factory)) < 1e-9

	// Adv M4 + Round-2 M2: Exact boundary check for factory_rounds including 64-bit u64 count > 2^53.
	b_exact := math.ldexp(1.0, -1024)
	b_below := math.nextafter(b_exact, 0.0)
	assert exact_factory_rounds(1, b_exact) or {
		errors.destroy_error(err)
		assert false
		return
	} == 256
	assert exact_factory_rounds(1, b_below) or {
		errors.destroy_error(err)
		assert false
		return
	} == 257
	assert exact_factory_rounds(u64(1) << 53, 0.125) or {
		errors.destroy_error(err)
		assert false
		return
	} == 14
	assert exact_factory_rounds((u64(1) << 53) + 1, 0.125) or {
		errors.destroy_error(err)
		assert false
		return
	} == 15

	// Adv Round-2 M1: Exact rotation synthesis ceiling when budget = nextafter(1/16, 0).
	rot_b_exact := 1.0 / 16.0
	rot_b_below := math.nextafter(rot_b_exact, 0.0)
	assert exact_per_rot_t_states(1, rot_b_exact, 3.0) or {
		errors.destroy_error(err)
		assert false
		return
	} == 12
	assert exact_per_rot_t_states(1, rot_b_below, 3.0) or {
		errors.destroy_error(err)
		assert false
		return
	} == 13

	// Adv Round-2 H2: Strict monotonicity across the 2^-512 subnormal-power boundary
	// (no direct/log switching discontinuity).
	p_hi := math.ldexp(1.0, -512)
	p_lo := math.nextafter(p_hi, 0.0)
	b_mono := 3.0 * math.ldexp(1.0, -1022)
	mono_logical := LogicalResources{
		logical_qubits: 1
		total_depth:    1
	}
	mono_budget := ErrorBudget{
		total:     1e-10
		logical:   b_mono
		t_states:  1e-20
		rotations: 1e-20
	}
	m_hi := PhysicalModel{
		scheme:                     .surface_code_planar
		physical_error_rate:        p_hi
		threshold_error_rate:       0.5
		cycle_time_ns:              1000
		prefactor:                  1.0
		magic_state_factory_qubits: 100
		magic_state_factory_cycles: 10
	}
	m_lo := PhysicalModel{
		scheme:                     .surface_code_planar
		physical_error_rate:        p_lo
		threshold_error_rate:       0.5
		cycle_time_ns:              1000
		prefactor:                  1.0
		magic_state_factory_qubits: 100
		magic_state_factory_cycles: 10
	}
	mut est_hi := estimate_resources(mono_logical, mono_budget, m_hi, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		est_hi.destroy()
	}
	mut est_lo := estimate_resources(mono_logical, mono_budget, m_lo, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		est_lo.destroy()
	}
	assert est_hi.code_distance == 3
	assert est_lo.code_distance == 3

	// Adv Round-3 M1: Exact dyadic equality at d=3 (1 * 1 * 3 * (225/4096) * ((1/1024)/(15/1024))^2 == 3/4096)
	// must select d=3 via exact cross-multiplied dyadic comparison (not d=5 from 1/15 division rounding).
	mut est_eq := estimate_resources(LogicalResources{
		logical_qubits: 1
		total_depth:    1
	}, ErrorBudget{
		total:     0.01
		logical:   3.0 / 4096.0
		t_states:  1e-4
		rotations: 1e-4
	}, PhysicalModel{
		scheme:                     .surface_code_planar
		physical_error_rate:        1.0 / 1024.0
		threshold_error_rate:       15.0 / 1024.0
		cycle_time_ns:              1000
		prefactor:                  225.0 / 4096.0
		magic_state_factory_qubits: 100
		magic_state_factory_cycles: 10
	}, &a) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		est_eq.destroy()
	}
	assert est_eq.code_distance == 3

	// Adv Round-3 M2 + Round-4 M1: Exact integer limb conversion before ceiling for >53-bit
	// and near-max_u64 rotation synthesis counts (including sh == 2^64 with negative sl).
	rf_big := f64((u64(1) << 52) + 3)
	assert exact_per_rot_t_states(1, 0.125, rf_big) or {
		errors.destroy_error(err)
		assert false
		return
	} == u64(13510798882111497)
	assert exact_per_rot_t_states(1, 0.125, 6148914691236516864.0) or {
		errors.destroy_error(err)
		assert false
		return
	} == u64(18446744073709550592)
	assert dd_ceil_to_u64(18446744073709551616.0, -1.0) or {
		errors.destroy_error(err)
		assert false
		return
	} == max_u64
	if _ := dd_ceil_to_u64(18446744073709551616.0, -0.5) {
		assert false, 'ceil(2^64 - 0.5) == 2^64 must fail with err_limit_exceeded'
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	if _ := dd_ceil_to_u64(18446744073709551616.0, 0.0) {
		assert false, '2^64 must fail with err_limit_exceeded'
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	// Rev Round-4 L2: negative low-limb correction and differing top-bit path in big_le_shifted.
	assert dd_ceil_to_u64(f64(u64(1) << 54), -3.0) or {
		errors.destroy_error(err)
		assert false
		return
	} == (u64(1) << 54) - 3
	mut b_small := big_from_u64(3)
	mut b_large := big_from_u64(100)
	defer {
		unsafe {
			b_small.free()
			b_large.free()
		}
	}
	assert big_le_shifted(b_small, 0, b_large, 0)
	assert !big_le_shifted(b_large, 0, b_small, 0)
}
