module compile

import math
import quantum

fn apply_1q_sv(mut sv []quantum.Complex, n int, q int, u00 quantum.Complex, u01 quantum.Complex, u10 quantum.Complex, u11 quantum.Complex) {
	dim := 1 << n
	step := 1 << q
	for base := 0; base < dim; base += step << 1 {
		for off in 0 .. step {
			i0 := base + off
			i1 := i0 + step
			a := sv[i0]
			b := sv[i1]
			sv[i0] = u00.mul(a).add(u01.mul(b))
			sv[i1] = u10.mul(a).add(u11.mul(b))
		}
	}
}

fn apply_cx_sv(mut sv []quantum.Complex, n int, ctrl int, targ int) {
	dim := 1 << n
	c_mask := 1 << ctrl
	t_mask := 1 << targ
	for i in 0 .. dim {
		if (i & c_mask) != 0 && (i & t_mask) == 0 {
			j := i | t_mask
			tmp := sv[i]
			sv[i] = sv[j]
			sv[j] = tmp
		}
	}
}

fn apply_cy_sv(mut sv []quantum.Complex, n int, ctrl int, targ int) {
	dim := 1 << n
	c_mask := 1 << ctrl
	t_mask := 1 << targ
	for i in 0 .. dim {
		if (i & c_mask) != 0 && (i & t_mask) == 0 {
			j := i | t_mask
			a := sv[i]
			b := sv[j]
			sv[i] = quantum.Complex{
				re: b.im
				im: -b.re
			}
			sv[j] = quantum.Complex{
				re: -a.im
				im: a.re
			}
		}
	}
}

fn apply_cz_sv(mut sv []quantum.Complex, n int, ctrl int, targ int) {
	dim := 1 << n
	mask := (1 << ctrl) | (1 << targ)
	for i in 0 .. dim {
		if (i & mask) == mask {
			sv[i] = sv[i].scale(-1.0)
		}
	}
}

fn apply_swap_sv(mut sv []quantum.Complex, n int, q0 int, q1 int) {
	dim := 1 << n
	m0 := 1 << q0
	m1 := 1 << q1
	for i in 0 .. dim {
		b0 := (i & m0) != 0
		b1 := (i & m1) != 0
		if !b0 && b1 {
			j := (i | m0) & ~m1
			tmp := sv[i]
			sv[i] = sv[j]
			sv[j] = tmp
		}
	}
}

fn apply_ccx_sv(mut sv []quantum.Complex, n int, c0 int, c1 int, targ int) {
	dim := 1 << n
	c_mask := (1 << c0) | (1 << c1)
	t_mask := 1 << targ
	for i in 0 .. dim {
		if (i & c_mask) == c_mask && (i & t_mask) == 0 {
			j := i | t_mask
			tmp := sv[i]
			sv[i] = sv[j]
			sv[j] = tmp
		}
	}
}

fn simulate_unitary_prefix(c &quantum.Circuit) ![]quantum.Complex {
	n := c.num_qubits()
	dim := 1 << n
	mut sv := []quantum.Complex{len: dim}
	unsafe {
		sv.flags.set(.noslices)
	}
	mut ok := false
	defer {
		if !ok {
			unsafe {
				sv.free()
			}
		}
	}
	sv[0] = quantum.complex_one()
	for i in 0 .. c.op_count() {
		op := c.op_at(i)!
		if op.kind == .barrier || op.kind == .measure {
			continue
		}
		if !op.kind.is_unitary() {
			continue
		}
		if op.kind.arity() == 1 {
			u00, u01, u10, u11 := quantum.single_qubit_matrix(op)!
			apply_1q_sv(mut sv, n, op.q0, u00, u01, u10, u11)
		} else if op.kind == .cx {
			apply_cx_sv(mut sv, n, op.q0, op.q1)
		} else if op.kind == .cy {
			apply_cy_sv(mut sv, n, op.q0, op.q1)
		} else if op.kind == .cz {
			apply_cz_sv(mut sv, n, op.q0, op.q1)
		} else if op.kind == .swap {
			apply_swap_sv(mut sv, n, op.q0, op.q1)
		} else if op.kind == .ccx {
			apply_ccx_sv(mut sv, n, op.q0, op.q1, op.q2)
		}
	}
	ok = true
	return sv
}

