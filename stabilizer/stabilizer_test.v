module stabilizer

import base.errors
import collections.bitset
import kernels.random
import quantum

fn expect_err_code(err IError, expected int) {
	code := errors.code_of(err)
	errors.destroy_error(err)
	assert code == expected
}

fn make_rng(seed u64) random.Rng {
	return random.seeded(random.seed_from_u64(seed), .pcg32_v1) or {
		errors.destroy_error(err)
		panic('unexpected rng failure')
	}
}

fn h_measure_z(mut t Tableau, q int, mut rng random.Rng) u8 {
	return t.measure_z(q, mut rng) or {
		errors.destroy_error(err)
		u8(9)
	}
}

fn h_measure_z_flip(f &PauliFrame, q int) bool {
	return f.measure_z_flip(q) or {
		errors.destroy_error(err)
		false
	}
}

fn h_det_eval(d &Detector, meas []u8) bool {
	return d.evaluate(meas) or {
		errors.destroy_error(err)
		false
	}
}

fn h_syn_trig(s &Syndrome, idx int) bool {
	return s.is_triggered(idx) or {
		errors.destroy_error(err)
		false
	}
}

fn h_bs_test(b &bitset.BitSet, idx int) bool {
	return b.test(idx) or {
		errors.destroy_error(err)
		false
	}
}

fn h_batch_det(b &ShotBatch, s int, det int) bool {
	return b.detector_at(s, det) or {
		errors.destroy_error(err)
		false
	}
}

