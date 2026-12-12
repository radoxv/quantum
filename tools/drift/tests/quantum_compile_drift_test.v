module main

import base.errors
import drift_v
import math
import quantum
import quantum.compile
import x.json2

fn drift_apply_1q_sv(mut sv []quantum.Complex, n int, q int, u00 quantum.Complex, u01 quantum.Complex, u10 quantum.Complex, u11 quantum.Complex) {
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

fn drift_apply_cx_sv(mut sv []quantum.Complex, n int, ctrl int, targ int) {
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

fn drift_apply_cz_sv(mut sv []quantum.Complex, n int, ctrl int, targ int) {
	dim := 1 << n
	mask := (1 << ctrl) | (1 << targ)
	for i in 0 .. dim {
		if (i & mask) == mask {
			sv[i] = sv[i].scale(-1.0)
		}
	}
}

fn drift_apply_swap_sv(mut sv []quantum.Complex, n int, q0 int, q1 int) {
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

fn drift_simulate_unitary_from(c &quantum.Circuit, init_sv []quantum.Complex) ![]quantum.Complex {
	n := c.num_qubits()
	dim := 1 << n
	mut sv := []quantum.Complex{len: dim}
	unsafe {
		sv.flags.set(.noslices)
	}
	for i in 0 .. dim {
		sv[i] = init_sv[i]
	}
	for i in 0 .. c.op_count() {
		op := c.op_at(i)!
		if !op.kind.is_unitary() {
			continue
		}
		if op.kind.arity() == 1 {
			u00, u01, u10, u11 := quantum.single_qubit_matrix(op)!
			drift_apply_1q_sv(mut sv, n, op.q0, u00, u01, u10, u11)
		} else if op.kind == .cx {
			drift_apply_cx_sv(mut sv, n, op.q0, op.q1)
		} else if op.kind == .cz {
			drift_apply_cz_sv(mut sv, n, op.q0, op.q1)
		} else if op.kind == .swap {
			drift_apply_swap_sv(mut sv, n, op.q0, op.q1)
		} else {
			unsafe { sv.free() }
			return error('unhandled unitary gate in drift_simulate_unitary_from: ${op.kind}')
		}
	}
	return sv
}

fn drift_unitary_equivalent_permuted(orig &quantum.Circuit, comp &quantum.Circuit, init_lay &compile.Layout, fin_lay &compile.Layout) !bool {
	n := fin_lay.num_qubits()
	dim := 1 << n
	mut init_orig := []quantum.Complex{len: dim}
	mut init_comp := []quantum.Complex{len: dim}
	unsafe {
		init_orig.flags.set(.noslices)
		init_comp.flags.set(.noslices)
	}
	defer {
		unsafe {
			init_orig.free()
			init_comp.free()
		}
	}
	mut ref_phase := quantum.complex_zero()
	for k in 0 .. dim + 1 {
		for i in 0 .. dim {
			init_orig[i] = quantum.complex_zero()
			init_comp[i] = quantum.complex_zero()
		}
		if k < dim {
			init_orig[k] = quantum.complex_one()
			mut p_idx := 0
			for q in 0 .. n {
				if ((k >> q) & 1) != 0 {
					p := init_lay.physical_of(q)!
					p_idx |= (1 << p)
				}
			}
			init_comp[p_idx] = quantum.complex_one()
		} else {
			// Superposition probe to catch any relative phase drift across basis states.
			inv_norm := 1.0 / math.sqrt(f64(dim))
			for l_idx in 0 .. dim {
				amp := match l_idx % 4 {
					0 { quantum.Complex{ re: inv_norm, im: 0.0 } }
					1 { quantum.Complex{ re: 0.0, im: inv_norm } }
					2 { quantum.Complex{ re: -inv_norm, im: 0.0 } }
					else { quantum.Complex{ re: inv_norm * 0.5, im: inv_norm * 0.5 } }
				}
				init_orig[l_idx] = amp
				mut p_idx := 0
				for q in 0 .. n {
					if ((l_idx >> q) & 1) != 0 {
						p := init_lay.physical_of(q)!
						p_idx |= (1 << p)
					}
				}
				init_comp[p_idx] = amp
			}
		}
		sv_orig := drift_simulate_unitary_from(orig, init_orig)!
		sv_comp := drift_simulate_unitary_from(comp, init_comp)!
		mut overlap := quantum.complex_zero()
		mut norm_orig := 0.0
		for l_idx in 0 .. dim {
			mut p_idx := 0
			for q in 0 .. n {
				if ((l_idx >> q) & 1) != 0 {
					p := fin_lay.physical_of(q)!
					p_idx |= (1 << p)
				}
			}
			norm_orig += sv_orig[l_idx].norm_sq()
			overlap = overlap.add(sv_orig[l_idx].conj().mul(sv_comp[p_idx]))
		}
		unsafe {
			sv_orig.free()
			sv_comp.free()
		}
		if k == 0 {
			if math.abs(overlap.norm_sq() - 1.0) >= 1e-11 {
				return false
			}
			ref_phase = overlap
		} else {
			expected := ref_phase.scale(norm_orig)
			if !overlap.approx_eq(expected, 1e-11) {
				return false
			}
		}
	}
	return true
}

fn default_cost_model() compile.CostModel {
	return compile.CostModel{
		single_qubit_cost: 1.0
		two_qubit_cost:    10.0
		swap_cost:         30.0
		depth_weight:      1.0
	}
}

fn run_compile_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut status := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut bool_out := false
	mut bool_sec := false
	mut float_out := f64(0.0)
	mut text_out := ''
	observed_writes := []string{}

	match op {
		'compile_cancel_inverses' {
			lim := quantum.preset_circuit_limits(2, 16)!
			mut c_no_bar := quantum.new_circuit(2, 0, lim)!
			defer {
				c_no_bar.destroy()
			}
			q0 := c_no_bar.qubit(0)!
			q1 := c_no_bar.qubit(1)!
			c_no_bar.h(q0)!
			c_no_bar.h(q0)!
			c_no_bar.cx(q0, q1)!
			c_no_bar.cx(q0, q1)!

			mut c_bar := quantum.new_circuit(2, 0, lim)!
			defer {
				c_bar.destroy()
			}
			bq0 := c_bar.qubit(0)!
			c_bar.h(bq0)!
			c_bar.barrier(bq0)!
			c_bar.h(bq0)!

			mut topo := compile.line_topology(2)!
			defer {
				topo.destroy()
			}
			mut lay := compile.identity_layout(2)!
			defer {
				lay.destroy()
			}
			cfg := compile.CompileConfig{
				basis:            compile.preset_basis_clifford_t()
				cost_model:       default_cost_model()
				passes:           [.cancel_inverses]
				max_compiled_ops: 32
			}
			mut r1 := compile.compile_circuit(&c_no_bar, &topo, &lay, cfg)!
			defer {
				r1.destroy()
			}
			mut r2 := compile.compile_circuit(&c_bar, &topo, &lay, cfg)!
			defer {
				r2.destroy()
			}
			int_out = i64(r1.op_count())
			int_sec = i64(r2.op_count())
			bool_out = r1.op_count() == 0 && r2.op_count() == 3
		}
		'compile_merge_rotations' {
			lim := quantum.preset_circuit_limits(2, 16)!
			mut c := quantum.new_circuit(1, 0, lim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			c.rz(q0, 0.4)!
			c.rz(q0, 0.6)!
			mut topo := compile.line_topology(1)!
			defer {
				topo.destroy()
			}
			mut lay := compile.identity_layout(1)!
			defer {
				lay.destroy()
			}
			cfg := compile.CompileConfig{
				basis:            compile.preset_basis_rz_sx_cx()
				cost_model:       default_cost_model()
				passes:           [.merge_rotations]
				max_compiled_ops: 16
			}
			mut res := compile.compile_circuit(&c, &topo, &lay, cfg)!
			defer {
				res.destroy()
			}
			mut comp := res.clone_circuit()!
			defer {
				comp.destroy()
			}
			int_out = i64(comp.op_count())
			if comp.op_count() == 1 {
				float_out = comp.op_at(0)!.theta
			}
		}
		'compile_decompose_basis' {
			lim := quantum.preset_circuit_limits(2, 16)!
			mut c := quantum.new_circuit(2, 0, lim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			c.swap(q0, q1)!
			c.cz(q0, q1)!
			mut topo := compile.line_topology(2)!
			defer {
				topo.destroy()
			}
			mut lay := compile.identity_layout(2)!
			defer {
				lay.destroy()
			}
			basis := compile.preset_basis_clifford_t()
			cfg := compile.CompileConfig{
				basis:            basis
				cost_model:       default_cost_model()
				passes:           [.decompose_to_basis]
				max_compiled_ops: 32
			}
			mut res := compile.compile_circuit(&c, &topo, &lay, cfg)!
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
			int_out = i64(comp.op_count())
			mut all_in_basis := true
			for i in 0 .. comp.op_count() {
				if !basis.supports(comp.op_at(i)!.kind) {
					all_in_basis = false
				}
			}
			bool_out = all_in_basis && drift_unitary_equivalent_permuted(&c, &comp, &lay, &fin)!
		}
		'compile_route_line_4q' {
			lim := quantum.preset_circuit_limits(4, 32)!
			mut c := quantum.new_circuit(4, 2, lim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q3 := c.qubit(3)!
			c.h(q0)!
			c.cx(q0, q3)!
			c.measure(q0, c.cbit(0)!)!
			c.measure(q3, c.cbit(1)!)!
			mut topo := compile.line_topology(4)!
			defer {
				topo.destroy()
			}
			mut lay := compile.identity_layout(4)!
			defer {
				lay.destroy()
			}
			cfg := compile.CompileConfig{
				basis:            compile.BasisGateSet{
					allow_h:    true
					allow_cx:   true
					allow_swap: true
				}
				cost_model:       default_cost_model()
				passes:           [.route_swaps]
				max_compiled_ops: 64
			}
			mut res := compile.compile_circuit(&c, &topo, &lay, cfg)!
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
			int_out = i64(res.inserted_swaps)
			mut all_adj := true
			for i in 0 .. comp.op_count() {
				cop := comp.op_at(i)!
				if cop.kind.arity() == 2 && !topo.are_connected(cop.q0, cop.q1)! {
					all_adj = false
				}
			}
			bool_out = all_adj && fin.is_bijective()
			bool_sec = drift_unitary_equivalent_permuted(&c, &comp, &lay, &fin)!
		}
		'compile_directed_cx_reversal' {
			lim := quantum.preset_circuit_limits(2, 16)!
			mut c := quantum.new_circuit(2, 0, lim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			c.cx(q1, q0)!
			mut dir := compile.new_topology(2, .directed)!
			defer {
				dir.destroy()
			}
			dir.add_edge(0, 1)!
			mut lay := compile.identity_layout(2)!
			defer {
				lay.destroy()
			}
			cfg := compile.CompileConfig{
				basis:            compile.preset_basis_clifford_t()
				cost_model:       default_cost_model()
				passes:           [.route_swaps]
				max_compiled_ops: 32
			}
			mut res := compile.compile_circuit(&c, &dir, &lay, cfg)!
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
			int_out = i64(comp.op_count())
			mut edges_ok := true
			for i in 0 .. comp.op_count() {
				cop := comp.op_at(i)!
				if cop.kind.arity() == 2 && !dir.are_connected(cop.q0, cop.q1)! {
					edges_ok = false
				}
			}
			bool_out = edges_ok && drift_unitary_equivalent_permuted(&c, &comp, &lay, &fin)!
		}
		'compile_disconnected_topology' {
			lim := quantum.preset_circuit_limits(3, 16)!
			mut c := quantum.new_circuit(3, 0, lim)!
			defer {
				c.destroy()
			}
			c.cx(c.qubit(0)!, c.qubit(2)!)!
			mut disc := compile.new_topology(3, .undirected)!
			defer {
				disc.destroy()
			}
			disc.add_edge(0, 1)!
			mut lay := compile.identity_layout(3)!
			defer {
				lay.destroy()
			}
			cfg := compile.CompileConfig{
				basis:            compile.preset_basis_clifford_t()
				cost_model:       default_cost_model()
				passes:           [.route_swaps]
				max_compiled_ops: 16
			}
			if _ := compile.compile_circuit(&c, &disc, &lay, cfg) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'compile_non_bijective_layout' {
			if _ := compile.new_layout([0, 0, 1]) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'compile_unsupported_lowering' {
			lim := quantum.preset_circuit_limits(2, 16)!
			mut c := quantum.new_circuit(2, 0, lim)!
			defer {
				c.destroy()
			}
			c.u3(c.qubit(0)!, 0.5, 0.2, 0.3)!
			mut topo := compile.line_topology(2)!
			defer {
				topo.destroy()
			}
			mut lay := compile.identity_layout(2)!
			defer {
				lay.destroy()
			}
			cfg := compile.CompileConfig{
				basis:            compile.preset_basis_clifford_t()
				cost_model:       default_cost_model()
				passes:           [.decompose_to_basis]
				max_compiled_ops: 16
			}
			if _ := compile.compile_circuit(&c, &topo, &lay, cfg) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'compile_op_limit_exceeded' {
			max_ops := int(ctx.when_int(case_id, 'int_limit')!)
			lim := quantum.preset_circuit_limits(2, 16)!
			mut c := quantum.new_circuit(2, 0, lim)!
			defer {
				c.destroy()
			}
			c.swap(c.qubit(0)!, c.qubit(1)!)!
			mut topo := compile.line_topology(2)!
			defer {
				topo.destroy()
			}
			mut lay := compile.identity_layout(2)!
			defer {
				lay.destroy()
			}
			cfg := compile.CompileConfig{
				basis:            compile.preset_basis_clifford_t()
				cost_model:       default_cost_model()
				passes:           [.decompose_to_basis]
				max_compiled_ops: max_ops
			}
			if _ := compile.compile_circuit(&c, &topo, &lay, cfg) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'compile_self_loop_edge' {
			mut topo := compile.new_topology(3, .undirected)!
			defer {
				topo.destroy()
			}
			before := topo.edge_count()
			if _ := topo.add_edge(1, 1) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			if topo.edge_count() != before {
				return error('self-loop add_edge mutated edge_count')
			}
		}
		'compile_cost_model_exact' {
			lim := quantum.preset_circuit_limits(2, 16)!
			mut c := quantum.new_circuit(2, 0, lim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			c.h(q0)!
			c.cx(q0, q1)!
			m := default_cost_model()
			rep := m.evaluate(&c)!
			int_out = i64(rep.depth)
			float_out = rep.total_cost
		}
		else {
			return error('unsupported operation: ${op}')
		}
	}

	mut obs_map := map[string]json2.Any{}
	obs_map['ok'] = json2.Any(ok)
	obs_map['error_code'] = json2.Any(err_code)
	obs_map['category'] = json2.Any(category)
	obs_map['status'] = json2.Any(status)
	obs_map['int_output'] = json2.Any(int_out)
	obs_map['int_secondary'] = json2.Any(int_sec)
	obs_map['bool_output'] = json2.Any(bool_out)
	obs_map['bool_secondary'] = json2.Any(bool_sec)
	obs_map['float_output'] = json2.Any(float_out)
	obs_map['text_output'] = json2.Any(text_out)
	obs := json2.Any(obs_map).json_str()
	defer {
		unsafe {
			obs.free()
			if err_code != '' {
				err_code.free()
			}
			if text_out != '' {
				text_out.free()
			}
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, observed_writes)
	}
}

fn test_quantum_compile_contract() ! {
	cases := [
		'cancel-inverses-and-barrier-fence',
		'merge-rotations-combines-rz',
		'decompose-swap-and-cz-equivalent',
		'route-swaps-on-line-topology-equivalent',
		'directed-topology-cx-reversal',
		'disconnected-topology-fails-closed',
		'non-bijective-layout-rejected',
		'unsupported-gate-lowering-rejected',
		'compiled-ops-limit-exceeded',
		'topology-self-loop-rejected',
		'cost-model-exact-arithmetic',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'quantum-compile'
		test:     'tools.drift.tests.quantum_compile_drift_test#test_quantum_compile_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_compile_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
