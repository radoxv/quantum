module stabilizer

import base.errors
import base.resources
import kernels.random
import math
import quantum
import quantum.sim

fn law_rng(seed u64) random.Rng {
	return random.seeded(random.seed_from_u64(seed), .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		panic('unexpected rng failure')
	}
}

fn law_measure_z(mut t Tableau, q int, mut rng random.Rng) u8 {
	return t.measure_z(q, mut rng) or {
		errors.destroy_error(err)
		u8(9)
	}
}

fn law_measure_z_flip(f &PauliFrame, q int) bool {
	return f.measure_z_flip(q) or {
		errors.destroy_error(err)
		false
	}
}

fn measure_all_z(mut t Tableau, mut rng random.Rng) []u8 {
	n := t.num_qubits()
	mut out := []u8{len: n}
	unsafe {
		out.flags.set(.noslices)
	}
	for q in 0 .. n {
		out[q] = law_measure_z(mut t, q, mut rng)
	}
	return out
}

fn test_law_clifford_identities_and_commutation() {
	lim := TableauLimits{
		max_qubits: 16
		max_shots:  64
	}
	mut t := new_tableau(2, lim) or {
		assert false
		return
	}
	defer {
		t.destroy()
	}
	mut rng := law_rng(555)

	// S; Sdg == I on |+0> (prepare |+>, apply S; Sdg; H -> must give |0>)
	t.apply_gate(quantum.Operation{ kind: .h, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .s, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .sdg, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .h, q0: 0 }) or { assert false }
	assert t.check_commutation()
	assert law_measure_z(mut t, 0, mut rng) == 0

	// S^4 == I on |+>
	t.reset() or { assert false }
	t.apply_gate(quantum.Operation{ kind: .h, q0: 0 }) or { assert false }
	for _ in 0 .. 4 {
		t.apply_gate(quantum.Operation{ kind: .s, q0: 0 }) or { assert false }
	}
	t.apply_gate(quantum.Operation{ kind: .h, q0: 0 }) or { assert false }
	assert law_measure_z(mut t, 0, mut rng) == 0

	// SX^2 == X and SX^4 == I on |0> and |+>
	t.reset() or { assert false }
	t.apply_gate(quantum.Operation{ kind: .sx, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .sx, q0: 0 }) or { assert false }
	assert law_measure_z(mut t, 0, mut rng) == 1
	t.apply_gate(quantum.Operation{ kind: .sx, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .sx, q0: 0 }) or { assert false }
	assert law_measure_z(mut t, 0, mut rng) == 0

	// CX(0,1) == H(1); CZ(0,1); H(1) on |10> -> |11>
	t.reset() or { assert false }
	t.apply_gate(quantum.Operation{ kind: .x, q0: 0 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .h, q0: 1 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .cz, q0: 0, q1: 1 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .h, q0: 1 }) or { assert false }
	assert t.check_commutation()
	mut res := measure_all_z(mut t, mut rng)
	assert res[0] == 1 && res[1] == 1
	unsafe {
		res.free()
	}
}

fn test_law_multi_word_commutation_under_clifford_sequence() {
	lim := TableauLimits{
		max_qubits: 72
		max_shots:  32
	}
	mut t := new_tableau(67, lim) or {
		assert false
		return
	}
	defer {
		t.destroy()
	}
	mut rng := law_rng(2026)

	for q in 0 .. 67 {
		t.apply_gate(quantum.Operation{ kind: .h, q0: q }) or { assert false }
		if q % 3 == 0 {
			t.apply_gate(quantum.Operation{ kind: .s, q0: q }) or { assert false }
		}
		if q % 5 == 0 {
			t.apply_gate(quantum.Operation{ kind: .sx, q0: q }) or { assert false }
		}
	}
	for q in 0 .. 66 {
		t.apply_gate(quantum.Operation{ kind: .cx, q0: q, q1: q + 1 }) or { assert false }
	}
	t.apply_gate(quantum.Operation{ kind: .cz, q0: 0, q1: 66 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .cy, q0: 66, q1: 1 }) or { assert false }
	t.apply_gate(quantum.Operation{ kind: .swap, q0: 2, q1: 65 }) or { assert false }
	assert t.check_commutation()

	mut meas := measure_all_z(mut t, mut rng)
	unsafe {
		meas.free()
	}
	assert t.check_commutation()
}

