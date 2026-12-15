module sim

import base.errors
import base.resources
import kernels.random
import math
import quantum
import quantum.noise

fn law_limits() SimLimits {
	return SimLimits{
		max_statevector_qubits: 10
		max_density_qubits:     5
		max_memory_bytes:       resources.finite_limit(32 * 1024 * 1024)
		max_shots:              2048
		norm_tolerance:         1e-9
	}
}

fn test_law_unitaries_preserve_norm_and_born_sum() {
	lim := law_limits()
	mut sv := new_state_vector(3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv.destroy()
	}
	mut ops := [
		quantum.Operation{
			kind: .h
			q0:   0
		},
		quantum.Operation{
			kind:  .rx
			q0:    1
			theta: 0.7
		},
		quantum.Operation{
			kind:  .u3
			q0:    2
			theta: 1.1
			phi:   0.3
			lam:   -0.5
		},
		quantum.Operation{
			kind: .cx
			q0:   0
			q1:   1
		},
		quantum.Operation{
			kind: .cy
			q0:   1
			q1:   2
		},
		quantum.Operation{
			kind: .cz
			q0:   0
			q1:   2
		},
		quantum.Operation{
			kind: .swap
			q0:   0
			q1:   2
		},
		quantum.Operation{
			kind: .ccx
			q0:   0
			q1:   1
			q2:   2
		},
	]
	defer {
		unsafe {
			ops.free()
		}
	}
	for op in ops {
		sv.apply_gate(op) or {
			errors.destroy_error(err)
			assert false
			return
		}
		_ = sv.check_normalized(1e-11) or {
			errors.destroy_error(err)
			assert false
			return
		}
	}
	mut probs := []f64{len: sv.dim()}
	probs.flags.set(.noslices)
	defer {
		unsafe {
			probs.free()
		}
	}
	n := sv.probabilities_into(mut probs) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert n == 8
	mut sum := 0.0
	for p in probs {
		assert p >= 0.0
		sum += p
	}
	assert math.abs(sum - 1.0) < 1e-11
}