fn state_fidelity_permuted(orig []quantum.Complex, comp []quantum.Complex, lay &Layout) !f64 {
	n := lay.num_qubits()
	dim := 1 << n
	mut inner := quantum.complex_zero()
	for l_idx in 0 .. dim {
		mut p_idx := 0
		for q in 0 .. n {
			if ((l_idx >> q) & 1) != 0 {
				p := lay.physical_of(q)!
				p_idx |= (1 << p)
			}
		}
		inner = inner.add(orig[l_idx].conj().mul(comp[p_idx]))
	}
	return inner.norm_sq()
}

fn test_law_decompose_all_gates_to_rz_sx_cx() ! {
	lim := quantum.preset_circuit_limits(4, 32)!
	mut c := quantum.new_circuit(3, 0, lim)!
	q0 := c.qubit(0)!
	q1 := c.qubit(1)!
	q2 := c.qubit(2)!
	c.h(q0)!
	c.u3(q1, 0.7, 1.1, -0.4)!
	c.rx(q2, 0.9)!
	c.ry(q0, -0.5)!
	c.cy(q0, q1)!
	c.cz(q1, q2)!
	c.swap(q0, q2)!
	c.ccx(q0, q1, q2)!

	mut topo := line_topology(3)!
	mut lay := identity_layout(3)!
	mut passes := [PassKind.decompose_to_basis]
	defer {
		unsafe {
			passes.free()
		}
	}
	cfg := CompileConfig{
		basis:            preset_basis_rz_sx_cx()
		cost_model:       CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           passes
		max_compiled_ops: 256
	}
	mut res := compile_circuit(&c, &topo, &lay, cfg)!
	mut comp := res.clone_circuit()!
	mut fin := res.clone_final_layout()!
	sv_orig := simulate_unitary_prefix(&c)!
	sv_comp := simulate_unitary_prefix(&comp)!
	fid := state_fidelity_permuted(sv_orig, sv_comp, &fin)!
	assert math.abs(fid - 1.0) < 1e-11
	unsafe {
		sv_orig.free()
		sv_comp.free()
	}
	fin.destroy()
	comp.destroy()
	res.destroy()
	lay.destroy()
	topo.destroy()
	c.destroy()
}

fn law_topo_connected(t &Topology, u int, v int) bool {
	return t.are_connected(u, v) or { false }
}

fn test_law_route_and_optimize_on_line_and_directed() ! {
	lim := quantum.preset_circuit_limits(4, 64)!
	mut c := quantum.new_circuit(4, 2, lim)!
	q0 := c.qubit(0)!
	q1 := c.qubit(1)!
	q2 := c.qubit(2)!
	q3 := c.qubit(3)!
	c.h(q0)!
	c.s(q0)!
	c.sdg(q0)!
	c.rz(q1, 0.3)!
	c.rz(q1, 0.7)!
	c.cx(q0, q3)!
	c.cz(q3, q1)!
	c.cx(q1, q2)!
	c.measure(q0, c.cbit(0)!)!
	c.measure(q3, c.cbit(1)!)!

	mut line := line_topology(4)!
	mut l2p := [3, 1, 0, 2]
	mut passes := [PassKind.cancel_inverses, .merge_rotations, .decompose_to_basis, .route_swaps]
	defer {
		unsafe {
			l2p.free()
			passes.free()
		}
	}
	mut lay := new_layout(l2p)!
	cfg := CompileConfig{
		basis:            preset_basis_rz_sx_cx()
		cost_model:       CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           passes
		max_compiled_ops: 256
	}
	mut res := compile_circuit(&c, &line, &lay, cfg)!
	mut comp := res.clone_circuit()!
	mut fin := res.clone_final_layout()!
	assert fin.is_bijective()
	for i in 0 .. comp.op_count() {
		op := comp.op_at(i)!
		if op.kind.arity() == 2 {
			assert law_topo_connected(&line, op.q0, op.q1)
		}
	}
	sv_orig := simulate_unitary_prefix(&c)!
	sv_comp := simulate_unitary_prefix(&comp)!
	fid := state_fidelity_permuted(sv_orig, sv_comp, &fin)!
	assert math.abs(fid - 1.0) < 1e-11
	unsafe {
		sv_orig.free()
		sv_comp.free()
	}
	fin.destroy()
	comp.destroy()
	res.destroy()
	lay.destroy()
	line.destroy()
	c.destroy()
}

