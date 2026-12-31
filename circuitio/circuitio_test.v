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
	c.measure_in_basis(q0, c0, .x) or { panic(err) }
	if _ := write_qasm_into(&c, .openqasm_3, mut big_dst, lim) {
		assert false
	} else {
		expect_err(err, err_unsupported_feature)
	}
	for b in big_dst {
		assert b == u8(0xa5)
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

fn test_hardening_qasm_reg_names_control_bytes_and_large_output_limit() {
	lim := default_limits()

	// BUG-1: Uppercase/underscore register names and OpenQASM keywords must fail
	// with circuitio.err_semantic_invalid and accurate 1-based line/column diagnostics.
	bad_reg_upper := 'OPENQASM 3.0;\nqubit[2] Q;\nh Q[0];\n'
	if mut r := parse_qasm(bad_reg_upper, .openqasm_3, lim) {
		r.destroy()
		assert false
	} else {
		expect_err(err, err_semantic_invalid)
	}
	mut d_upper := diagnose_qasm(bad_reg_upper, .openqasm_3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert d_upper.kind == .semantic_invalid && d_upper.code == err_semantic_invalid
	assert d_upper.line == 2 && d_upper.column == 10
	d_upper.destroy()

	bad_reg_under := 'OPENQASM 2.0;\nqreg _q[2];\nh _q[0];\n'
	if mut r := parse_qasm(bad_reg_under, .openqasm_2, lim) {
		r.destroy()
		assert false
	} else {
		expect_err(err, err_semantic_invalid)
	}
	mut d_under := diagnose_qasm(bad_reg_under, .openqasm_2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert d_under.kind == .semantic_invalid && d_under.code == err_semantic_invalid
	assert d_under.line == 2 && d_under.column == 6
	d_under.destroy()

	bad_reg_kw := 'OPENQASM 3.0;\nqubit[1] q;\nbit[1] measure;\n'
	if mut r := parse_qasm(bad_reg_kw, .openqasm_3, lim) {
		r.destroy()
		assert false
	} else {
		expect_err(err, err_semantic_invalid)
	}
	mut d_kw := diagnose_qasm(bad_reg_kw, .openqasm_3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert d_kw.kind == .semantic_invalid && d_kw.code == err_semantic_invalid
	assert d_kw.line == 3 && d_kw.column == 8
	d_kw.destroy()

	// Profile-specific keywords: `bit` is valid in OpenQASM 2.0, `opaque` is reserved in 2.0, `int` in 3.0.
	mut r_q2_bit := parse_qasm('OPENQASM 2.0;\nqreg bit[1];\nh bit[0];\n', .openqasm_2,
		lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_q2_bit.op_count() == 1
	r_q2_bit.destroy()

	if mut r := parse_qasm('OPENQASM 2.0;\nqreg opaque[1];\n', .openqasm_2, lim) {
		r.destroy()
		assert false
	} else {
		expect_err(err, err_semantic_invalid)
	}
	if mut r := parse_qasm('OPENQASM 3.0;\nqubit[1] int;\n', .openqasm_3, lim) {
		r.destroy()
		assert false
	} else {
		expect_err(err, err_semantic_invalid)
	}
	if mut r := parse_qasm('OPENQASM 2.0;\nqreg pi[1];\n', .openqasm_2, lim) {
		r.destroy()
		assert false
	} else {
		expect_err(err, err_semantic_invalid)
	}
	// Adv Round-2 M4 + Round-3 M3: OpenQASM 3.0 lexer keywords (`break`, `true`, `duration`, `ctrl`, `im`)
	// are rejected, while `opaque`, `dim`, `switch`, `case`, `default`, `nop` are valid OpenQASM 3.0 identifiers.
	bad_q3_cases := ['OPENQASM 3.0;\nqubit[1] break;\n', 'OPENQASM 3.0;\nqubit[1] true;\n',
		'OPENQASM 3.0;\nqubit[1] duration;\n', 'OPENQASM 3.0;\nqubit[1] ctrl;\n',
		'OPENQASM 3.0;\nqubit[1] im;\n']!
	for bad_q3 in bad_q3_cases {
		if mut r := parse_qasm(bad_q3, .openqasm_3, lim) {
			r.destroy()
			assert false
		} else {
			expect_err(err, err_semantic_invalid)
		}
	}
	ok_q3_cases := ['OPENQASM 3.0;\nqubit[1] opaque;\nh opaque[0];\n',
		'OPENQASM 3.0;\nqubit[1] dim;\nh dim[0];\n',
		'OPENQASM 3.0;\nqubit[1] q;\nbit[1] switch;\nswitch[0] = measure q[0];\n',
		'OPENQASM 3.0;\nqubit[1] case;\nh case[0];\n', 'OPENQASM 3.0;\nqubit[1] default;\nh default[0];\n',
		'OPENQASM 3.0;\nqubit[1] nop;\nh nop[0];\n']!
	for ok_q3 in ok_q3_cases {
		mut r_ok := parse_qasm(ok_q3, .openqasm_3, lim) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert r_ok.op_count() == 1
		r_ok.destroy()
	}

	// BUG-2: Embedded NUL, ASCII control bytes, and bare CR must be rejected; CRLF remains valid.
	nul_src := 'OPENQASM 3.0;\n// bad\x00comment\nqubit[1] q;\nh q[0];\n'
	if mut r := parse_qasm(nul_src, .openqasm_3, lim) {
		r.destroy()
		assert false
	} else {
		expect_err(err, err_syntax_invalid)
	}
	mut d_nul := diagnose_qasm(nul_src, .openqasm_3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert d_nul.kind == .syntax_invalid && d_nul.code == err_syntax_invalid
	assert d_nul.line == 2 && d_nul.column == 7
	d_nul.destroy()

	ctrl_src := 'OPENQASM 2.0;\n/* bell\x07 */\nqreg q[1];\nh q[0];\n'
	if mut r := parse_qasm(ctrl_src, .openqasm_2, lim) {
		r.destroy()
		assert false
	} else {
		expect_err(err, err_syntax_invalid)
	}
	mut d_ctrl := diagnose_qasm(ctrl_src, .openqasm_2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert d_ctrl.kind == .syntax_invalid && d_ctrl.code == err_syntax_invalid
	assert d_ctrl.line == 2 && d_ctrl.column == 8
	d_ctrl.destroy()

	bare_cr_src := 'OPENQASM 3.0;\rqubit[1] q;\r//comment\rx q[0];\r'
	if mut r := parse_qasm(bare_cr_src, .openqasm_3, lim) {
		r.destroy()
		assert false
	} else {
		expect_err(err, err_syntax_invalid)
	}
	mut d_cr := diagnose_qasm(bare_cr_src, .openqasm_3, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert d_cr.kind == .syntax_invalid && d_cr.code == err_syntax_invalid
	assert d_cr.line == 1 && d_cr.column == 14
	d_cr.destroy()

	mut r_crlf := parse_qasm('OPENQASM 3.0;\r\nqubit[1] q;\r\n// ok\r\nx q[0];\r\n', .openqasm_3,
		lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_crlf.op_count() == 1
	r_crlf.destroy()

	// BUG-3 + Rev M1: Huge valid max_output_bytes, multi-doubling growth (>512 B),
	// non-power-of-two clamp, exact-fit, and exact limit_exceeded with atomic dst.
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
	for _ in 0 .. 25 {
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
	}
	c.measure(q0, c0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	huge_out_lim := IoLimits{
		max_input_bytes:  4096
		max_output_bytes: max_int
		max_lines:        128
		max_diagnostics:  16
		circuit_limits:   lim.circuit_limits
	}
	qasm_huge := to_qasm(&c, .openqasm_3, huge_out_lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		unsafe { qasm_huge.free() }
	}
	assert qasm_huge.len > 512

	exact_lim := IoLimits{
		max_input_bytes:  4096
		max_output_bytes: qasm_huge.len
		max_lines:        128
		max_diagnostics:  16
		circuit_limits:   lim.circuit_limits
	}
	qasm_exact := to_qasm(&c, .openqasm_3, exact_lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		unsafe { qasm_exact.free() }
	}
	assert qasm_exact == qasm_huge

	mut out_buf := []u8{len: qasm_huge.len + 64, init: u8(0xa5)}
	defer {
		unsafe { out_buf.free() }
	}
	n_qasm := write_qasm_into(&c, .openqasm_3, mut out_buf, huge_out_lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert n_qasm == qasm_huge.len
	for i in 0 .. n_qasm {
		assert out_buf[i] == qasm_huge[i]
	}

	// One byte short of exact length must fail with err_limit_exceeded after growth, leaving dst untouched.
	short_lim := IoLimits{
		max_input_bytes:  4096
		max_output_bytes: qasm_huge.len - 1
		max_lines:        128
		max_diagnostics:  16
		circuit_limits:   lim.circuit_limits
	}
	mut sentinel_dst := []u8{len: qasm_huge.len + 16, init: u8(0xa5)}
	defer {
		unsafe { sentinel_dst.free() }
	}
	if _ := write_qasm_into(&c, .openqasm_3, mut sentinel_dst, short_lim) {
		assert false
	} else {
		expect_err(err, err_limit_exceeded)
	}
	for b in sentinel_dst {
		assert b == u8(0xa5)
	}

	// Non-power-of-two clamp (output in 257..300 bytes with max_output_bytes = 300).
	mut c_med := quantum.new_circuit(2, 1, lim.circuit_limits) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c_med.destroy()
	}
	mq0 := c_med.qubit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mq1 := c_med.qubit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	for _ in 0 .. 16 {
		c_med.cx(mq0, mq1) or {
			errors.destroy_error(err)
			assert false
			return
		}
	}
	clamp_lim := IoLimits{
		max_input_bytes:  4096
		max_output_bytes: 300
		max_lines:        128
		max_diagnostics:  16
		circuit_limits:   lim.circuit_limits
	}
	qasm_clamp := to_qasm(&c_med, .openqasm_3, clamp_lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		unsafe { qasm_clamp.free() }
	}
	assert qasm_clamp.len > 256 && qasm_clamp.len <= 300

	base := preset_qir_base_profile(4, 4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	n_json := write_qir_manifest_json_into(&c, base, mut out_buf, huge_out_lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert n_json > 0

	// Adv H4 + Rev L3 + Adv L2: Empty circuit zero-alloc fast path, wide circuit rejected
	// against IoLimits.circuit_limits, and sparse-map fallback tested with 2q/3q ops across >16 qubits
	// plus repeated measurements on the same high-index qubit with NO intervening unitary.
	wide_clim := quantum.preset_circuit_limits(1_000_000, 64) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut c_empty := quantum.new_circuit(1_000_000, 1, wide_clim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c_empty.destroy()
	}
	rep_empty := base.check_circuit(&c_empty) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_empty.is_valid() && !rep_empty.compatible && rep_empty.mid_circuit_measures == 0

	mut c_wide := quantum.new_circuit(1_000_000, 2, wide_clim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c_wide.destroy()
	}
	wc0 := c_wide.cbit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	wc1 := c_wide.cbit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	for k in 0 .. 10 {
		qa := c_wide.qubit(500_000 + k * 3) or {
			errors.destroy_error(err)
			assert false
			return
		}
		qb := c_wide.qubit(500_001 + k * 3) or {
			errors.destroy_error(err)
			assert false
			return
		}
		qc := c_wide.qubit(500_002 + k * 3) or {
			errors.destroy_error(err)
			assert false
			return
		}
		c_wide.cx(qa, qb) or {
			errors.destroy_error(err)
			assert false
			return
		}
		c_wide.ccx(qa, qb, qc) or {
			errors.destroy_error(err)
			assert false
			return
		}
	}
	// Repeated measurement on the SAME high-index qubit (999_999) with NO later unitary:
	// only the sparse last_touch_map detects mid_circuit_measures == 1!
	q_hi := c_wide.qubit(999_999) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_wide.measure(q_hi, wc0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_wide.measure(q_hi, wc1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	if _ := write_qir_manifest_json_into(&c_wide, base, mut out_buf, lim) {
		assert false
	} else {
		expect_err(err, err_limit_exceeded)
	}
	rep_wide := base.check_circuit(&c_wide) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_wide.is_valid() && !rep_wide.compatible && rep_wide.mid_circuit_measures == 1
}
