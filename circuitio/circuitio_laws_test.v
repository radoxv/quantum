module circuitio

import base.errors
import math
import quantum

fn laws_limits() IoLimits {
	return IoLimits{
		max_input_bytes:  8192
		max_output_bytes: 8192
		max_lines:        256
		max_diagnostics:  16
		circuit_limits:   quantum.CircuitLimits{
			max_qubits:    8
			max_cbits:     8
			max_ops:       64
			max_registers: 16
		}
	}
}

fn test_law_qasm_roundtrip_preserves_operations_and_angles() {
	lim := laws_limits()
	mut c := quantum.new_circuit(3, 2, lim.circuit_limits) or {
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
	c.h(q1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.ry(q0, 1.234567890123456) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.rz(q2, -0.00012345) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.phase(q0, 3.141592653589793) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.cz(q2, q0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c.swap(q0, q1) or {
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

	profiles := [FormatProfile.openqasm_2, .openqasm_3]
	defer {
		unsafe { profiles.free() }
	}
	for prof in profiles {
		qasm := to_qasm(&c, prof, lim) or {
			errors.destroy_error(err)
			assert false
			return
		}
		mut parsed := parse_qasm(qasm, prof, lim) or {
			unsafe { qasm.free() }
			errors.destroy_error(err)
			assert false
			return
		}
		unsafe { qasm.free() }
		mut c2 := parsed.take_circuit() or {
			parsed.destroy()
			errors.destroy_error(err)
			assert false
			return
		}
		parsed.destroy()
		assert c2.num_qubits() == c.num_qubits()
		assert c2.num_cbits() == c.num_cbits()
		assert c2.op_count() == c.op_count()
		for i in 0 .. c.op_count() {
			o1 := c.op_at(i) or {
				c2.destroy()
				errors.destroy_error(err)
				assert false
				return
			}
			o2 := c2.op_at(i) or {
				c2.destroy()
				errors.destroy_error(err)
				assert false
				return
			}
			assert o1.kind == o2.kind && o1.q0 == o2.q0 && o1.q1 == o2.q1 && o1.q2 == o2.q2
			assert o1.cbit == o2.cbit && o1.basis == o2.basis
			assert math.abs(o1.theta - o2.theta) < 1e-12
			assert math.abs(o1.phi - o2.phi) < 1e-12
			assert math.abs(o1.lam - o2.lam) < 1e-12
		}
		c2.destroy()
	}
}

fn test_law_base_profile_is_subset_of_adaptive_profile() {
	lim := laws_limits()
	base := preset_qir_base_profile(4, 4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	adapt := preset_qir_adaptive_profile(4, 4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c := quantum.new_circuit(2, 2, lim.circuit_limits) or {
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
	r_base := base.check_circuit(&c) or {
		errors.destroy_error(err)
		assert false
		return
	}
	r_adapt := adapt.check_circuit(&c) or {
		errors.destroy_error(err)
		assert false
		return
	}
	if r_base.compatible {
		assert r_adapt.compatible
	}
}

fn test_law_destroy_idempotent() {
	lim := laws_limits()
	mut res := parse_qasm('OPENQASM 3.0;\nqubit[1] q;\nh q[0];\n', .openqasm_3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	res.destroy()
	res.destroy()
	assert !res.is_valid()

	mut d := diagnose_qasm('OPENQASM 3.0;\nqubit[1] q;\nh q[0]\n', .openqasm_3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	d.destroy()
	d.destroy()
	assert !d.is_valid()
}

fn test_law_binary64_angle_roundtrip_extremes() {
	lim := laws_limits()
	mut c := quantum.new_circuit(1, 0, lim.circuit_limits) or {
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
	angles := [5e-324, 1e-15, -0.0, 1e100]
	defer {
		unsafe { angles.free() }
	}
	for a in angles {
		c.rz(q0, a) or {
			errors.destroy_error(err)
			assert false
			return
		}
	}
	qasm := to_qasm(&c, .openqasm_3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		unsafe { qasm.free() }
	}
	mut parsed := parse_qasm(qasm, .openqasm_3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		parsed.destroy()
	}
	mut c2 := parsed.take_circuit() or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c2.destroy()
	}
	assert c2.op_count() == 4
	assert c2.op_at(0)!.theta == 5e-324
	assert c2.op_at(1)!.theta == 1e-15
	assert c2.op_at(2)!.theta == 0.0
	assert c2.op_at(3)!.theta == 1e100
}
