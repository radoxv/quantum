module compile_test

import base.errors
import math
import quantum
import quantum.compile

fn topo_connected(t &compile.Topology, u int, v int) bool {
	return t.are_connected(u, v) or {
		errors.destroy_error(err)
		false
	}
}

fn test_topology_constructors_and_edges() {
	mut line := compile.line_topology(4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert line.is_valid()
	assert line.num_qubits() == 4
	assert line.mode() == .undirected
	assert line.edge_count() == 3
	assert line.is_connected_graph()
	assert topo_connected(&line, 0, 1)
	assert topo_connected(&line, 1, 0)
	assert !topo_connected(&line, 0, 2)
	assert (line.shortest_path_distance(0, 3) or {
		errors.destroy_error(err)
		-1
	}) == 3

	mut ring := compile.ring_topology(4) or {
		errors.destroy_error(err)
		line.destroy()
		assert false
		return
	}
	assert ring.edge_count() == 4
	assert (ring.shortest_path_distance(0, 3) or {
		errors.destroy_error(err)
		-1
	}) == 1
	assert ring.is_connected_graph()
	ring.destroy()

	if _ := line.add_edge(1, 1) {
		assert false, 'self-loop should fail'
	} else {
		assert errors.code_of(err) == compile.err_invalid_edge
		errors.destroy_error(err)
	}
	assert line.edge_count() == 3

	if _ := line.add_edge(0, 1) {
		assert false, 'duplicate edge should fail'
	} else {
		assert errors.code_of(err) == compile.err_invalid_edge
		errors.destroy_error(err)
	}

	if _ := line.add_edge(0, 4) {
		assert false, 'oob edge should fail'
	} else {
		assert errors.code_of(err) == compile.err_out_of_bounds
		errors.destroy_error(err)
	}

	mut cl := line.clone() or {
		errors.destroy_error(err)
		line.destroy()
		assert false
		return
	}
	assert cl.edge_count() == 3
	line.destroy()
	line.destroy()
	assert !line.is_valid()
	assert cl.is_valid()
	cl.destroy()
}

fn test_topology_directed_and_disconnected() ! {
	mut dir := compile.new_topology(3, .directed)!
	dir.add_edge(0, 1)!
	dir.add_edge(1, 2)!
	assert topo_connected(&dir, 0, 1)
	assert !topo_connected(&dir, 1, 0)
	assert dir.shortest_path_distance(0, 2)! == 2
	assert !dir.is_connected_graph()
	if _ := dir.shortest_path_distance(2, 0) {
		assert false, 'reverse path in directed chain should fail'
	} else {
		assert errors.code_of(err) == compile.err_disconnected_topology
		errors.destroy_error(err)
	}
	dir.add_edge(2, 0)!
	assert dir.is_connected_graph()
	assert dir.shortest_path_distance(2, 0)! == 1
	dir.destroy()
}

fn test_basis_and_layout_invariants() ! {
	zero_b := compile.BasisGateSet{}
	if _ := zero_b.validate() {
		assert false, 'zero BasisGateSet should fail'
	} else {
		assert errors.code_of(err) == compile.err_invalid_config
		errors.destroy_error(err)
	}
	ct := compile.preset_basis_clifford_t()
	ct.validate()!
	assert ct.supports(.h)
	assert ct.supports(.cx)
	assert ct.supports(.measure)
	assert ct.supports(.barrier)
	assert ct.supports(.reset)
	assert !ct.supports(.u3)
	assert !ct.supports(.unset)

	mut l2p_bad := [0, 0, 1]
	defer {
		unsafe {
			l2p_bad.free()
		}
	}
	if _ := compile.new_layout(l2p_bad) {
		assert false, 'non-bijective layout should fail'
	} else {
		assert errors.code_of(err) == compile.err_invalid_layout
		errors.destroy_error(err)
	}

	mut l2p := [2, 0, 1]
	defer {
		unsafe {
			l2p.free()
		}
	}
	mut l := compile.new_layout(l2p)!
	defer {
		l.destroy()
	}
	assert l.is_bijective()
	assert l.physical_of(0)! == 2
	assert l.logical_of(2)! == 0
	l.apply_swap(0, 2)!
	assert l.is_bijective()
	assert l.physical_of(0)! == 0
	assert l.physical_of(1)! == 2
	if _ := l.apply_swap(1, 1) {
		assert false, 'self-swap should fail'
	} else {
		assert errors.code_of(err) == compile.err_invalid_layout
		errors.destroy_error(err)
	}
	l.destroy()
	l.destroy()
}

fn test_cost_model_and_config_validation() ! {
	zero_m := compile.CostModel{}
	if _ := zero_m.validate() {
		assert false, 'zero CostModel should fail'
	} else {
		assert errors.code_of(err) == compile.err_invalid_config
		errors.destroy_error(err)
	}
	m := compile.CostModel{
		single_qubit_cost: 1.0
		two_qubit_cost:    10.0
		swap_cost:         30.0
		depth_weight:      1.0
	}
	m.validate()!
	lim := quantum.preset_circuit_limits(4, 16)!
	mut c := quantum.new_circuit(2, 0, lim)!
	q0 := c.qubit(0)!
	q1 := c.qubit(1)!
	c.h(q0)!
	c.cx(q0, q1)!
	rep := m.evaluate(&c)!
	assert rep.single_qubit_gates == 1
	assert rep.two_qubit_gates == 1
	assert rep.depth == 2
	assert math.abs(rep.total_cost - 13.0) < 1e-12
	c.destroy()
}

fn test_passes_cancel_merge_decompose_and_route() ! {
	lim := quantum.preset_circuit_limits(4, 32)!
	mut c := quantum.new_circuit(4, 2, lim)!
	q0 := c.qubit(0)!
	q1 := c.qubit(1)!
	q3 := c.qubit(3)!
	c0 := c.cbit(0)!
	c1 := c.cbit(1)!
	c.h(q0)!
	c.x(q0)!
	c.x(q0)!
	c.h(q0)!
	c.rz(q1, 0.4)!
	c.rz(q1, 0.6)!
	c.h(q0)!
	c.cx(q0, q3)!
	c.measure(q0, c0)!
	c.measure(q3, c1)!

	mut topo := compile.line_topology(4)!
	mut lay := compile.identity_layout(4)!
	mut passes := [compile.PassKind.cancel_inverses, .merge_rotations, .decompose_to_basis,
		.route_swaps]
	defer {
		unsafe {
			passes.free()
		}
	}
	cfg := compile.CompileConfig{
		basis:            compile.BasisGateSet{
			allow_h:    true
			allow_x:    true
			allow_rz:   true
			allow_cx:   true
			allow_swap: true
		}
		cost_model:       compile.CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           passes
		max_compiled_ops: 64
	}
	mut res := compile.compile_circuit(&c, &topo, &lay, cfg)!
	defer {
		res.destroy()
	}
	assert res.is_valid()
	assert res.inserted_swaps == 2
	mut fin := res.clone_final_layout()!
	defer {
		fin.destroy()
	}
	mut out_c := res.take_circuit()!
	defer {
		out_c.destroy()
	}
	assert !res.is_valid()
	mut meas_count := 0
	for i in 0 .. out_c.op_count() {
		op := out_c.op_at(i)!
		if op.kind == .measure {
			meas_count++
			if op.cbit == 0 {
				assert op.q0 == fin.physical_of(0)!
			}
		}
	}
	assert meas_count == 2
	lay.destroy()
	topo.destroy()
	c.destroy()
}

fn test_compile_fail_closed_errors() ! {
	lim := quantum.preset_circuit_limits(4, 16)!
	mut c := quantum.new_circuit(3, 0, lim)!
	defer {
		c.destroy()
	}
	q0 := c.qubit(0)!
	q2 := c.qubit(2)!
	c.u3(q0, 0.5, 0.2, 0.3)!
	c.cx(q0, q2)!

	mut disc := compile.new_topology(3, .undirected)!
	defer {
		disc.destroy()
	}
	disc.add_edge(0, 1)!
	mut lay := compile.identity_layout(3)!
	defer {
		lay.destroy()
	}
	mut passes_ct := [compile.PassKind.decompose_to_basis]
	mut passes_rt := [compile.PassKind.route_swaps]
	defer {
		unsafe {
			passes_ct.free()
			passes_rt.free()
		}
	}
	cfg_ct := compile.CompileConfig{
		basis:            compile.preset_basis_clifford_t()
		cost_model:       compile.CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           passes_ct
		max_compiled_ops: 16
	}
	if _ := compile.compile_circuit(&c, &disc, &lay, cfg_ct) {
		assert false, 'u3 into clifford+t should fail'
	} else {
		assert errors.code_of(err) == compile.err_unsupported_gate_lowering
		errors.destroy_error(err)
	}

	mut c2 := quantum.new_circuit(3, 0, lim)!
	c2.cx(c2.qubit(0)!, c2.qubit(2)!)!
	cfg_route := compile.CompileConfig{
		basis:            compile.preset_basis_clifford_t()
		cost_model:       compile.CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           passes_rt
		max_compiled_ops: 16
	}
	if _ := compile.compile_circuit(&c2, &disc, &lay, cfg_route) {
		assert false, 'disconnected topology should fail'
	} else {
		assert errors.code_of(err) == compile.err_disconnected_topology
		errors.destroy_error(err)
	}

	mut line3 := compile.line_topology(3)!
	cfg_small := compile.CompileConfig{
		basis:            compile.preset_basis_clifford_t()
		cost_model:       compile.CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           passes_rt
		max_compiled_ops: 2
	}
	if _ := compile.compile_circuit(&c2, &line3, &lay, cfg_small) {
		assert false, 'exceeding max_compiled_ops should fail'
	} else {
		assert errors.code_of(err) == compile.err_limit_exceeded
		errors.destroy_error(err)
	}
	line3.destroy()
	c2.destroy()
	c.destroy()
}

fn test_compile_review_fixes() ! {
	lim := quantum.preset_circuit_limits(4, 32)!
	mut c := quantum.new_circuit(2, 0, lim)!
	defer {
		c.destroy()
	}
	q0 := c.qubit(0)!
	huge := math.ldexp(2.0 * math.pi, 54)
	c.rz(q0, huge)!
	c.rz(q0, 0.5)!

	mut topo := compile.line_topology(2)!
	defer {
		topo.destroy()
	}
	mut lay := compile.identity_layout(2)!
	defer {
		lay.destroy()
	}

	// Duplicate .route_swaps in passes fails CompileConfig.validate().
	dup_passes := [compile.PassKind.route_swaps, .route_swaps]
	defer {
		unsafe { dup_passes.free() }
	}
	dup_cfg := compile.CompileConfig{
		basis:            compile.preset_basis_clifford_t()
		cost_model:       compile.CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           dup_passes
		max_compiled_ops: 32
	}
	if _ := dup_cfg.validate() {
		assert false
	} else {
		assert errors.code_of(err) == compile.err_invalid_config
		errors.destroy_error(err)
	}

	// merge_rotations preserves huge (>1e6) rotations unmerged.
	merge_passes := [compile.PassKind.merge_rotations]
	defer {
		unsafe { merge_passes.free() }
	}
	m_cfg := compile.CompileConfig{
		basis:            compile.preset_basis_rz_sx_cx()
		cost_model:       dup_cfg.cost_model
		passes:           merge_passes
		max_compiled_ops: 16
	}
	mut m_res := compile.compile_circuit(&c, &topo, &lay, m_cfg)!
	defer {
		m_res.destroy()
	}
	assert m_res.op_count() == 2

	// CostModel barrier depth matches Circuit.depth(), and 0 * Inf does not yield NaN.
	mut cb := quantum.new_circuit(2, 0, lim)!
	defer {
		cb.destroy()
	}
	bq0 := cb.qubit(0)!
	bq1 := cb.qubit(1)!
	cb.h(bq0)!
	cb.barrier(bq0)!
	cb.barrier(bq1)!
	cb.x(bq0)!
	inf_cm := compile.CostModel{
		single_qubit_cost: 1.0
		two_qubit_cost:    1e308
		swap_cost:         30.0
		depth_weight:      1.0
	}
	rep_eval := inf_cm.evaluate(&cb)!
	assert rep_eval.depth == cb.depth()!
	assert math.is_finite(rep_eval.total_cost)

	// Directed SWAP legality: one-way edge 0->1 without H cannot route SWAP.
	mut cs := quantum.new_circuit(2, 0, lim)!
	defer {
		cs.destroy()
	}
	cs.swap(cs.qubit(0)!, cs.qubit(1)!)!
	mut dir := compile.new_topology(2, .directed)!
	defer {
		dir.destroy()
	}
	dir.add_edge(0, 1)!
	route_passes := [compile.PassKind.route_swaps]
	defer {
		unsafe { route_passes.free() }
	}
	no_h_cfg := compile.CompileConfig{
		basis:            compile.BasisGateSet{
			allow_cx:   true
			allow_swap: true
		}
		cost_model:       dup_cfg.cost_model
		passes:           route_passes
		max_compiled_ops: 32
	}
	if mut sr := compile.compile_circuit(&cs, &dir, &lay, no_h_cfg) {
		sr.destroy()
		assert false
	} else {
		assert errors.code_of(err) == compile.err_disconnected_topology
		errors.destroy_error(err)
	}
}

fn test_hardening_compile_after_cost_overflow_and_y_lowering() ! {
	lim := quantum.preset_circuit_limits(4, 32)!

	// BUG-4: before_cost is finite (3 ccx * 2*1.0 = 6.0), but after_cost overflows f64
	// (27 single-qubit gates * 1e307 = +Inf); error return must not leak layouts/ops under LSan.
	mut c_ovf := quantum.new_circuit(3, 0, lim)!
	defer {
		c_ovf.destroy()
	}
	oq0 := c_ovf.qubit(0)!
	oq1 := c_ovf.qubit(1)!
	oq2 := c_ovf.qubit(2)!
	c_ovf.ccx(oq0, oq1, oq2)!
	c_ovf.ccx(oq0, oq1, oq2)!
	c_ovf.ccx(oq0, oq1, oq2)!

	mut topo3 := compile.line_topology(3)!
	defer {
		topo3.destroy()
	}
	mut lay3 := compile.identity_layout(3)!
	defer {
		lay3.destroy()
	}
	decomp_passes := [compile.PassKind.decompose_to_basis]
	defer {
		unsafe { decomp_passes.free() }
	}
	ovf_cfg := compile.CompileConfig{
		basis:            compile.preset_basis_clifford_t()
		cost_model:       compile.CostModel{
			single_qubit_cost: 1e307
			two_qubit_cost:    1.0
			swap_cost:         1.0
			depth_weight:      0.0
		}
		passes:           decomp_passes
		max_compiled_ops: 64
	}
	if mut r_ovf := compile.compile_circuit(&c_ovf, &topo3, &lay3, ovf_cfg) {
		r_ovf.destroy()
		assert false
	} else {
		assert errors.code_of(err) == compile.err_invalid_config
		errors.destroy_error(err)
	}

	// BUG-5: Lowering Y gate into {X, Z} (and {X, Z, RY}) without S/Sdg/RZ must succeed.
	mut cy := quantum.new_circuit(1, 0, lim)!
	defer {
		cy.destroy()
	}
	cy.y(cy.qubit(0)!)!
	mut topo1 := compile.line_topology(1)!
	defer {
		topo1.destroy()
	}
	mut lay1 := compile.identity_layout(1)!
	defer {
		lay1.destroy()
	}
	xz_basis := compile.BasisGateSet{
		allow_x: true
		allow_z: true
	}
	mut r_xz := compile.compile_circuit(&cy, &topo1, &lay1, compile.CompileConfig{
		basis:            xz_basis
		cost_model:       compile.CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           decomp_passes
		max_compiled_ops: 16
	})!
	defer {
		r_xz.destroy()
	}
	mut comp_xz := r_xz.clone_circuit()!
	defer {
		comp_xz.destroy()
	}
	assert comp_xz.op_count() == 2
	for i in 0 .. comp_xz.op_count() {
		assert xz_basis.supports(comp_xz.op_at(i)!.kind)
	}

	// Adv M3: {X, phase, RY} with max_compiled_ops=1 must prefer 1-op RY(pi) over 3-op conjugation,
	// and mixed {X, S, Tdg} must lower Y cleanly via Tdg, Tdg, X, S.
	ry_basis := compile.BasisGateSet{
		allow_x:     true
		allow_phase: true
		allow_ry:    true
	}
	mut r_ry := compile.compile_circuit(&cy, &topo1, &lay1, compile.CompileConfig{
		basis:            ry_basis
		cost_model:       compile.CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           decomp_passes
		max_compiled_ops: 1
	})!
	defer {
		r_ry.destroy()
	}
	assert r_ry.op_count() == 1

	mixed_basis := compile.BasisGateSet{
		allow_x:   true
		allow_s:   true
		allow_tdg: true
	}
	mut r_mix := compile.compile_circuit(&cy, &topo1, &lay1, compile.CompileConfig{
		basis:            mixed_basis
		cost_model:       compile.CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           decomp_passes
		max_compiled_ops: 8
	})!
	defer {
		r_mix.destroy()
	}
	mut comp_mix := r_mix.clone_circuit()!
	defer {
		comp_mix.destroy()
	}
	assert comp_mix.op_count() == 4
	for i in 0 .. comp_mix.op_count() {
		assert mixed_basis.supports(comp_mix.op_at(i)!.kind)
	}
}
