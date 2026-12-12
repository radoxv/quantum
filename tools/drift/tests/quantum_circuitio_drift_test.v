module main

import base.errors
import codec.json
import drift_v
import math
import quantum
import quantum.circuitio
import x.json2

fn default_io_limits() circuitio.IoLimits {
	return circuitio.IoLimits{
		max_input_bytes:  4096
		max_output_bytes: 4096
		max_lines:        128
		max_diagnostics:  16
		circuit_limits:   quantum.CircuitLimits{
			max_qubits:    8
			max_cbits:     8
			max_ops:       64
			max_registers: 16
		}
	}
}

fn diag_kind_name(k circuitio.DiagnosticKind) string {
	return match k {
		.unset { 'unset' }
		.none_valid { 'none_valid' }
		.syntax_invalid { 'syntax_invalid' }
		.unsupported_gate { 'unsupported_gate' }
		.unsupported_control_flow { 'unsupported_control_flow' }
		.profile_violation { 'profile_violation' }
		.limit_exceeded { 'limit_exceeded' }
		.semantic_invalid { 'semantic_invalid' }
	}
}

fn run_circuitio_case(mut ctx drift_v.DriftContext, case_id string) ! {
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

	lim := default_io_limits()

	match op {
		'circuitio_qasm3_roundtrip' {
			src := ctx.when_str(case_id, 'text_arg')!
			mut res := circuitio.parse_qasm(src, .openqasm_3, lim)!
			defer {
				res.destroy()
			}
			mut c1 := res.clone_circuit()!
			defer {
				c1.destroy()
			}
			op1 := c1.op_at(1)!
			int_sec = i64(op1.q0)
			qasm_out := circuitio.to_qasm(&c1, .openqasm_3, lim)!
			defer {
				unsafe { qasm_out.free() }
			}
			mut res2 := circuitio.parse_qasm(qasm_out, .openqasm_3, lim)!
			defer {
				res2.destroy()
			}
			mut c2 := res2.clone_circuit()!
			defer {
				c2.destroy()
			}
			int_out = i64(c2.op_count())
			mut eq := c1.op_count() == c2.op_count() && op1.kind == .cx && op1.q0 == 1
				&& op1.q1 == 0
			for i in 0 .. c1.op_count() {
				a := c1.op_at(i)!
				b := c2.op_at(i)!
				if a.kind != b.kind || a.q0 != b.q0 || a.q1 != b.q1 || a.q2 != b.q2
					|| a.cbit != b.cbit {
					eq = false
				}
			}
			bool_out = eq
		}
		'circuitio_qasm2_roundtrip' {
			src := ctx.when_str(case_id, 'text_arg')!
			mut res := circuitio.parse_qasm(src, .openqasm_2, lim)!
			defer {
				res.destroy()
			}
			mut c1 := res.clone_circuit()!
			defer {
				c1.destroy()
			}
			op0 := c1.op_at(0)!
			op1 := c1.op_at(1)!
			op2 := c1.op_at(2)!
			qasm_out := circuitio.to_qasm(&c1, .openqasm_2, lim)!
			defer {
				unsafe { qasm_out.free() }
			}
			mut res2 := circuitio.parse_qasm(qasm_out, .openqasm_2, lim)!
			defer {
				res2.destroy()
			}
			mut c2 := res2.clone_circuit()!
			defer {
				c2.destroy()
			}
			rt_op0 := c2.op_at(0)!
			rt_op1 := c2.op_at(1)!
			rt_op2 := c2.op_at(2)!
			int_out = i64(c2.op_count())
			parsed_ok := c1.op_count() == 3 && op0.kind == .rx && op0.q0 == 0
				&& math.abs(op0.theta - math.pi / 2.0) < 1e-12 && op1.kind == .cx && op1.q0 == 0
				&& op1.q1 == 1 && op2.kind == .measure && op2.q0 == 1 && op2.cbit == 1
			rt_ok := c2.op_count() == 3 && rt_op0.kind == .rx && rt_op0.q0 == 0
				&& math.abs(rt_op0.theta - math.pi / 2.0) < 1e-12 && rt_op1.kind == .cx
				&& rt_op1.q0 == 0 && rt_op1.q1 == 1 && rt_op2.kind == .measure
				&& rt_op2.q0 == 1 && rt_op2.cbit == 1
			bool_out = parsed_ok && rt_ok
		}
		'circuitio_unsupported_control_flow' {
			src := ctx.when_str(case_id, 'text_arg')!
			mut d := circuitio.diagnose_qasm(src, .openqasm_3, lim)!
			defer {
				d.destroy()
			}
			status = diag_kind_name(d.kind)
			int_out = i64(d.line)
			int_sec = i64(d.column)
			if mut res := circuitio.parse_qasm(src, .openqasm_3, lim) {
				res.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'circuitio_syntax_error' {
			src := ctx.when_str(case_id, 'text_arg')!
			mut d := circuitio.diagnose_qasm(src, .openqasm_3, lim)!
			defer {
				d.destroy()
			}
			status = diag_kind_name(d.kind)
			int_out = i64(d.line)
			if mut res := circuitio.parse_qasm(src, .openqasm_3, lim) {
				res.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'circuitio_custom_gate_unsupported' {
			src := ctx.when_str(case_id, 'text_arg')!
			mut d := circuitio.diagnose_qasm(src, .openqasm_2, lim)!
			defer {
				d.destroy()
			}
			status = diag_kind_name(d.kind)
			int_out = i64(d.line)
			if mut res := circuitio.parse_qasm(src, .openqasm_2, lim) {
				res.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'circuitio_input_limit_exceeded' {
			max_in := int(ctx.when_int(case_id, 'int_limit')!)
			src := ctx.when_str(case_id, 'text_arg')!
			slim := circuitio.IoLimits{
				max_input_bytes:  max_in
				max_output_bytes: 4096
				max_lines:        128
				max_diagnostics:  16
				circuit_limits:   lim.circuit_limits
			}
			if mut res := circuitio.parse_qasm(src, .openqasm_3, slim) {
				res.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'circuitio_semantic_oob' {
			src := ctx.when_str(case_id, 'text_arg')!
			mut d := circuitio.diagnose_qasm(src, .openqasm_3, lim)!
			defer {
				d.destroy()
			}
			status = diag_kind_name(d.kind)
			if mut res := circuitio.parse_qasm(src, .openqasm_3, lim) {
				res.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'circuitio_qir_base_mid_measure' {
			mut c := quantum.new_circuit(2, 1, lim.circuit_limits)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			c0 := c.cbit(0)!
			c.h(q0)!
			c.measure(q0, c0)!
			c.x(q1)!
			base := circuitio.preset_qir_base_profile(4, 4)!
			rep := base.check_circuit(&c)!
			if rep.violation_code != circuitio.err_profile_violation
				|| rep.mid_circuit_measures != 1 {
				return error('unexpected QIR base profile report')
			}
			bool_out = rep.compatible
			int_out = i64(rep.mid_circuit_measures)
			if _ := base.enforce_circuit(&c) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'circuitio_qir_adaptive_ok' {
			mut c := quantum.new_circuit(2, 1, lim.circuit_limits)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			c0 := c.cbit(0)!
			c.h(q0)!
			c.measure(q0, c0)!
			c.reset(q0)!
			c.x(q1)!
			adapt := circuitio.preset_qir_adaptive_profile(4, 4)!
			rep := adapt.check_circuit(&c)!
			adapt.enforce_circuit(&c)!
			bool_out = rep.compatible
			int_out = i64(rep.mid_circuit_measures)
			int_sec = i64(rep.reset_count)
		}
		'circuitio_write_qasm_too_small' {
			dst_len := int(ctx.when_int(case_id, 'int_limit')!)
			mut c := quantum.new_circuit(2, 0, lim.circuit_limits)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			c.h(q0)!
			mut dst := []u8{len: dst_len, init: u8(0xa5)}
			defer {
				unsafe { dst.free() }
			}
			if _ := circuitio.write_qasm_into(&c, .openqasm_3, mut dst, lim) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			mut untouched := true
			for b in dst {
				if b != u8(0xa5) {
					untouched = false
				}
			}
			bool_out = untouched
		}
		'circuitio_qir_manifest_json' {
			mut c := quantum.new_circuit(2, 2, lim.circuit_limits)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			c0 := c.cbit(0)!
			c.h(q0)!
			c.cx(q0, q1)!
			c.measure(q0, c0)!
			base := circuitio.preset_qir_base_profile(4, 4)!
			mut dst := []u8{len: 512}
			defer {
				unsafe { dst.free() }
			}
			n := circuitio.write_qir_manifest_json_into(&c, base, mut dst, lim)!
			jlim := json.JsonLimits{
				max_bytes:        512
				max_depth:        8
				max_tokens:       64
				max_string_bytes: 256
				max_members:      32
			}
			mut doc := json.parse(dst[..n], jlim, .reject)!
			defer {
				doc.destroy()
			}
			root := doc.root()!
			pv := root.get('profile') or { return error('missing profile key') }
			text_out = pv.as_string()!
			nqv := root.get('num_qubits') or { return error('missing num_qubits key') }
			cv := root.get('compatible') or { return error('missing compatible key') }
			bool_out = (nqv.as_i64()! == 2) && cv.as_bool()!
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

fn test_quantum_circuitio_contract() ! {
	cases := [
		'openqasm3-independent-fixture-and-roundtrip',
		'openqasm2-parameterized-fixture-and-roundtrip',
		'unsupported-control-flow-distinct-from-syntax',
		'syntax-error-reports-line-and-kind',
		'custom-gate-decl-rejected-unsupported',
		'input-byte-limit-enforced-before-parse',
		'semantic-oob-qubit-rejected',
		'qir-base-profile-rejects-mid-circuit-measure',
		'qir-adaptive-profile-accepts-reset-and-mid-measure',
		'write-qasm-into-undersized-dst-atomic',
		'qir-manifest-json-into-valid',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'quantum-circuitio'
		test:     'tools.drift.tests.quantum_circuitio_drift_test#test_quantum_circuitio_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_circuitio_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