fn test_law_density_matrix_cptp_invariants() {
	lim := law_limits()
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
	c.cx(q0, q1) or {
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
	ch := noise.amplitude_damping(0.2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	nm.set_single_qubit_channel(ch) or {
		errors.destroy_error(err)
		assert false
		return
	}
	nm.set_two_qubit_depolarizing(0.1) or {
		errors.destroy_error(err)
		assert false
		return
	}

	mut dm := new_density_matrix(2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		dm.destroy()
	}
	dm.apply_circuit_noisy(&c, &nm) or {
		errors.destroy_error(err)
		assert false
		return
	}
	tr := dm.trace() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.abs(tr.re - 1.0) < 1e-11
	assert math.abs(tr.im) < 1e-11
	assert law_is_hermitian(&dm, 1e-11)
	pur := dm.purity() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert pur >= 0.25 - 1e-11 && pur <= 1.0 + 1e-11
}

fn law_is_hermitian(dm &DensityMatrix, tol f64) bool {
	return dm.is_hermitian(tol) or {
		errors.destroy_error(err)
		false
	}
}

fn test_law_deterministic_seeded_sampling() {
	lim := law_limits()
	clim := quantum.preset_circuit_limits(2, 8) or {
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
	c1 := c.cbit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.h(q0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.cx(q0, q1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.measure(q0, c0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.measure(q1, c1) or {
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
	mut m1 := s.sample(&c, 256, 12345) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		m1.destroy()
	}
	mut m2 := s.sample(&c, 256, 12345) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		m2.destroy()
	}
	assert m1.unique_outcomes() == m2.unique_outcomes()
	for i in 0 .. m1.unique_outcomes() {
		o1 := m1.outcome_at(i) or {
			errors.destroy_error(err)
			assert false
			return
		}
		o2 := m2.outcome_at(i) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert o1.bitstring == o2.bitstring && o1.count == o2.count
	}
}

fn law_assert_dm_matches_sv(dm &DensityMatrix, sv &StateVector, tol f64) {
	dim := sv.dim()
	assert dm.dim() == dim
	for r in 0 .. dim {
		ar := sv.amplitude(r) or {
			errors.destroy_error(err)
			assert false
			return
		}
		for c in 0 .. dim {
			ac := sv.amplitude(c) or {
				errors.destroy_error(err)
				assert false
				return
			}
			expected := ar.mul(ac.conj())
			actual := dm.entry(r, c) or {
				errors.destroy_error(err)
				assert false
				return
			}
			assert actual.sub(expected).abs() < tol
		}
	}
}

fn test_law_dm_vs_sv_all_gates_and_reset() {
	lim := law_limits()
	clim := quantum.preset_circuit_limits(3, 64) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c := quantum.new_circuit(3, 0, clim) or {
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
	q2 := c.qubit(2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	// All 20 unitary gates
	c.id_gate(q0) or { assert false }
	c.x(q0) or { assert false }
	c.y(q1) or { assert false }
	c.z(q2) or { assert false }
	c.h(q0) or { assert false }
	c.s(q0) or { assert false }
	c.sdg(q1) or { assert false }
	c.t(q0) or { assert false }
	c.tdg(q2) or { assert false }
	c.sx(q1) or { assert false }
	c.rx(q0, 0.43) or { assert false }
	c.ry(q1, -0.71) or { assert false }
	c.rz(q2, 1.19) or { assert false }
	c.phase(q0, 0.85) or { assert false }
	c.u3(q2, 0.61, 0.29, -0.47) or { assert false }
	c.cx(q0, q1) or { assert false }
	c.cy(q1, q2) or { assert false }
	c.cz(q0, q2) or { assert false }
	c.swap(q0, q2) or { assert false }
	c.ccx(q0, q1, q2) or { assert false }

	mut sv := new_state_vector(3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv.destroy()
	}
	mut rng := random.seeded(random.seed_from_u64(42), .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut b_sv := sv.apply_circuit(&c, mut rng) or {
		errors.destroy_error(err)
		assert false
		return
	}
	unsafe {
		b_sv.free()
	}

	mut nm := noise.new_noise_model(1e-9) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		nm.destroy()
	}
	mut dm := new_density_matrix(3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		dm.destroy()
	}
	dm.apply_circuit_noisy(&c, &nm) or {
		errors.destroy_error(err)
		assert false
		return
	}
	law_assert_dm_matches_sv(&dm, &sv, 1e-11)

	// Deterministic reset on an unentangled excited qubit (q0 = |1>, q1/q2 in Bell state)
	mut cr := quantum.new_circuit(3, 0, clim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		cr.destroy()
	}
	rq0 := cr.qubit(0) or {
		assert false
		return
	}
	rq1 := cr.qubit(1) or {
		assert false
		return
	}
	rq2 := cr.qubit(2) or {
		assert false
		return
	}
	cr.h(rq1) or { assert false }
	cr.cx(rq1, rq2) or { assert false }
	cr.x(rq0) or { assert false }
	cr.reset(rq0) or { assert false }

	mut sv_r := new_state_vector(3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv_r.destroy()
	}
	mut b_r := sv_r.apply_circuit(&cr, mut rng) or {
		errors.destroy_error(err)
		assert false
		return
	}
	unsafe {
		b_r.free()
	}
	mut dm_r := new_density_matrix(3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		dm_r.destroy()
	}
	dm_r.apply_circuit_noisy(&cr, &nm) or {
		errors.destroy_error(err)
		assert false
		return
	}
	law_assert_dm_matches_sv(&dm_r, &sv_r, 1e-11)
}

fn test_law_2q_depolarizing_closed_form() {
	lim := law_limits()
	clim := quantum.preset_circuit_limits(2, 8) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c := quantum.new_circuit(2, 0, clim) or {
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
	// CZ leaves |00> invariant, then 2q depolarizing channel with p = 0.3 runs on |00><00|.
	c.cz(q0, q1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut nm := noise.new_noise_model(1e-9) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		nm.destroy()
	}
	nm.set_two_qubit_depolarizing(0.3) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut dm := new_density_matrix(2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		dm.destroy()
	}
	dm.apply_circuit_noisy(&c, &nm) or {
		errors.destroy_error(err)
		assert false
		return
	}
	exp00 := 1.0 - (12.0 * 0.3) / 15.0
	exp_other := (4.0 * 0.3) / 15.0
	for r in 0 .. 4 {
		for col in 0 .. 4 {
			e := dm.entry(r, col) or {
				errors.destroy_error(err)
				assert false
				return
			}
			if r == 0 && col == 0 {
				assert math.abs(e.re - exp00) < 1e-12
				assert math.abs(e.im) < 1e-12
			} else if r == col {
				assert math.abs(e.re - exp_other) < 1e-12
				assert math.abs(e.im) < 1e-12
			} else {
				assert e.abs() < 1e-12
			}
		}
	}
}

fn test_law_ghz_4q_amplitudes_and_born() {
	lim := law_limits()
	clim := quantum.preset_circuit_limits(4, 16) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c := quantum.new_circuit(4, 4, clim) or {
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
	q3 := c.qubit(3) or {
		assert false
		return
	}
	c.h(q0) or { assert false }
	c.cx(q0, q1) or { assert false }
	c.cx(q1, q2) or { assert false }
	c.cx(q2, q3) or { assert false }

	mut sv := new_state_vector(4, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv.destroy()
	}
	mut rng := random.seeded(random.seed_from_u64(777), .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut b := sv.apply_circuit(&c, mut rng) or {
		errors.destroy_error(err)
		assert false
		return
	}
	unsafe {
		b.free()
	}
	inv_sq2 := 1.0 / math.sqrt2
	for idx in 0 .. 16 {
		amp := sv.amplitude(idx) or {
			errors.destroy_error(err)
			assert false
			return
		}
		if idx == 0 || idx == 15 {
			assert amp.approx_eq(quantum.Complex{ re: inv_sq2, im: 0.0 }, 1e-12)
		} else {
			assert amp.approx_eq(quantum.complex_zero(), 1e-12)
		}
	}

	c0 := c.cbit(0) or {
		assert false
		return
	}
	c1 := c.cbit(1) or {
		assert false
		return
	}
	c2 := c.cbit(2) or {
		assert false
		return
	}
	c3 := c.cbit(3) or {
		assert false
		return
	}
	c.measure(q0, c0) or { assert false }
	c.measure(q1, c1) or { assert false }
	c.measure(q2, c2) or { assert false }
	c.measure(q3, c3) or { assert false }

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
	mut ms := s.sample(&c, 512, 2026) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		ms.destroy()
	}
	c0000 := ms.count_of(0)
	c1111 := ms.count_of(15)
	assert c0000 + c1111 == 512
	assert c0000 > 180 && c1111 > 180
}

fn oracle_apply_1q_dense(state []quantum.Complex, q0 int, u [4]quantum.Complex) []quantum.Complex {
	dim := state.len
	mask := 1 << u64(q0)
	mut out := []quantum.Complex{len: dim}
	out.flags.set(.noslices)
	for row in 0 .. dim {
		rb := (row >> u64(q0)) & 1
		base := row & ~mask
		a0 := state[base]
		a1 := state[base | mask]
		out[row] = u[rb * 2].mul(a0).add(u[rb * 2 + 1].mul(a1))
	}
	return out
}

fn oracle_apply_2q_dense(state []quantum.Complex, q0 int, q1 int, u [16]quantum.Complex) []quantum.Complex {
	dim := state.len
	m0 := 1 << u64(q0)
	m1 := 1 << u64(q1)
	clear := ~(m0 | m1)
	mut out := []quantum.Complex{len: dim}
	out.flags.set(.noslices)
	for row in 0 .. dim {
		r0 := (row >> u64(q0)) & 1
		r1 := (row >> u64(q1)) & 1
		r_idx := (r0 << 1) | r1
		base := row & clear
		mut acc := quantum.complex_zero()
		for c_idx in 0 .. 4 {
			c0 := (c_idx >> 1) & 1
			c1 := c_idx & 1
			col := base | (c0 << u64(q0)) | (c1 << u64(q1))
			acc = acc.add(u[r_idx * 4 + c_idx].mul(state[col]))
		}
		out[row] = acc
	}
	return out
}

fn oracle_apply_3q_dense(state []quantum.Complex, q0 int, q1 int, q2 int, u [64]quantum.Complex) []quantum.Complex {
	dim := state.len
	m0 := 1 << u64(q0)
	m1 := 1 << u64(q1)
	m2 := 1 << u64(q2)
	clear := ~(m0 | m1 | m2)
	mut out := []quantum.Complex{len: dim}
	out.flags.set(.noslices)
	for row in 0 .. dim {
		r0 := (row >> u64(q0)) & 1
		r1 := (row >> u64(q1)) & 1
		r2 := (row >> u64(q2)) & 1
		r_idx := (r0 << 2) | (r1 << 1) | r2
		base := row & clear
		mut acc := quantum.complex_zero()
		for c_idx in 0 .. 8 {
			c0 := (c_idx >> 2) & 1
			c1 := (c_idx >> 1) & 1
			c2 := c_idx & 1
			col := base | (c0 << u64(q0)) | (c1 << u64(q1)) | (c2 << u64(q2))
			acc = acc.add(u[r_idx * 8 + c_idx].mul(state[col]))
		}
		out[row] = acc
	}
	return out
}

fn oracle_1q_matrix(op quantum.Operation) [4]quantum.Complex {
	z := quantum.complex_zero()
	one := quantum.complex_one()
	im := quantum.complex_i()
	neg_one := quantum.Complex{
		re: -1.0
		im: 0.0
	}
	neg_im := quantum.Complex{
		re: 0.0
		im: -1.0
	}
	return match op.kind {
		.id {
			[one, z, z, one]!
		}
		.x {
			[z, one, one, z]!
		}
		.y {
			[z, neg_im, im, z]!
		}
		.z {
			[one, z, z, neg_one]!
		}
		.s {
			[one, z, z, im]!
		}
		.sdg {
			[one, z, z, neg_im]!
		}
		.t {
			ang := math.pi / 4.0
			[one, z, z, quantum.Complex{
				re: math.cos(ang)
				im: math.sin(ang)
			}]!
		}
		.tdg {
			ang := -math.pi / 4.0
			[one, z, z, quantum.Complex{
				re: math.cos(ang)
				im: math.sin(ang)
			}]!
		}
		.rz {
			half := op.theta * 0.5
			c := math.cos(half)
			s := math.sin(half)
			[quantum.Complex{
				re: c
				im: -s
			}, z, z, quantum.Complex{
				re: c
				im: s
			}]!
		}
		.phase {
			[one, z, z, quantum.Complex{
				re: math.cos(op.lam)
				im: math.sin(op.lam)
			}]!
		}
		else {
			[z, z, z, z]!
		}
	}
}

fn oracle_2q_matrix(kind quantum.GateKind) [16]quantum.Complex {
	mut m := [16]quantum.Complex{}
	one := quantum.complex_one()
	match kind {
		.cx {
			m[0] = one
			m[5] = one
			m[11] = one
			m[14] = one
		}
		.cy {
			m[0] = one
			m[5] = one
			m[11] = quantum.Complex{
				re: 0.0
				im: -1.0
			}
			m[14] = quantum.complex_i()
		}
		.cz {
			m[0] = one
			m[5] = one
			m[10] = one
			m[15] = quantum.Complex{
				re: -1.0
				im: 0.0
			}
		}
		.swap {
			m[0] = one
			m[6] = one
			m[9] = one
			m[15] = one
		}
		else {}
	}
	return m
}

fn oracle_ccx_matrix() [64]quantum.Complex {
	mut m := [64]quantum.Complex{}
	one := quantum.complex_one()
	for i in 0 .. 6 {
		m[i * 8 + i] = one
	}
	m[6 * 8 + 7] = one
	m[7 * 8 + 6] = one
	return m
}

fn oracle_random_state(n int, seed u64) []quantum.Complex {
	dim := 1 << u64(n)
	mut rng := random.seeded(random.seed_from_u64(seed), .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return []quantum.Complex{}
	}
	mut st := []quantum.Complex{len: dim}
	st.flags.set(.noslices)
	mut nsq := 0.0
	for i in 0 .. dim {
		u1 := rng.next_f64_unit() or {
			errors.destroy_error(err)
			assert false
			0.5
		}
		u2 := rng.next_f64_unit() or {
			errors.destroy_error(err)
			assert false
			0.5
		}
		mut re := 2.0 * u1 - 1.0
		mut im := 2.0 * u2 - 1.0
		if re == 0.0 {
			re = 0.25
		}
		if im == 0.0 {
			im = -0.25
		}
		st[i] = quantum.Complex{
			re: re
			im: im
		}
		nsq += re * re + im * im
	}
	inv := 1.0 / math.sqrt(nsq)
	for i in 0 .. dim {
		st[i] = st[i].scale(inv)
	}
	return st
}

fn oracle_check_state(sv &StateVector, expected []quantum.Complex, bit_exact bool) {
	dim := sv.dim()
	assert expected.len == dim
	mut max_err := 0.0
	for i in 0 .. dim {
		act := sv.amplitude(i) or {
			errors.destroy_error(err)
			assert false
			return
		}
		exp := expected[i]
		assert act.is_finite() && exp.is_finite()
		if bit_exact {
			assert act.re == exp.re
			assert act.im == exp.im
			if exp.re != 0.0 {
				assert math.f64_bits(act.re) == math.f64_bits(exp.re)
			}
			if exp.im != 0.0 {
				assert math.f64_bits(act.im) == math.f64_bits(exp.im)
			}
		} else {
			err_abs := act.sub(exp).abs()
			if err_abs > max_err {
				max_err = err_abs
			}
		}
	}
	assert max_err <= 1e-15
	res := sv.check_normalized(1e-12) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert res <= 1e-12
}

fn oracle_verify_op(n int, init_state []quantum.Complex, op quantum.Operation, bit_exact bool, lim SimLimits) {
	mut sv := new_state_vector(n, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv.destroy()
	}
	for i in 0 .. init_state.len {
		sv.amps[i] = init_state[i]
	}
	sv.apply_gate(op) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut expected := match op.kind.arity() {
		1 {
			oracle_apply_1q_dense(init_state, op.q0, oracle_1q_matrix(op))
		}
		2 {
			oracle_apply_2q_dense(init_state, op.q0, op.q1, oracle_2q_matrix(op.kind))
		}
		3 {
			oracle_apply_3q_dense(init_state, op.q0, op.q1, op.q2, oracle_ccx_matrix())
		}
		else {
			assert false
			[]quantum.Complex{}
		}
	}
	defer {
		unsafe {
			expected.free()
		}
	}
	oracle_check_state(&sv, expected, bit_exact)
}

fn oracle_is_bit_exact_kind(kind quantum.GateKind) bool {
	return match kind {
		.id, .x, .y, .z, .s, .sdg, .cx, .cy, .cz, .swap, .ccx { true }
		else { false }
	}
}

fn oracle_check_all_1q_on_qubit(n int, state []quantum.Complex, q0 int, lim SimLimits) {
	ops := [
		quantum.Operation{
			kind: .id
			q0:   q0
		},
		quantum.Operation{
			kind: .x
			q0:   q0
		},
		quantum.Operation{
			kind: .y
			q0:   q0
		},
		quantum.Operation{
			kind: .z
			q0:   q0
		},
		quantum.Operation{
			kind: .s
			q0:   q0
		},
		quantum.Operation{
			kind: .sdg
			q0:   q0
		},
		quantum.Operation{
			kind: .t
			q0:   q0
		},
		quantum.Operation{
			kind: .tdg
			q0:   q0
		},
		quantum.Operation{
			kind:  .rz
			q0:    q0
			theta: 0.73123456789
		},
		quantum.Operation{
			kind:  .rz
			q0:    q0
			theta: -2.15987654321
		},
		quantum.Operation{
			kind: .phase
			q0:   q0
			lam:  1.17456789012
		},
		quantum.Operation{
			kind: .phase
			q0:   q0
			lam:  -0.83654321098
		},
	]!
	for op in ops {
		oracle_verify_op(n, state, op, oracle_is_bit_exact_kind(op.kind), lim)
	}
}

fn oracle_check_all_2q_on_pair(n int, state []quantum.Complex, q0 int, q1 int, lim SimLimits) {
	kinds := [quantum.GateKind.cx, .cy, .cz, .swap]!
	for kind in kinds {
		op := quantum.Operation{
			kind: kind
			q0:   q0
			q1:   q1
		}
		oracle_verify_op(n, state, op, true, lim)
	}
}

fn oracle_check_ccx_all_6_perms(n int, state []quantum.Complex, a int, b int, c int, lim SimLimits) {
	perms := [
		[a, b, c]!,
		[b, a, c]!,
		[a, c, b]!,
		[c, a, b]!,
		[b, c, a]!,
		[c, b, a]!,
	]!
	for p in perms {
		op := quantum.Operation{
			kind: .ccx
			q0:   p[0]
			q1:   p[1]
			q2:   p[2]
		}
		oracle_verify_op(n, state, op, true, lim)
	}
}

fn test_law_specialized_kernels_dense_oracle_n1_to_n10() {
	lim := law_limits()

	// Exhaustive qubits/pairs/triples on random complex superpositions for n = 1..4,
	// plus exhaustive computational basis states |k> for n = 1..3.
	for n in 1 .. 5 {
		dim := 1 << u64(n)
		mut rand_st := oracle_random_state(n, u64(1000 + n))
		defer {
			unsafe {
				rand_st.free()
			}
		}
		for q0 in 0 .. n {
			oracle_check_all_1q_on_qubit(n, rand_st, q0, lim)
		}
		for q0 in 0 .. n {
			for q1 in 0 .. n {
				if q0 != q1 {
					oracle_check_all_2q_on_pair(n, rand_st, q0, q1, lim)
				}
			}
		}
		if n >= 3 {
			for q0 in 0 .. n {
				for q1 in 0 .. n {
					for q2 in 0 .. n {
						if q0 != q1 && q0 != q2 && q1 != q2 {
							oracle_verify_op(n, rand_st, quantum.Operation{
								kind: .ccx
								q0:   q0
								q1:   q1
								q2:   q2
							}, true, lim)
						}
					}
				}
			}
		}
		// Computational basis states |k> for n = 1..3.
		if n <= 3 {
			mut basis := []quantum.Complex{len: dim}
			basis.flags.set(.noslices)
			defer {
				unsafe {
					basis.free()
				}
			}
			for k in 0 .. dim {
				for j in 0 .. dim {
					basis[j] = quantum.complex_zero()
				}
				basis[k] = quantum.complex_one()
				for q0 in 0 .. n {
					oracle_check_all_1q_on_qubit(n, basis, q0, lim)
				}
				for q0 in 0 .. n {
					for q1 in 0 .. n {
						if q0 != q1 {
							oracle_check_all_2q_on_pair(n, basis, q0, q1, lim)
						}
					}
				}
				if n == 3 {
					oracle_check_ccx_all_6_perms(n, basis, 0, 1, 2, lim)
				}
			}
		}
	}

	// Random complex states for n = 5..10 covering step==1, mid, high, both 2q orientations,
	// and all 6 (c1, c2, t) permutations of CCX for both s0==1 and s0>1.
	for n in 5 .. 11 {
		mut rand_st := oracle_random_state(n, u64(2000 + n))
		defer {
			unsafe {
				rand_st.free()
			}
		}
		mid := n / 2
		qubits := [0, 1, mid, n - 1]!
		for q0 in qubits {
			oracle_check_all_1q_on_qubit(n, rand_st, q0, lim)
		}
		pairs := [
			[0, 1]!,
			[1, 0]!,
			[0, n - 1]!,
			[n - 1, 0]!,
			[1, n - 2]!,
			[n - 2, 1]!,
			[mid - 1, mid]!,
			[mid, mid - 1]!,
		]!
		for pr in pairs {
			oracle_check_all_2q_on_pair(n, rand_st, pr[0], pr[1], lim)
		}
		oracle_check_ccx_all_6_perms(n, rand_st, 0, mid, n - 1, lim)
		oracle_check_ccx_all_6_perms(n, rand_st, 1, mid, n - 1, lim)
	}
}

fn test_law_specialized_rz_vs_phase_and_negative_zero() {
	lim := law_limits()

	// Distinguish .rz (opposite half-angle phases on |0> and |1>) from .phase (phase on |1> only).
	theta := 1.23456789
	mut sv_rz := new_state_vector(1, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv_rz.destroy()
	}
	mut sv_ph := new_state_vector(1, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv_ph.destroy()
	}
	sv_rz.apply_gate(quantum.Operation{
		kind: .h
		q0:   0
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	sv_ph.apply_gate(quantum.Operation{
		kind: .h
		q0:   0
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	sv_rz.apply_gate(quantum.Operation{
		kind:  .rz
		q0:    0
		theta: theta
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	sv_ph.apply_gate(quantum.Operation{
		kind: .phase
		q0:   0
		lam:  theta
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}

	inv_sq2 := 1.0 / math.sqrt2
	rz0 := sv_rz.amplitude(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	rz1 := sv_rz.amplitude(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	ph0 := sv_ph.amplitude(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	ph1 := sv_ph.amplitude(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	// PHASE leaves |0> completely untouched (1/sqrt(2) + 0i); RZ rotates |0> by e^{-i*theta/2}.
	assert math.f64_bits(ph0.re) == math.f64_bits(inv_sq2)
	assert math.f64_bits(ph0.im) == math.f64_bits(0.0)
	exp_rz0 := quantum.Complex{
		re: math.cos(theta * 0.5) * inv_sq2
		im: -math.sin(theta * 0.5) * inv_sq2
	}
	exp_rz1 := quantum.Complex{
		re: math.cos(theta * 0.5) * inv_sq2
		im: math.sin(theta * 0.5) * inv_sq2
	}
	exp_ph1 := quantum.Complex{
		re: math.cos(theta) * inv_sq2
		im: math.sin(theta) * inv_sq2
	}
	assert rz0.sub(exp_rz0).abs() <= 1e-15
	assert rz1.sub(exp_rz1).abs() <= 1e-15
	assert ph1.sub(exp_ph1).abs() <= 1e-15
	// Global phase relation: RZ(theta)|+> == e^{-i*theta/2} * PHASE(theta)|+>.
	g := quantum.Complex{
		re: math.cos(theta * 0.5)
		im: -math.sin(theta * 0.5)
	}
	assert rz0.sub(g.mul(ph0)).abs() <= 1e-15
	assert rz1.sub(g.mul(ph1)).abs() <= 1e-15

	// Explicit signed-zero (-0.0) inputs across all specialized 1q/2q/3q kernels
	// (IEEE-754 value equality and finiteness, plus raw-bit preservation on swaps).
	neg_zero := -0.0
	mut st := []quantum.Complex{len: 8}
	st.flags.set(.noslices)
	defer {
		unsafe {
			st.free()
		}
	}
	s := 0.5
	st[0] = quantum.Complex{
		re: neg_zero
		im: s
	}
	st[1] = quantum.Complex{
		re: s
		im: neg_zero
	}
	st[2] = quantum.Complex{
		re: neg_zero
		im: neg_zero
	}
	st[3] = quantum.Complex{
		re: -s
		im: neg_zero
	}
	st[4] = quantum.Complex{
		re: 0.0
		im: -s
	}
	st[5] = quantum.Complex{
		re: 0.0
		im: 0.0
	}
	st[6] = quantum.Complex{
		re: neg_zero
		im: 0.0
	}
	st[7] = quantum.Complex{
		re: 0.0
		im: neg_zero
	}
	for q0 in 0 .. 3 {
		oracle_check_all_1q_on_qubit(3, st, q0, lim)
	}
	for q0 in 0 .. 3 {
		for q1 in 0 .. 3 {
			if q0 != q1 {
				oracle_check_all_2q_on_pair(3, st, q0, q1, lim)
			}
		}
	}
	oracle_check_ccx_all_6_perms(3, st, 0, 1, 2, lim)

	// Verify pure permutation (X) preserves exact -0.0 bit patterns and Z flips the sign bit cleanly.
	mut sv_sz := new_state_vector(1, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		sv_sz.destroy()
	}
	sv_sz.amps[0] = quantum.Complex{
		re: neg_zero
		im: 1.0
	}
	sv_sz.amps[1] = quantum.Complex{
		re: 0.0
		im: neg_zero
	}
	sv_sz.apply_gate(quantum.Operation{
		kind: .x
		q0:   0
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	a0_x := sv_sz.amplitude(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	a1_x := sv_sz.amplitude(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.f64_bits(a0_x.re) == math.f64_bits(0.0)
	assert math.f64_bits(a0_x.im) == math.f64_bits(neg_zero)
	assert math.f64_bits(a1_x.re) == math.f64_bits(neg_zero)
	assert math.f64_bits(a1_x.im) == math.f64_bits(1.0)
	sv_sz.apply_gate(quantum.Operation{
		kind: .z
		q0:   0
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	a1_z := sv_sz.amplitude(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.f64_bits(a1_z.re) == math.f64_bits(0.0)
	assert math.f64_bits(a1_z.im) == math.f64_bits(-1.0)
}
