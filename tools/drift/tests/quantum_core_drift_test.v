module main

import base.errors
import drift_v
import math
import quantum
import x.json2

fn run_core_case(mut ctx drift_v.DriftContext, case_id string) ! {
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
		'core_bell_circuit' {
			lim := quantum.preset_circuit_limits(4, 16)!
			mut c := quantum.new_circuit(2, 2, lim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			c0 := c.cbit(0)!
			c1 := c.cbit(1)!
			c.h(q0)!
			c.cx(q0, q1)!
			c.measure(q0, c0)!
			c.measure(q1, c1)!
			c.validate()!
			int_out = i64(c.op_count())
			int_sec = i64(c.depth()!)
			bool_out = c.is_clifford_only()
			bool_sec = quantum.has_physical_qubit_hardware()
		}
		'core_cross_circuit_handle' {
			lim := quantum.preset_circuit_limits(4, 16)!
			mut a := quantum.new_circuit(2, 0, lim)!
			defer {
				a.destroy()
			}
			mut b := quantum.new_circuit(2, 0, lim)!
			defer {
				b.destroy()
			}
			qa0 := a.qubit(0)!
			if _ := b.x(qa0) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(b.op_count())
		}
		'core_duplicate_cx_qubit' {
			lim := quantum.preset_circuit_limits(4, 16)!
			mut c := quantum.new_circuit(2, 0, lim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			c.h(q0)!
			if _ := c.cx(q0, q0) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(c.op_count())
		}
		'core_nan_angle_rejected' {
			lim := quantum.preset_circuit_limits(2, 8)!
			mut c := quantum.new_circuit(1, 0, lim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			before := c.op_count()
			if _ := c.rx(q0, math.nan()) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			if c.op_count() != before {
				return error('rejected rx mutated circuit op_count')
			}
		}
		'core_zero_limits' {
			z := quantum.CircuitLimits{}
			if _ := z.validate() {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'core_op_limit_exceeded' {
			lim_ops := int(ctx.when_int(case_id, 'int_limit')!)
			lim := quantum.CircuitLimits{
				max_qubits:    2
				max_cbits:     2
				max_ops:       lim_ops
				max_registers: 2
			}
			mut c := quantum.new_circuit(2, 0, lim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			for _ in 0 .. lim_ops {
				c.h(q0)!
			}
			if _ := c.x(q0) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(c.op_count())
		}
		'core_register_duplicate' {
			name := ctx.when_str(case_id, 'text_arg')!
			lim := quantum.preset_circuit_limits(4, 16)!
			mut c := quantum.new_circuit(4, 2, lim)!
			defer {
				c.destroy()
			}
			_ = c.register_quantum(name, 2)!
			mut dst := []u8{len: 32}
			defer {
				unsafe { dst.free() }
			}
			n := c.copy_register_name_into(0, mut dst)!
			text_out = dst[..n].bytestr()
			if _ := c.register_quantum(name, 1) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(c.register_count())
		}
		'core_single_qubit_analytic_matrix' {
			tol := 1e-12
			h00, h01, h10, h11 := quantum.single_qubit_matrix(quantum.Operation{
				kind: .h
				q0:   0
			})!
			s00, s01, s10, s11 := quantum.single_qubit_matrix(quantum.Operation{
				kind: .s
				q0:   0
			})!
			u00, u01, u10, u11 := quantum.single_qubit_matrix(quantum.Operation{
				kind:  .u3
				q0:    0
				theta: math.pi / 3.0
				phi:   math.pi / 4.0
				lam:   math.pi / 6.0
			})!
			inv_sq2 := 1.0 / math.sqrt2
			h_ok := h00.approx_eq(quantum.Complex{ re: inv_sq2, im: 0.0 }, tol)
				&& h01.approx_eq(quantum.Complex{ re: inv_sq2, im: 0.0 }, tol)
				&& h10.approx_eq(quantum.Complex{ re: inv_sq2, im: 0.0 }, tol)
				&& h11.approx_eq(quantum.Complex{ re: -inv_sq2, im: 0.0 }, tol)
			s_ok := s00.approx_eq(quantum.complex_one(), tol)
				&& s01.approx_eq(quantum.complex_zero(), tol)
				&& s10.approx_eq(quantum.complex_zero(), tol)
				&& s11.approx_eq(quantum.complex_i(), tol)
			// U^dag * U == I for U3
			d00 := u00.conj().mul(u00).add(u10.conj().mul(u10))
			d01 := u00.conj().mul(u01).add(u10.conj().mul(u11))
			d10 := u01.conj().mul(u00).add(u11.conj().mul(u10))
			d11 := u01.conj().mul(u01).add(u11.conj().mul(u11))
			u_unitary := d00.approx_eq(quantum.complex_one(), tol)
				&& d01.approx_eq(quantum.complex_zero(), tol)
				&& d10.approx_eq(quantum.complex_zero(), tol)
				&& d11.approx_eq(quantum.complex_one(), tol)
			// Analytic U3(pi/3, pi/4, pi/6):
			c6 := math.cos(math.pi / 6.0)
			s6 := math.sin(math.pi / 6.0)
			u3_ok := u00.approx_eq(quantum.Complex{ re: c6, im: 0.0 }, tol)
				&& u01.approx_eq(quantum.Complex{
					re: -math.cos(math.pi / 6.0) * s6
					im: -math.sin(math.pi / 6.0) * s6
				}, tol) && u10.approx_eq(quantum.Complex{
				re: math.cos(math.pi / 4.0) * s6
				im: math.sin(math.pi / 4.0) * s6
			}, tol) && u11.approx_eq(quantum.Complex{
				re: math.cos(math.pi / 4.0 + math.pi / 6.0) * c6
				im: math.sin(math.pi / 4.0 + math.pi / 6.0) * c6
			}, tol)
			bool_out = h_ok && s_ok && u_unitary && u3_ok
			int_out = 3
			float_out = h11.re
		}
		'core_copy_ops_too_small' {
			dst_len := int(ctx.when_int(case_id, 'int_limit')!)
			lim := quantum.preset_circuit_limits(2, 8)!
			mut c := quantum.new_circuit(2, 0, lim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			c.h(q0)!
			c.x(q0)!
			mut dst := []quantum.Operation{len: dst_len, init: quantum.Operation{
				kind: .ccx
				q0:   1
				q1:   0
				q2:   0
			}}
			defer {
				unsafe { dst.free() }
			}
			if _ := c.copy_ops_into(mut dst) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			bool_out = dst[0].kind == .ccx
		}
		'core_clone_independence' {
			lim := quantum.preset_circuit_limits(4, 16)!
			mut orig := quantum.new_circuit(2, 0, lim)!
			orig_id := orig.id()
			_ = orig.register_quantum('qreg0', 2)!
			q0 := orig.qubit(0)!
			q1 := orig.qubit(1)!
			orig.h(q0)!
			orig.cx(q0, q1)!
			mut cl := orig.clone()!
			defer {
				cl.destroy()
			}
			orig.destroy()
			mut reg_buf := []u8{len: 16}
			defer {
				unsafe { reg_buf.free() }
			}
			n_reg := cl.copy_register_name_into(0, mut reg_buf)!
			reg_name := reg_buf[..n_reg].bytestr()
			defer {
				unsafe { reg_name.free() }
			}
			op0 := cl.op_at(0)!
			op1 := cl.op_at(1)!
			ops_ok := cl.op_count() == 2 && op0.kind == .h && op0.q0 == 0 && op1.kind == .cx
				&& op1.q0 == 0 && op1.q1 == 1
			bool_out = cl.id() != orig_id && cl.id() != 0 && reg_name == 'qreg0' && ops_ok
			int_out = i64(cl.op_count())
			if _ := cl.x(q0) {
				bool_sec = false
			} else {
				bool_sec = errors.code_of(err) == quantum.err_cross_circuit_handle
				errors.destroy_error(err)
			}
		}
		'core_qubit_oob' {
			idx := int(ctx.when_int(case_id, 'int_input')!)
			lim := quantum.preset_circuit_limits(4, 16)!
			mut c := quantum.new_circuit(2, 0, lim)!
			defer {
				c.destroy()
			}
			if _ := c.qubit(idx) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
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

fn test_quantum_core_contract() ! {
	cases := [
		'bell-circuit-validates-and-depth',
		'cross-circuit-qubit-handle-rejected',
		'duplicate-control-target-rejected-atomic',
		'non-finite-rotation-angle-rejected',
		'zero-circuit-limits-fail-closed',
		'op-limit-exceeded-atomic',
		'register-layout-and-duplicate-name',
		'single-qubit-matrix-analytic-and-unitary',
		'copy-ops-into-undersized-dst-atomic',
		'clone-independent-id-and-handles',
		'qubit-index-out-of-bounds-rejected',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'quantum-core'
		test:     'tools.drift.tests.quantum_core_drift_test#test_quantum_core_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_core_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
