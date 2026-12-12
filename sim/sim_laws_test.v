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