fn test_law_pauli_frame_linearity() {
	lim := TableauLimits{
		max_qubits: 8
		max_shots:  8
	}
	clim := quantum.preset_circuit_limits(4, 16) or {
		assert false
		return
	}
	mut c := quantum.new_circuit(3, 0, clim) or {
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
	c.h(q0) or { assert false }
	c.s(q0) or { assert false }
	c.cx(q0, q1) or { assert false }
	c.cy(q1, q2) or { assert false }
	c.cz(q0, q2) or { assert false }
	c.sx(q2) or { assert false }

	mut f1 := new_pauli_frame(3, lim) or {
		assert false
		return
	}
	defer {
		f1.destroy()
	}
	mut f2 := new_pauli_frame(3, lim) or {
		assert false
		return
	}
	defer {
		f2.destroy()
	}
	mut f12 := new_pauli_frame(3, lim) or {
		assert false
		return
	}
	defer {
		f12.destroy()
	}

	f1.inject_error(0, .x) or { assert false }
	f2.inject_error(1, .z) or { assert false }
	f12.inject_error(0, .x) or { assert false }
	f12.inject_error(1, .z) or { assert false }

	f1.apply_circuit(&c) or { assert false }
	f2.apply_circuit(&c) or { assert false }
	f12.apply_circuit(&c) or { assert false }

	for q in 0 .. 3 {
		b1 := law_measure_z_flip(&f1, q)
		b2 := law_measure_z_flip(&f2, q)
		b12 := law_measure_z_flip(&f12, q)
		assert b12 == (b1 != b2)
	}
}

fn law_sim_limits() sim.SimLimits {
	return sim.SimLimits{
		max_statevector_qubits: 8
		max_density_qubits:     4
		max_memory_bytes:       resources.finite_limit(16 * 1024 * 1024)
		max_shots:              256
		norm_tolerance:         1e-9
	}
}

fn law_next_u64(mut rng random.Rng) u64 {
	return rng.next_u64() or {
		errors.destroy_error(err)
		0
	}
}

fn law_sv_prob(sv &sim.StateVector, idx int) f64 {
	return sv.probability(idx) or {
		errors.destroy_error(err)
		-1.0
	}
}

fn law_sv_ez(sv &sim.StateVector, q int) f64 {
	return sv.expectation_z(q) or {
		errors.destroy_error(err)
		0.0
	}
}

fn law_sv_fidelity(sv1 &sim.StateVector, sv2 &sim.StateVector) f64 {
	return sv1.fidelity(sv2) or {
		errors.destroy_error(err)
		-1.0
	}
}

fn law_append_random_clifford_gate(mut c quantum.Circuit, nq int, mut rng random.Rng) ! {
	n_kinds := if nq >= 2 { u64(11) } else { u64(7) }
	kind_idx := int(law_next_u64(mut rng) % n_kinds)
	q0 := c.qubit(int(law_next_u64(mut rng) % u64(nq)))!
	match kind_idx {
		0 { c.h(q0)! }
		1 { c.s(q0)! }
		2 { c.sdg(q0)! }
		3 { c.sx(q0)! }
		4 { c.x(q0)! }
		5 { c.y(q0)! }
		6 { c.z(q0)! }
		7, 8, 9, 10 {
			raw0 := q0.index()
			mut raw1 := int(law_next_u64(mut rng) % u64(nq))
			if raw1 == raw0 {
				raw1 = (raw0 + 1) % nq
			}
			q1 := c.qubit(raw1)!
			match kind_idx {
				7 { c.cx(q0, q1)! }
				8 { c.cy(q0, q1)! }
				9 { c.cz(q0, q1)! }
				else { c.swap(q0, q1)! }
			}
		}
		else {}
	}
}

fn law_append_inverse_op(mut dst quantum.Circuit, op quantum.Operation) ! {
	match op.kind {
		.s {
			q0 := dst.qubit(op.q0)!
			dst.sdg(q0)!
		}
		.sdg {
			q0 := dst.qubit(op.q0)!
			dst.s(q0)!
		}
		.sx {
			q0 := dst.qubit(op.q0)!
			dst.sx(q0)!
			dst.sx(q0)!
			dst.sx(q0)!
		}
		.h, .x, .y, .z {
			dst.add_op(op)!
		}
		.cx, .cy, .cz, .swap {
			dst.add_op(op)!
		}
		else {}
	}
}

fn test_law_differential_vs_sim_statevector() {
	tlim := TableauLimits{
		max_qubits: 8
		max_shots:  64
	}
	slim := law_sim_limits()
	mut gen_rng := law_rng(9001)
	mut meas_rng := law_rng(4242)

	for nq in 1 .. 6 {
		clim := quantum.preset_circuit_limits(nq, 128) or {
			errors.destroy_error(err)
			assert false
			return
		}
		for _ in 0 .. 4 {
			mut c := quantum.new_circuit(nq, 0, clim) or {
				errors.destroy_error(err)
				assert false
				return
			}
			n_gates := 6 + nq * 3
			for _ in 0 .. n_gates {
				law_append_random_clifford_gate(mut c, nq, mut gen_rng) or {
					errors.destroy_error(err)
					c.destroy()
					assert false
					return
				}
			}

			// 1. StateVector reference evolution
			mut sv := sim.new_state_vector(nq, slim) or {
				errors.destroy_error(err)
				c.destroy()
				assert false
				return
			}
			mut sv_bits := sv.apply_circuit(&c, mut meas_rng) or {
				errors.destroy_error(err)
				sv.destroy()
				c.destroy()
				assert false
				return
			}
			unsafe {
				sv_bits.free()
			}

			// 2. Compare Z-marginals and full n-qubit Born support across 6 Tableau runs
			for trial in 0 .. 6 {
				mut tab := new_tableau(nq, tlim) or {
					errors.destroy_error(err)
					sv.destroy()
					c.destroy()
					assert false
					return
				}
				mut tab_bits := tab.apply_circuit(&c, mut meas_rng) or {
					errors.destroy_error(err)
					tab.destroy()
					sv.destroy()
					c.destroy()
					assert false
					return
				}
				unsafe {
					tab_bits.free()
				}
				assert tab.check_commutation()

				mut bs := 0
				for q in 0 .. nq {
					b := law_measure_z(mut tab, q, mut meas_rng)
					if trial == 0 {
						ez := law_sv_ez(&sv, q)
						if ez > 1.0 - 1e-11 {
							assert b == 0
						} else if ez < -1.0 + 1e-11 {
							assert b == 1
						}
					}
					if b == 1 {
						bs |= 1 << q
					}
				}
				assert law_sv_prob(&sv, bs) > 1e-11
				tab.destroy()
			}
			sv.destroy()

			// 3. Inverse circuit check: C; C^-1 deterministically returns |0...0>
			mut c_round := quantum.new_circuit(nq, 0, clim) or {
				errors.destroy_error(err)
				c.destroy()
				assert false
				return
			}
			n_ops := c.op_count()
			for i in 0 .. n_ops {
				op := c.op_at(i) or {
					errors.destroy_error(err)
					c_round.destroy()
					c.destroy()
					assert false
					return
				}
				c_round.add_op(op) or {
					errors.destroy_error(err)
					c_round.destroy()
					c.destroy()
					assert false
					return
				}
			}
			for i := n_ops - 1; i >= 0; i-- {
				op := c.op_at(i) or {
					errors.destroy_error(err)
					c_round.destroy()
					c.destroy()
					assert false
					return
				}
				law_append_inverse_op(mut c_round, op) or {
					errors.destroy_error(err)
					c_round.destroy()
					c.destroy()
					assert false
					return
				}
			}
			mut tab_inv := new_tableau(nq, tlim) or {
				errors.destroy_error(err)
				c_round.destroy()
				c.destroy()
				assert false
				return
			}
			mut inv_bits := tab_inv.apply_circuit(&c_round, mut meas_rng) or {
				errors.destroy_error(err)
				tab_inv.destroy()
				c_round.destroy()
				c.destroy()
				assert false
				return
			}
			unsafe {
				inv_bits.free()
			}
			for q in 0 .. nq {
				assert law_measure_z(mut tab_inv, q, mut meas_rng) == 0
			}
			tab_inv.destroy()
			c_round.destroy()
			c.destroy()
		}
	}
}

fn law_apply_pauli_sv(mut sv sim.StateVector, q int, pauli PauliKind) {
	match pauli {
		.i {}
		.x {
			sv.apply_gate(quantum.Operation{ kind: .x, q0: q }) or {
				errors.destroy_error(err)
				assert false
			}
		}
		.y {
			sv.apply_gate(quantum.Operation{ kind: .y, q0: q }) or {
				errors.destroy_error(err)
				assert false
			}
		}
		.z {
			sv.apply_gate(quantum.Operation{ kind: .z, q0: q }) or {
				errors.destroy_error(err)
				assert false
			}
		}
		.unset {
			assert false
		}
	}
}

fn law_prepare_generic_3q_state(mut sv sim.StateVector) {
	sv.apply_gate(quantum.Operation{ kind: .ry, q0: 0, theta: 0.41 }) or {
		errors.destroy_error(err)
		assert false
	}
	sv.apply_gate(quantum.Operation{ kind: .rx, q0: 1, theta: 0.93 }) or {
		errors.destroy_error(err)
		assert false
	}
	sv.apply_gate(quantum.Operation{ kind: .u3, q0: 2, theta: 0.72, phi: 0.31, lam: -0.53 }) or {
		errors.destroy_error(err)
		assert false
	}
	sv.apply_gate(quantum.Operation{ kind: .cx, q0: 0, q1: 1 }) or {
		errors.destroy_error(err)
		assert false
	}
	sv.apply_gate(quantum.Operation{ kind: .cx, q0: 1, q1: 2 }) or {
		errors.destroy_error(err)
		assert false
	}
}

fn test_law_pauli_frame_vs_sim_conjugation() {
	tlim := TableauLimits{
		max_qubits: 8
		max_shots:  16
	}
	slim := law_sim_limits()
	clim := quantum.preset_circuit_limits(3, 32) or {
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
	c.h(q0) or { assert false }
	c.s(q0) or { assert false }
	c.sdg(q1) or { assert false }
	c.sx(q2) or { assert false }
	c.x(q1) or { assert false }
	c.y(q2) or { assert false }
	c.z(q0) or { assert false }
	c.cx(q0, q1) or { assert false }
	c.cy(q1, q2) or { assert false }
	c.cz(q0, q2) or { assert false }
	c.swap(q0, q2) or { assert false }
	c.h(q1) or { assert false }

	mut rng := law_rng(1337)
	mut paulis := [PauliKind.x, .y, .z]
	defer {
		unsafe {
			paulis.free()
		}
	}

	for q_in in 0 .. 3 {
		for p_in in paulis {
			mut f := new_pauli_frame(3, tlim) or {
				errors.destroy_error(err)
				assert false
				return
			}
			f.inject_error(q_in, p_in) or {
				errors.destroy_error(err)
				f.destroy()
				assert false
				return
			}
			f.apply_circuit(&c) or {
				errors.destroy_error(err)
				f.destroy()
				assert false
				return
			}

			// sv_before: |psi0> -> P_in -> C
			mut sv_before := sim.new_state_vector(3, slim) or {
				errors.destroy_error(err)
				f.destroy()
				assert false
				return
			}
			law_prepare_generic_3q_state(mut sv_before)
			law_apply_pauli_sv(mut sv_before, q_in, p_in)
			mut b1 := sv_before.apply_circuit(&c, mut rng) or {
				errors.destroy_error(err)
				sv_before.destroy()
				f.destroy()
				assert false
				return
			}
			unsafe {
				b1.free()
			}

			// sv_after: |psi0> -> C -> P_out (verifying both x_words and z_words)
			mut sv_after := sim.new_state_vector(3, slim) or {
				errors.destroy_error(err)
				sv_before.destroy()
				f.destroy()
				assert false
				return
			}
			law_prepare_generic_3q_state(mut sv_after)
			mut b2 := sv_after.apply_circuit(&c, mut rng) or {
				errors.destroy_error(err)
				sv_after.destroy()
				sv_before.destroy()
				f.destroy()
				assert false
				return
			}
			unsafe {
				b2.free()
			}

			for q in 0 .. 3 {
				mask := u64(1) << u64(q)
				x_bit := (f.x_words[0] & mask) != 0
				z_bit := (f.z_words[0] & mask) != 0
				assert law_measure_z_flip(&f, q) == x_bit
				p_out := if x_bit && z_bit {
					PauliKind.y
				} else if x_bit {
					PauliKind.x
				} else if z_bit {
					PauliKind.z
				} else {
					PauliKind.i
				}
				law_apply_pauli_sv(mut sv_after, q, p_out)
			}

			fid := law_sv_fidelity(&sv_before, &sv_after)
			assert math.abs(fid - 1.0) < 1e-11
			sv_after.destroy()
			sv_before.destroy()
			f.destroy()
		}
	}
}