fn test_tableau_limits_and_init() {
	z := TableauLimits{}
	if _ := z.validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	neg := TableauLimits{
		max_qubits: -1
		max_shots:  10
	}
	if _ := neg.validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	lim := TableauLimits{
		max_qubits: 128
		max_shots:  1024
	}
	if _ := new_tableau(0, lim) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := new_tableau(129, lim) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}

	// Multi-word tableau (70 qubits > 64)
	mut t := new_tableau(70, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert t.is_valid()
	assert t.num_qubits() == 70
	assert t.check_commutation()

	mut rng := make_rng(1)
	t.apply_gate(quantum.Operation{
		kind: .h
		q0:   0
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	t.apply_gate(quantum.Operation{
		kind: .cx
		q0:   0
		q1:   69
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert t.check_commutation()
	m0 := h_measure_z(mut t, 0, mut rng)
	m69 := h_measure_z(mut t, 69, mut rng)
	assert m0 == m69 && (m0 == 0 || m0 == 1)
	assert t.check_commutation()

	t.destroy()
	assert !t.is_valid()
	t.destroy()
}

fn test_tableau_deterministic_phases_and_gates() {
	lim := TableauLimits{
		max_qubits: 8
		max_shots:  64
	}
	mut t := new_tableau(2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		t.destroy()
	}
	mut rng := make_rng(42)

	// H; Z; H |0> = |1>
	t.apply_gate(quantum.Operation{ kind: .h, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .z, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .h, q0: 0 }) or { assert false }
	assert h_measure_z(mut t, 0, mut rng) == 1

	// H; S; S; H |0> = |1>
	t.reset() or { assert false }
	t.apply_gate(quantum.Operation{ kind: .h, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .s, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .s, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .h, q0: 0 }) or { assert false }
	assert h_measure_z(mut t, 0, mut rng) == 1

	// Y |0> = i|1>, SX; SX |0> = |1>, SWAP(0,1) moves |10> -> |01>
	t.reset() or { assert false }
	t.apply_gate(quantum.Operation{ kind: .y, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .swap, q0: 0, q1: 1 }) or { assert false }
	assert h_measure_z(mut t, 0, mut rng) == 0
	assert h_measure_z(mut t, 1, mut rng) == 1

	t.reset() or { assert false }
	t.apply_gate(quantum.Operation{ kind: .sx, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .sx, q0: 0 }) or { assert false }
	assert h_measure_z(mut t, 0, mut rng) == 1

	// CY(0,1) on |10> -> i|11>
	t.reset() or { assert false }
	t.apply_gate(quantum.Operation{ kind: .x, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .cy, q0: 0, q1: 1 }) or { assert false }
	assert h_measure_z(mut t, 0, mut rng) == 1
	assert h_measure_z(mut t, 1, mut rng) == 1
}

fn test_tableau_apply_circuit_atomic_rejection_and_reset() {
	clim := quantum.preset_circuit_limits(4, 16) or {
		assert false
		return
	}
	tlim := TableauLimits{
		max_qubits: 4
		max_shots:  16
	}
	mut t := new_tableau(2, tlim) or {
		assert false
		return
	}
	defer {
		t.destroy()
	}
	mut rng := make_rng(99)

	// Non-Clifford T after valid H must fail atomically with err_non_clifford_gate.
	mut c_t := quantum.new_circuit(2, 1, clim) or {
		assert false
		return
	}
	defer {
		c_t.destroy()
	}
	q0 := c_t.qubit(0) or {
		assert false
		return
	}
	c0 := c_t.cbit(0) or {
		assert false
		return
	}
	c_t.h(q0) or { assert false }
	c_t.t(q0) or { assert false }
	if _ := t.apply_circuit(&c_t, mut rng) {
		assert false
	} else {
		expect_err_code(err, err_non_clifford_gate)
	}
	// State must still be |00>.
	assert h_measure_z(mut t, 0, mut rng) == 0

	// Non-Z basis measurement must fail atomically with err_unsupported_basis.
	mut c_mx := quantum.new_circuit(2, 1, clim) or {
		assert false
		return
	}
	defer {
		c_mx.destroy()
	}
	xq0 := c_mx.qubit(0) or {
		assert false
		return
	}
	xc0 := c_mx.cbit(0) or {
		assert false
		return
	}
	c_mx.h(xq0) or { assert false }
	c_mx.measure_in_basis(xq0, xc0, .x) or { assert false }
	if _ := t.apply_circuit(&c_mx, mut rng) {
		assert false
	} else {
		expect_err_code(err, err_unsupported_basis)
	}
	assert h_measure_z(mut t, 0, mut rng) == 0

	// Valid circuit with X, barrier, reset, H, S, Sdg, measure -> deterministic 0.
	mut c_ok := quantum.new_circuit(2, 1, clim) or {
		assert false
		return
	}
	defer {
		c_ok.destroy()
	}
	oq0 := c_ok.qubit(0) or {
		assert false
		return
	}
	oc0 := c_ok.cbit(0) or {
		assert false
		return
	}
	c_ok.x(oq0) or { assert false }
	c_ok.barrier(oq0) or { assert false }
	c_ok.reset(oq0) or { assert false }
	c_ok.measure(oq0, oc0) or { assert false }
	mut res := t.apply_circuit(&c_ok, mut rng) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		unsafe {
			res.free()
		}
	}
	assert res.len == 1 && res[0] == 0
	_ = c0
}

fn test_pauli_frame_propagation_and_errors() {
	lim := TableauLimits{
		max_qubits: 70
		max_shots:  16
	}
	mut f := new_pauli_frame(70, lim) or {
		assert false
		return
	}
	assert f.is_valid()
	assert f.num_qubits() == 70
	assert f.x_weight() == 0 && f.z_weight() == 0

	if _ := f.inject_error(0, .unset) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := f.inject_error(70, .x) {
		assert false
	} else {
		expect_err_code(err, err_out_of_bounds)
	}

	f.inject_error(0, .x) or { assert false }
	f.apply_gate(quantum.Operation{ kind: .cx, q0: 0, q1: 69 }) or { assert false }
	f.apply_gate(quantum.Operation{ kind: .h, q0: 69 }) or { assert false }
	assert f.x_weight() == 1
	assert f.z_weight() == 1
	assert h_measure_z_flip(&f, 0) == true
	assert h_measure_z_flip(&f, 69) == false

	f.clear()
	assert f.x_weight() == 0 && f.z_weight() == 0

	f.destroy()
	assert !f.is_valid()
	f.destroy()
}

fn test_detector_and_syndrome_and_shot_batch() {
	// Detector validation
	mut empty_t := []int{}
	defer {
		unsafe {
			empty_t.free()
		}
	}
	if _ := new_detector(empty_t, 0.0, 0.0, 0.0) {
		assert false
	} else {
		expect_err_code(err, err_invalid_detector)
	}
	mut dup_t := [0, 0]
	defer {
		unsafe {
			dup_t.free()
		}
	}
	if _ := new_detector(dup_t, 0.0, 0.0, 0.0) {
		assert false
	} else {
		expect_err_code(err, err_invalid_detector)
	}
	mut neg_t := [-1]
	defer {
		unsafe {
			neg_t.free()
		}
	}
	if _ := new_detector(neg_t, 0.0, 0.0, 0.0) {
		assert false
	} else {
		expect_err_code(err, err_invalid_detector)
	}

	mut d_targets := [0, 1]
	defer {
		unsafe {
			d_targets.free()
		}
	}
	mut d := new_detector(d_targets, 1.5, 2.5, 3.0) or {
		assert false
		return
	}
	assert d.is_valid()
	assert d.coord_x() == 1.5 && d.coord_y() == 2.5 && d.coord_t() == 3.0
	assert d.target_count() == 2
	mut m10 := [u8(1), u8(0)]
	mut m11 := [u8(1), u8(1)]
	defer {
		unsafe {
			m10.free()
			m11.free()
		}
	}
	assert h_det_eval(&d, m10) == true
	assert h_det_eval(&d, m11) == false

	// Syndrome + copy_bits_into
	mut syn := new_syndrome(4) or {
		assert false
		return
	}
	syn.set_triggered(1, true) or { assert false }
	syn.set_triggered(3, true) or { assert false }
	assert syn.len() == 4 && syn.weight() == 2
	assert h_syn_trig(&syn, 1) == true
	assert h_syn_trig(&syn, 2) == false

	mut dst := bitset.new_bit_set(4) or {
		assert false
		return
	}
	defer {
		dst.destroy()
	}
	dst.set(0) or { assert false }
	dst.set(2) or { assert false }
	syn.copy_bits_into(mut dst) or { assert false }
	assert h_bs_test(&dst, 0) == false
	assert h_bs_test(&dst, 1) == true
	assert h_bs_test(&dst, 2) == false
	assert h_bs_test(&dst, 3) == true

	mut syn_clone := syn.clone() or {
		assert false
		return
	}
	assert syn_clone.weight() == 2
	syn_clone.destroy()
	syn.destroy()
	syn.destroy()

	// ShotBatch with 0 detectors: syndrome_at must fail with err_out_of_bounds
	clim := quantum.preset_circuit_limits(2, 8) or {
		assert false
		return
	}
	mut c := quantum.new_circuit(2, 2, clim) or {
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
	c0 := c.cbit(0) or {
		assert false
		return
	}
	c1 := c.cbit(1) or {
		assert false
		return
	}
	c.h(q0) or { assert false }
	c.cx(q0, q1) or { assert false }
	c.x(q1) or { assert false }
	c.measure(q0, c0) or { assert false }
	c.measure(q1, c1) or { assert false }

	tlim := TableauLimits{
		max_qubits: 4
		max_shots:  32
	}
	mut batch_empty := sample_circuit(&c, []Detector{}, 8, 77, .pcg32_v1, tlim) or {
		assert false
		return
	}
	if _ := batch_empty.syndrome_at(0) {
		assert false
	} else {
		expect_err_code(err, err_out_of_bounds)
	}
	batch_empty.destroy()
	batch_empty.destroy()

	mut dets := []Detector{cap: 1}
	unsafe {
		dets.flags.set(.noslices)
	}
	dets << d
	mut batch := sample_circuit(&c, dets, 16, 77, .pcg32_v1, tlim) or {
		assert false
		return
	}
	assert batch.is_valid()
	assert batch.shots() == 16
	assert batch.num_cbits() == 2
	assert batch.num_detectors() == 1
	assert batch.seed() == 77
	for s in 0 .. 16 {
		assert h_batch_det(&batch, s, 0) == true
		mut s_syn := batch.syndrome_at(s) or {
			assert false
			return
		}
		assert s_syn.weight() == 1
		s_syn.destroy()
	}
	batch.destroy()
	d.destroy()
	d.destroy()
	unsafe {
		dets.free()
	}
}