fn test_law_directed_ring_reversal() ! {
	lim := quantum.preset_circuit_limits(4, 32)!
	mut c := quantum.new_circuit(3, 0, lim)!
	q0 := c.qubit(0)!
	q1 := c.qubit(1)!
	q2 := c.qubit(2)!
	c.h(q0)!
	c.x(q2)!
	c.cx(q1, q0)!
	c.cx(q2, q1)!

	mut dir := new_topology(3, .directed)!
	dir.add_edge(0, 1)!
	dir.add_edge(1, 2)!
	dir.add_edge(2, 0)!
	mut lay := identity_layout(3)!
	mut passes := [PassKind.decompose_to_basis, .route_swaps]
	defer {
		unsafe {
			passes.free()
		}
	}
	cfg := CompileConfig{
		basis:            preset_basis_clifford_t()
		cost_model:       CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           passes
		max_compiled_ops: 128
	}
	mut res := compile_circuit(&c, &dir, &lay, cfg)!
	mut comp := res.clone_circuit()!
	mut fin := res.clone_final_layout()!
	for i in 0 .. comp.op_count() {
		op := comp.op_at(i)!
		if op.kind.arity() == 2 {
			assert law_topo_connected(&dir, op.q0, op.q1)
		}
	}
	sv_orig := simulate_unitary_prefix(&c)!
	sv_comp := simulate_unitary_prefix(&comp)!
	fid := state_fidelity_permuted(sv_orig, sv_comp, &fin)!
	assert math.abs(fid - 1.0) < 1e-11
	unsafe {
		sv_orig.free()
		sv_comp.free()
	}
	fin.destroy()
	comp.destroy()
	res.destroy()
	lay.destroy()
	dir.destroy()
	c.destroy()
}

fn test_law_star_topology_routing_and_asymmetric_measurements() ! {
	lim := quantum.preset_circuit_limits(4, 32)!
	mut c := quantum.new_circuit(4, 2, lim)!
	defer {
		c.destroy()
	}
	q0 := c.qubit(0)!
	q1 := c.qubit(1)!
	q2 := c.qubit(2)!
	q3 := c.qubit(3)!
	c0 := c.cbit(0)!
	c1 := c.cbit(1)!
	c.h(q1)!
	c.cx(q1, q3)!
	c.cx(q2, q3)!
	c.measure(q0, c1)!
	c.measure(q3, c0)!

	// Star topology: hub 0 connected to leaves 1, 2, 3.
	mut star := new_topology(4, .undirected)!
	defer {
		star.destroy()
	}
	star.add_edge(0, 1)!
	star.add_edge(0, 2)!
	star.add_edge(0, 3)!

	mut lay := identity_layout(4)!
	defer {
		lay.destroy()
	}
	passes := [PassKind.route_swaps]
	defer {
		unsafe { passes.free() }
	}
	cfg := CompileConfig{
		basis:            BasisGateSet{
			allow_h:    true
			allow_cx:   true
			allow_swap: true
		}
		cost_model:       CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           passes
		max_compiled_ops: 64
	}
	mut res := compile_circuit(&c, &star, &lay, cfg)!
	defer {
		res.destroy()
	}
	mut comp := res.clone_circuit()!
	defer {
		comp.destroy()
	}
	mut fin := res.clone_final_layout()!
	defer {
		fin.destroy()
	}
	assert fin.is_bijective()

	mut meas_for_c0 := -1
	mut meas_for_c1 := -1
	for i in 0 .. comp.op_count() {
		op := comp.op_at(i)!
		if op.kind.arity() == 2 {
			assert law_topo_connected(&star, op.q0, op.q1)
		}
		if op.kind == .measure {
			if op.cbit == 0 {
				meas_for_c0 = op.q0
			} else if op.cbit == 1 {
				meas_for_c1 = op.q0
			}
		}
	}
	assert meas_for_c0 == fin.physical_of(3)!
	assert meas_for_c1 == fin.physical_of(0)!

	sv_orig := simulate_unitary_prefix(&c)!
	sv_comp := simulate_unitary_prefix(&comp)!
	defer {
		unsafe {
			sv_orig.free()
			sv_comp.free()
		}
	}
	fid := state_fidelity_permuted(sv_orig, sv_comp, &fin)!
	assert math.abs(fid - 1.0) < 1e-11
}
