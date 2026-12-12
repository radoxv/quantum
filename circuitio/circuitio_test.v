module circuitio

import base.errors
import codec.json
import math
import quantum

fn expect_err(err IError, code int) {
	got := errors.code_of(err)
	errors.destroy_error(err)
	assert got == code
}

fn default_limits() IoLimits {
	return IoLimits{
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

fn test_limits_and_qir_profile_validation() {
	z_lim := IoLimits{}
	if _ := z_lim.validate() {
		assert false
	} else {
		expect_err(err, err_invalid_config)
	}
	lim := default_limits()
	lim.validate() or {
		errors.destroy_error(err)
		assert false
		return
	}

	z_prof := QirProfile{}
	if _ := z_prof.validate() {
		assert false
	} else {
		expect_err(err, err_invalid_config)
	}

	bad_base := QirProfile{
		profile:                    .qir_base_profile
		major_version:              1
		minor_version:              0
		max_qubits:                 4
		max_cbits:                  4
		allow_mid_circuit_measure:  true
		allow_reset:                false
		allow_dynamic_control_flow: false
	}
	if _ := bad_base.validate() {
		assert false
	} else {
		expect_err(err, err_invalid_config)
	}

	bad_base_reset := QirProfile{
		profile:                   .qir_base_profile
		major_version:             1
		minor_version:             0
		max_qubits:                4
		max_cbits:                 4
		allow_mid_circuit_measure: false
		allow_reset:               true
	}
	if _ := bad_base_reset.validate() {
		assert false
	} else {
		expect_err(err, err_invalid_config)
	}

	base := preset_qir_base_profile(4, 4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert base.profile == .qir_base_profile
	assert base.major_version == 1 && base.minor_version == 0
	assert !base.allow_mid_circuit_measure && !base.allow_reset && !base.allow_dynamic_control_flow

	adapt := preset_qir_adaptive_profile(4, 4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert adapt.profile == .qir_adaptive_profile
	assert adapt.allow_mid_circuit_measure && adapt.allow_reset && !adapt.allow_dynamic_control_flow
}

fn test_qir_check_and_enforce() {
	lim := default_limits()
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

	// Terminal measurements only -> compatible with Base Profile.
	mut c_term := quantum.new_circuit(2, 2, lim.circuit_limits) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c_term.destroy()
	}
	q0 := c_term.qubit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	q1 := c_term.qubit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	cb0 := c_term.cbit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	cb1 := c_term.cbit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_term.h(q0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_term.cx(q0, q1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_term.measure(q0, cb0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_term.measure(q1, cb1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	rep_term := base.check_circuit(&c_term) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_term.is_valid() && rep_term.compatible
	assert rep_term.mid_circuit_measures == 0 && rep_term.reset_count == 0
	assert rep_term.violation_code == 0
	base.enforce_circuit(&c_term) or {
		errors.destroy_error(err)
		assert false
		return
	}

	// Mid-circuit measure + reset -> rejected by Base, accepted by Adaptive.
	mut c_mid := quantum.new_circuit(2, 2, lim.circuit_limits) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c_mid.destroy()
	}
	mq0 := c_mid.qubit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mq1 := c_mid.qubit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mcb0 := c_mid.cbit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_mid.h(mq0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_mid.measure(mq0, mcb0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_mid.reset(mq0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_mid.x(mq1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	rep_base := base.check_circuit(&c_mid) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_base.is_valid() && !rep_base.compatible
	assert rep_base.mid_circuit_measures == 1 && rep_base.reset_count == 1
	assert rep_base.violation_code == err_profile_violation
	if _ := base.enforce_circuit(&c_mid) {
		assert false
	} else {
		expect_err(err, err_profile_violation)
	}

	rep_adapt := adapt.check_circuit(&c_mid) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_adapt.is_valid() && rep_adapt.compatible
	assert rep_adapt.mid_circuit_measures == 1 && rep_adapt.reset_count == 1
	adapt.enforce_circuit(&c_mid) or {
		errors.destroy_error(err)
		assert false
		return
	}

	// Non-Z basis measurement fails QIR profile check.
	mut c_x := quantum.new_circuit(1, 1, lim.circuit_limits) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c_x.destroy()
	}
	xq0 := c_x.qubit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	xcb0 := c_x.cbit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_x.measure_in_basis(xq0, xcb0, .x) or {
		errors.destroy_error(err)
		assert false
		return
	}
	rep_x := adapt.check_circuit(&c_x) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !rep_x.compatible && rep_x.violation_code == err_profile_violation
}

fn test_parse_write_roundtrip_qasm2_and_qasm3() {
	lim := default_limits()
	qasm3 := 'OPENQASM 3.0;\ninclude "stdgates.inc";\n// Bell + rotations\nqubit[3] q;\nbit[2] c;\nh q[0];\nrx(pi/2) q[1];\nu3(0.5, -pi/4, 1.25) q[2];\ncx q[0], q[1];\nccx q[0], q[1], q[2];\nreset q[2];\nbarrier q[0];\nc[0] = measure q[0];\nc[1] = measure q[1];\n'
	mut res3 := parse_qasm(qasm3, .openqasm_3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		res3.destroy()
	}
	assert res3.is_valid()
	assert res3.profile() == .openqasm_3
	assert res3.num_qubits() == 3
	assert res3.op_count() == 9
	assert res3.diagnostic_count() == 0

	mut cloned := res3.clone_circuit() or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		cloned.destroy()
	}
	op1 := cloned.op_at(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert op1.kind == .rx && op1.q0 == 1
	assert math.abs(op1.theta - math.pi / 2.0) < 1e-12

	op2 := cloned.op_at(2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert op2.kind == .u3 && op2.q0 == 2
	assert math.abs(op2.theta - 0.5) < 1e-12
	assert math.abs(op2.phi + math.pi / 4.0) < 1e-12
	assert math.abs(op2.lam - 1.25) < 1e-12

	// Serialize to OpenQASM 2.0 and re-parse.
	q2_str := to_qasm(&cloned, .openqasm_2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		unsafe { q2_str.free() }
	}
	mut res2 := parse_qasm(q2_str, .openqasm_2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		res2.destroy()
	}
	assert res2.is_valid() && res2.op_count() == 9
	mut taken := res2.take_circuit() or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		taken.destroy()
	}
	assert !res2.is_valid()
	assert res2.num_qubits() == 0 && res2.op_count() == 0
	top1 := taken.op_at(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.abs(top1.theta - math.pi / 2.0) < 1e-12
}

fn test_diagnostics_and_error_classification() {
	lim := default_limits()

	mut d_ok := diagnose_qasm('OPENQASM 3.0;\nqubit[1] q;\nh q[0];\n', .openqasm_3,
		lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		d_ok.destroy()
	}
	assert d_ok.is_valid() && d_ok.severity == .info_ok && d_ok.kind == .none_valid
		&& d_ok.code == 0

	// Unsupported control flow.
	mut d_cf := diagnose_qasm('OPENQASM 3.0;\nqubit[1] q;\nbit[1] c;\nif (c[0] == 1) { x q[0]; }\n',
		.openqasm_3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		d_cf.destroy()
	}
	assert d_cf.is_valid() && d_cf.severity == .error
		&& d_cf.kind == .unsupported_control_flow
	assert d_cf.code == err_unsupported_feature && d_cf.line == 4 && d_cf.column == 1

	// Custom gate declaration.
	mut d_gate := diagnose_qasm('OPENQASM 2.0;\nqreg q[1];\ngate myg a { h a; }\n',
		.openqasm_2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		d_gate.destroy()
	}
	assert d_gate.is_valid() && d_gate.kind == .unsupported_gate
		&& d_gate.code == err_unsupported_feature && d_gate.line == 3

	// Syntax error (missing semicolon).
	mut d_syn := diagnose_qasm('OPENQASM 3.0;\nqubit[2] q;\nh q[0]\n', .openqasm_3,
		lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		d_syn.destroy()
	}
	assert d_syn.is_valid() && d_syn.kind == .syntax_invalid && d_syn.code == err_syntax_invalid
		&& d_syn.line == 3

	// Semantic error (OOB qubit).
	mut d_sem := diagnose_qasm('OPENQASM 3.0;\nqubit[2] q;\nh q[5];\n', .openqasm_3,
		lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		d_sem.destroy()
	}
	assert d_sem.is_valid() && d_sem.kind == .semantic_invalid
		&& d_sem.code == err_semantic_invalid

	// Input limit pre-parse.
	small_lim := IoLimits{
		max_input_bytes:  10
		max_output_bytes: 4096
		max_lines:        128
		max_diagnostics:  16
		circuit_limits:   lim.circuit_limits
	}
	if mut res := parse_qasm('OPENQASM 3.0;\nqubit[1] q;\n', .openqasm_3, small_lim) {
		res.destroy()
		assert false
	} else {
		expect_err(err, err_limit_exceeded)
	}
}

fn verify_qir_manifest_json(c &quantum.Circuit, base QirProfile, lim IoLimits) bool {
	mut json_dst := []u8{len: 512}
	n := write_qir_manifest_json_into(c, base, mut json_dst, lim) or {
		errors.destroy_error(err)
		unsafe { json_dst.free() }
		return false
	}
	if n <= 0 {
		unsafe { json_dst.free() }
		return false
	}
	jlim := json.JsonLimits{
		max_bytes:        512
		max_depth:        8
		max_tokens:       64
		max_string_bytes: 256
		max_members:      32
	}
	mut doc := json.parse(json_dst[..n], jlim, .reject) or {
		errors.destroy_error(err)
		unsafe { json_dst.free() }
		return false
	}
	mut ok := false
	if root := doc.root() {
		if prof_val := root.get('profile') {
			if prof_s := prof_val.as_string() {
				if prof_s == 'qir_base_profile' {
					if comp_val := root.get('compatible') {
						if comp_b := comp_val.as_bool() {
							ok = comp_b
						} else {
							errors.destroy_error(err)
						}
					}
				}
				unsafe { prof_s.free() }
			} else {
				errors.destroy_error(err)
			}
		}
	} else {
		errors.destroy_error(err)
	}
	doc.destroy()
	unsafe { json_dst.free() }
	return ok
}

fn test_atomic_writers_and_qir_manifest_json() {
	lim := default_limits()
	mut c := quantum.new_circuit(2, 1, lim.circuit_limits) or {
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
	c.measure(q0, c0) or {
		errors.destroy_error(err)
		assert false
		return
	}

	mut small_dst := []u8{len: 8, init: u8(0xa5)}
	defer {
		unsafe { small_dst.free() }
	}
	if _ := write_qasm_into(&c, .openqasm_3, mut small_dst, lim) {
		assert false
	} else {
		expect_err(err, err_buffer_too_small)
	}
	for b in small_dst {
		assert b == u8(0xa5)
	}

	base := preset_qir_base_profile(4, 4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	if _ := write_qir_manifest_json_into(&c, base, mut small_dst, lim) {
		assert false
	} else {
		expect_err(err, err_buffer_too_small)
	}
	for b in small_dst {
		assert b == u8(0xa5)
	}

	assert verify_qir_manifest_json(&c, base, lim)

	// max_output_bytes ceiling on write_qir_manifest_json_into must map to err_limit_exceeded.
	tiny_lim := IoLimits{
		max_input_bytes:  4096
		max_output_bytes: 32
		max_lines:        128
		max_diagnostics:  16
		circuit_limits:   lim.circuit_limits
	}
	mut big_dst := []u8{len: 512, init: u8(0xa5)}
	defer {
		unsafe { big_dst.free() }
	}
	if _ := write_qir_manifest_json_into(&c, base, mut big_dst, tiny_lim) {
		assert false
	} else {
		expect_err(err, err_limit_exceeded)
	}
}

fn test_qasm_parser_growth_and_dialect_strictness() {
	// Force ops buffer growth past initial capacity (64) for both success and late failure on op #105.
	big_lim := IoLimits{
		max_input_bytes:  65536
		max_output_bytes: 65536
		max_lines:        1024
		max_diagnostics:  16
		circuit_limits:   quantum.CircuitLimits{
			max_qubits:    4
			max_cbits:     4
			max_ops:       256
			max_registers: 16
		}
	}
	mut ok_lines := []u8{cap: 4096}
	unsafe { ok_lines.flags.set(.noslices) }
	defer {
		unsafe { ok_lines.free() }
	}
	header := 'OPENQASM 3;\ninclude "stdgates.inc";\nqubit[2] q;\n'
	for i in 0 .. header.len {
		ok_lines << header[i]
	}
	gate_stmt := 'h q[0];\n'
	for _ in 0 .. 110 {
		for i in 0 .. gate_stmt.len {
			ok_lines << gate_stmt[i]
		}
	}
	ok_src := ok_lines.bytestr()
	defer {
		unsafe { ok_src.free() }
	}
	mut res_big := parse_qasm(ok_src, .openqasm_3, big_lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert res_big.op_count() == 110
	res_big.destroy()

	// Fail late on op #105 after buffer growth.
	mut fail_lines := []u8{cap: 4096}
	unsafe { fail_lines.flags.set(.noslices) }
	defer {
		unsafe { fail_lines.free() }
	}
	for i in 0 .. header.len {
		fail_lines << header[i]
	}
	for _ in 0 .. 104 {
		for i in 0 .. gate_stmt.len {
			fail_lines << gate_stmt[i]
		}
	}
	bad_stmt := 'h q[9];\n'
	for i in 0 .. bad_stmt.len {
		fail_lines << bad_stmt[i]
	}
	fail_src := fail_lines.bytestr()
	defer {
		unsafe { fail_src.free() }
	}
	if mut res_fail := parse_qasm(fail_src, .openqasm_3, big_lim) {
		res_fail.destroy()
		assert false
	} else {
		expect_err(err, err_semantic_invalid)
	}

	// Dialect isolation, includes, QASM2 aliases, and bare register broadcast.
	lim := default_limits()
	if mut r := parse_qasm('OPENQASM 2.0;\ninclude "custom.inc";\nqreg q[1];\nh q[0];\n',
		.openqasm_2, lim)
	{
		r.destroy()
		assert false
	} else {
		expect_err(err, err_unsupported_feature)
	}
	if mut r := parse_qasm('OPENQASM 2.0;\nqubit[1] q;\nh q[0];\n', .openqasm_2, lim) {
		r.destroy()
		assert false
	} else {
		expect_err(err, err_syntax_invalid)
	}
	if mut r := parse_qasm('OPENQASM 3.0;\nqreg q[1];\nh q[0];\n', .openqasm_3, lim) {
		r.destroy()
		assert false
	} else {
		expect_err(err, err_syntax_invalid)
	}
	mut alias_res := parse_qasm('OPENQASM 2.0;\ninclude "qelib1.inc";\nqreg q[2];\nU(0.5, 0.25, 0.125) q[0];\nCX q[0], q[1];\n',
		.openqasm_2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut alias_c := alias_res.take_circuit() or {
		alias_res.destroy()
		errors.destroy_error(err)
		assert false
		return
	}
	alias_res.destroy()
	assert alias_c.op_at(0)!.kind == .u3 && alias_c.op_at(1)!.kind == .cx
	alias_c.destroy()

	mut d_bc := diagnose_qasm('OPENQASM 2.0;\nqreg q[2];\nh q;\n', .openqasm_2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert d_bc.kind == .unsupported_gate && d_bc.code == err_unsupported_feature
	d_bc.destroy()
}
