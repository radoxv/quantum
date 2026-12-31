// Module circuitio implements the V6 `quantum.io` surface (renamed to avoid
// shadowing vlib/io): bounded OpenQASM 2.0/3.0 parsing and serialization,
// QIR execution profile checks, JSON manifest export, and source diagnostics.
module circuitio

import base.errors
import codec.json
import math
import quantum
import strconv

// Local stable error codes for quantum.circuitio (210100..210199).
pub const err_invalid_config = 210101
pub const err_uninitialized = 210102
pub const err_limit_exceeded = 210103
pub const err_buffer_too_small = 210104
pub const err_syntax_invalid = 210105
pub const err_unsupported_feature = 210106
pub const err_profile_violation = 210107
pub const err_semantic_invalid = 210108

const max_expr_depth = 32
const max_qasm_ops_cap = 1 << 20
const max_qasm_regs_cap = 1 << 16
const initial_qasm_buf_cap = 256
const max_qir_manifest_staged_bytes = 4096

// FormatProfile selects the interchange format or QIR execution profile.
// Zero value .unset fails closed.
pub enum FormatProfile {
	unset
	openqasm_2
	openqasm_3
	qir_base_profile
	qir_adaptive_profile
}

// DiagnosticSeverity classifies parser or profile diagnostic severity.
// Zero value .unset fails closed.
pub enum DiagnosticSeverity {
	unset
	info_ok
	warning
	error
}

// DiagnosticKind explicitly distinguishes valid parses, unsupported features,
// and syntax or semantic errors. Zero value .unset fails closed.
pub enum DiagnosticKind {
	unset
	none_valid
	syntax_invalid
	unsupported_gate
	unsupported_control_flow
	profile_violation
	limit_exceeded
	semantic_invalid
}

// Diagnostic records a 1-based source-located parser or profile finding.
// Single owner; call destroy() idempotently under -gc none.
pub struct Diagnostic {
	initialized bool
pub:
	severity DiagnosticSeverity
	kind     DiagnosticKind
	line     int
	column   int
	code     int
	message  string
}

fn new_diag(sev DiagnosticSeverity, kind DiagnosticKind, line int, col int, code int, msg string) Diagnostic {
	return Diagnostic{
		initialized: true
		severity:    sev
		kind:        kind
		line:        if line > 0 { line } else { 1 }
		column:      if col > 0 { col } else { 1 }
		code:        code
		message:     if msg != '' { msg.clone() } else { '' }
	}
}

// is_valid reports whether d holds a constructed diagnostic.
pub fn (d &Diagnostic) is_valid() bool {
	return d.initialized && d.severity != .unset && d.kind != .unset
}

// destroy releases owned diagnostic storage idempotently under -gc none.
pub fn (mut d Diagnostic) destroy() {
	if d.initialized && d.message != '' {
		unsafe { d.message.free() }
	}
	d = Diagnostic{}
}

// IoLimits sets explicit byte, line, diagnostic, and circuit ceilings before parsing/writing.
// Zero value fails validate() closed.
pub struct IoLimits {
pub:
	max_input_bytes  int
	max_output_bytes int
	max_lines        int
	max_diagnostics  int
	circuit_limits   quantum.CircuitLimits
}

// validate verifies that all IoLimits fields and embedded circuit_limits are strictly positive.
pub fn (l IoLimits) validate() ! {
	if l.max_input_bytes <= 0 || l.max_output_bytes <= 0 || l.max_lines <= 0
		|| l.max_diagnostics <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'io limits must be strictly positive')
	}
	l.circuit_limits.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid circuit_limits in IoLimits')
	}
}

// QirProfile declares a versioned QIR execution profile and its supported operations.
// Zero value fails validate() closed.
pub struct QirProfile {
pub:
	profile                    FormatProfile
	major_version              int
	minor_version              int
	max_qubits                 int
	max_cbits                  int
	allow_mid_circuit_measure  bool
	allow_reset                bool
	allow_dynamic_control_flow bool
}

// validate checks that p names a QIR profile with positive version and bounds.
pub fn (p QirProfile) validate() ! {
	if p.profile != .qir_base_profile && p.profile != .qir_adaptive_profile {
		return errors.new_literal(err_invalid_config, .invalid_input, 'profile must be qir_base_profile or qir_adaptive_profile')
	}
	if p.major_version < 1 || p.minor_version < 0 || p.max_qubits <= 0 || p.max_cbits < 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid QIR profile version or qubit/cbit bounds')
	}
	if p.profile == .qir_base_profile {
		if p.allow_mid_circuit_measure || p.allow_reset || p.allow_dynamic_control_flow {
			return errors.new_literal(err_invalid_config, .invalid_input, 'qir_base_profile forbids mid-circuit measure, reset, and dynamic control flow')
		}
	}
}

// preset_qir_base_profile constructs a QIR 1.0 Base Profile (no mid-circuit measurement, reset, or dynamic control flow).
pub fn preset_qir_base_profile(max_qubits int, max_cbits int) !QirProfile {
	p := QirProfile{
		profile:                    .qir_base_profile
		major_version:              1
		minor_version:              0
		max_qubits:                 max_qubits
		max_cbits:                  max_cbits
		allow_mid_circuit_measure:  false
		allow_reset:                false
		allow_dynamic_control_flow: false
	}
	p.validate()!
	return p
}

// preset_qir_adaptive_profile constructs a QIR 1.0 Adaptive Profile allowing mid-circuit measurement and reset.
pub fn preset_qir_adaptive_profile(max_qubits int, max_cbits int) !QirProfile {
	p := QirProfile{
		profile:                    .qir_adaptive_profile
		major_version:              1
		minor_version:              0
		max_qubits:                 max_qubits
		max_cbits:                  max_cbits
		allow_mid_circuit_measure:  true
		allow_reset:                true
		allow_dynamic_control_flow: false
	}
	p.validate()!
	return p
}

// ProfileCheckReport summarizes compatibility of a Circuit against a QirProfile.
// Pure value type with zero heap allocations.
pub struct ProfileCheckReport {
	checked bool
pub:
	compatible           bool
	mid_circuit_measures int
	reset_count          int
	violation_code       int
}

// is_valid reports whether r was produced by QirProfile.check_circuit.
pub fn (r ProfileCheckReport) is_valid() bool {
	return r.checked
}

// check_circuit evaluates c against p and always returns a ProfileCheckReport
// (compatible == true/false, violation_code == 0 or err_profile_violation).
// Fails only when p or c is invalid/uninitialized.
pub fn (p QirProfile) check_circuit(c &quantum.Circuit) !ProfileCheckReport {
	p.validate()!
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	c.validate()!
	nq := c.num_qubits()
	nc := c.num_cbits()
	n_ops := c.op_count()
	mut compatible := nq <= p.max_qubits && nc <= p.max_cbits
	if n_ops == 0 {
		return ProfileCheckReport{
			checked:              true
			compatible:           compatible
			mid_circuit_measures: 0
			reset_count:          0
			violation_code:       if compatible { 0 } else { err_profile_violation }
		}
	}
	mut last_unitary_or_reset := -1
	mut mid_measures := 0
	mut resets := 0
	if nq <= 4096 {
		mut last_touch := []int{len: nq, init: -1}
		unsafe {
			last_touch.flags.set(.noslices)
		}
		defer {
			unsafe { last_touch.free() }
		}
		for i in 0 .. n_ops {
			op := c.op_at(i)!
			if op.kind == .barrier {
				continue
			}
			if op.kind.is_unitary() || op.kind == .reset {
				last_unitary_or_reset = i
			}
			ar := op.kind.arity()
			if ar >= 1 && op.q0 >= 0 && op.q0 < nq {
				last_touch[op.q0] = i
			}
			if ar >= 2 && op.q1 >= 0 && op.q1 < nq {
				last_touch[op.q1] = i
			}
			if ar >= 3 && op.q2 >= 0 && op.q2 < nq {
				last_touch[op.q2] = i
			}
		}
		for i in 0 .. n_ops {
			op := c.op_at(i)!
			if op.kind == .reset {
				resets++
				if !p.allow_reset {
					compatible = false
				}
			} else if op.kind == .measure {
				if op.basis != .z {
					compatible = false
				}
				if i < last_unitary_or_reset || (op.q0 >= 0 && op.q0 < nq && i < last_touch[op.q0]) {
					mid_measures++
				}
			}
		}
	} else {
		mut last_touch_map := map[int]int{}
		defer {
			unsafe { last_touch_map.free() }
		}
		for i in 0 .. n_ops {
			op := c.op_at(i)!
			if op.kind == .barrier {
				continue
			}
			if op.kind.is_unitary() || op.kind == .reset {
				last_unitary_or_reset = i
			}
			ar := op.kind.arity()
			if ar >= 1 && op.q0 >= 0 && op.q0 < nq {
				last_touch_map[op.q0] = i + 1
			}
			if ar >= 2 && op.q1 >= 0 && op.q1 < nq {
				last_touch_map[op.q1] = i + 1
			}
			if ar >= 3 && op.q2 >= 0 && op.q2 < nq {
				last_touch_map[op.q2] = i + 1
			}
		}
		for i in 0 .. n_ops {
			op := c.op_at(i)!
			if op.kind == .reset {
				resets++
				if !p.allow_reset {
					compatible = false
				}
			} else if op.kind == .measure {
				if op.basis != .z {
					compatible = false
				}
				last_q := if op.q0 >= 0 && op.q0 < nq { last_touch_map[op.q0] - 1 } else { -1 }
				if i < last_unitary_or_reset || i < last_q {
					mid_measures++
				}
			}
		}
	}
	if mid_measures > 0 && !p.allow_mid_circuit_measure {
		compatible = false
	}
	return ProfileCheckReport{
		checked:              true
		compatible:           compatible
		mid_circuit_measures: mid_measures
		reset_count:          resets
		violation_code:       if compatible { 0 } else { err_profile_violation }
	}
}

// enforce_circuit validates c against p and fails closed with err_profile_violation
// when c is incompatible with p.
pub fn (p QirProfile) enforce_circuit(c &quantum.Circuit) ! {
	rep := p.check_circuit(c)!
	if !rep.compatible {
		return errors.new_literal(err_profile_violation, .conflict, 'circuit violates QIR profile')
	}
}

// ParseResult owns the parsed Circuit and any non-fatal diagnostics produced by parse_qasm.
// Child circuit is private to prevent shallow-copy double-free under -gc none;
// access via clone_circuit() or take_circuit(). Call destroy() idempotently.
pub struct ParseResult {
	initialized bool
	prof        FormatProfile
mut:
	circ  quantum.Circuit
	diags []Diagnostic
}

// is_valid reports whether r holds an initialized ParseResult with a live Circuit.
pub fn (r &ParseResult) is_valid() bool {
	return r.initialized && r.circ.is_valid()
}

// profile returns the FormatProfile under which r was parsed.
pub fn (r &ParseResult) profile() FormatProfile {
	return r.prof
}

// num_qubits returns the parsed circuit's qubit count (0 if invalid or taken).
pub fn (r &ParseResult) num_qubits() int {
	return if r.initialized && r.circ.is_valid() { r.circ.num_qubits() } else { 0 }
}

// op_count returns the parsed circuit's operation count (0 if invalid or taken).
pub fn (r &ParseResult) op_count() int {
	return if r.initialized && r.circ.is_valid() { r.circ.op_count() } else { 0 }
}

// clone_circuit returns an independent deep copy of the parsed Circuit.
pub fn (r &ParseResult) clone_circuit() !quantum.Circuit {
	if !r.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'parse result is uninitialized')
	}
	return r.circ.clone()
}

// take_circuit transfers ownership of the parsed Circuit out of r, invalidating r's circuit slot.
pub fn (mut r ParseResult) take_circuit() !quantum.Circuit {
	if !r.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'parse result is uninitialized')
	}
	c := r.circ
	r.circ = quantum.Circuit{}
	return c
}

// diagnostic_count returns the number of recorded diagnostics in r.
pub fn (r &ParseResult) diagnostic_count() int {
	return r.diags.len
}

// diagnostic_at returns a cloned Diagnostic at 0 <= index < diagnostic_count().
pub fn (r &ParseResult) diagnostic_at(index int) !Diagnostic {
	if !r.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'parse result is uninitialized')
	}
	if index < 0 || index >= r.diags.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'diagnostic index out of bounds')
	}
	d := r.diags[index]
	return new_diag(d.severity, d.kind, d.line, d.column, d.code, d.message)
}

// destroy releases owned circuit and diagnostics idempotently under -gc none.
pub fn (mut r ParseResult) destroy() {
	for i in 0 .. r.diags.len {
		r.diags[i].destroy()
	}
	unsafe { r.diags.free() }
	r.circ.destroy()
	r = ParseResult{}
}

enum QasmOutputMode {
	count
	fixed
	grow
}

struct QasmOutput {
	mode QasmOutputMode
mut:
	buf []u8
	len int
}

fn (mut out QasmOutput) reserve(extra int, max_bytes int) ! {
	if extra < 0 || extra > max_bytes - out.len {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'output exceeds max_output_bytes')
	}
	need := out.len + extra
	if out.mode == .fixed && need > out.buf.len {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small')
	}
	if out.mode != .grow || need <= out.buf.cap {
		return
	}
	mut new_cap := if out.buf.cap == 0 { initial_qasm_buf_cap } else { out.buf.cap }
	for new_cap < need {
		if new_cap > max_bytes / 2 {
			new_cap = max_bytes
			break
		}
		new_cap *= 2
	}
	if new_cap > max_bytes {
		new_cap = max_bytes
	}
	mut next_buf := []u8{cap: new_cap}
	unsafe {
		next_buf.flags.set(.noslices)
	}
	for i in 0 .. out.len {
		next_buf << out.buf[i]
	}
	unsafe {
		out.buf.free()
		out.buf = next_buf
	}
}

@[inline]
fn (mut out QasmOutput) put(b u8) {
	match out.mode {
		.count {}
		.fixed { out.buf[out.len] = b }
		.grow { out.buf << b }
	}
	out.len++
}

fn append_byte(mut buf QasmOutput, b u8, max_bytes int) ! {
	buf.reserve(1, max_bytes)!
	buf.put(b)
}

fn append_str(mut buf QasmOutput, s string, max_bytes int) ! {
	buf.reserve(s.len, max_bytes)!
	if buf.mode == .count {
		buf.len += s.len
		return
	}
	for i in 0 .. s.len {
		buf.put(s[i])
	}
}

fn append_int(mut buf QasmOutput, val int, max_bytes int) ! {
	v := i64(val)
	mut uv := u64(0)
	if v < 0 {
		append_byte(mut buf, `-`, max_bytes)!
		uv = u64(-(v + 1)) + 1
	} else {
		uv = u64(v)
	}
	if uv == 0 {
		append_byte(mut buf, `0`, max_bytes)!
		return
	}
	mut tmp := [24]u8{}
	mut n := 0
	for uv > 0 {
		tmp[n] = u8(`0` + (uv % 10))
		n++
		uv /= 10
	}
	buf.reserve(n, max_bytes)!
	for i := n - 1; i >= 0; i-- {
		buf.put(tmp[i])
	}
}

fn append_f64(mut buf QasmOutput, val f64, max_bytes int) ! {
	if !math.is_finite(val) {
		return errors.new_literal(err_semantic_invalid, .invalid_input, 'non-finite gate parameter')
	}
	v := if val == 0.0 { 0.0 } else { val }
	s := strconv.f64_to_str_l(v)
	defer {
		unsafe { s.free() }
	}
	append_str(mut buf, s, max_bytes)!
}

fn append_qarg(mut buf QasmOutput, idx int, max_bytes int) ! {
	append_str(mut buf, 'q[', max_bytes)!
	append_int(mut buf, idx, max_bytes)!
	append_byte(mut buf, `]`, max_bytes)!
}

fn append_carg(mut buf QasmOutput, idx int, max_bytes int) ! {
	append_str(mut buf, 'c[', max_bytes)!
	append_int(mut buf, idx, max_bytes)!
	append_byte(mut buf, `]`, max_bytes)!
}

fn encode_qasm_into_buf(c &quantum.Circuit, profile FormatProfile, limits IoLimits, mut buf QasmOutput) ! {
	if profile != .openqasm_2 && profile != .openqasm_3 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'profile must be openqasm_2 or openqasm_3')
	}
	limits.validate()!
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	c.validate()!
	nq := c.num_qubits()
	nc := c.num_cbits()
	n_ops := c.op_count()
	if nq > limits.circuit_limits.max_qubits || nc > limits.circuit_limits.max_cbits
		|| n_ops > limits.circuit_limits.max_ops
		|| c.register_count() > limits.circuit_limits.max_registers {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'circuit exceeds IoLimits.circuit_limits')
	}
	max_b := limits.max_output_bytes
	if profile == .openqasm_2 {
		append_str(mut buf, 'OPENQASM 2.0;\ninclude "qelib1.inc";\nqreg q[', max_b)!
		append_int(mut buf, nq, max_b)!
		append_str(mut buf, '];\n', max_b)!
		if nc > 0 {
			append_str(mut buf, 'creg c[', max_b)!
			append_int(mut buf, nc, max_b)!
			append_str(mut buf, '];\n', max_b)!
		}
	} else {
		append_str(mut buf, 'OPENQASM 3.0;\ninclude "stdgates.inc";\nqubit[', max_b)!
		append_int(mut buf, nq, max_b)!
		append_str(mut buf, '] q;\n', max_b)!
		if nc > 0 {
			append_str(mut buf, 'bit[', max_b)!
			append_int(mut buf, nc, max_b)!
			append_str(mut buf, '] c;\n', max_b)!
		}
	}
	for i in 0 .. n_ops {
		op := c.op_at(i)!
		match op.kind {
			.id, .x, .y, .z, .h, .s, .sdg, .t, .tdg, .sx, .reset, .barrier {
				append_str(mut buf, op.kind.name(), max_b)!
				append_byte(mut buf, ` `, max_b)!
				append_qarg(mut buf, op.q0, max_b)!
				append_str(mut buf, ';\n', max_b)!
			}
			.rx, .ry, .rz {
				append_str(mut buf, op.kind.name(), max_b)!
				append_byte(mut buf, `(`, max_b)!
				append_f64(mut buf, op.theta, max_b)!
				append_str(mut buf, ') ', max_b)!
				append_qarg(mut buf, op.q0, max_b)!
				append_str(mut buf, ';\n', max_b)!
			}
			.phase {
				append_str(mut buf, 'p(', max_b)!
				append_f64(mut buf, op.lam, max_b)!
				append_str(mut buf, ') ', max_b)!
				append_qarg(mut buf, op.q0, max_b)!
				append_str(mut buf, ';\n', max_b)!
			}
			.u3 {
				append_str(mut buf, 'u3(', max_b)!
				append_f64(mut buf, op.theta, max_b)!
				append_str(mut buf, ', ', max_b)!
				append_f64(mut buf, op.phi, max_b)!
				append_str(mut buf, ', ', max_b)!
				append_f64(mut buf, op.lam, max_b)!
				append_str(mut buf, ') ', max_b)!
				append_qarg(mut buf, op.q0, max_b)!
				append_str(mut buf, ';\n', max_b)!
			}
			.cx, .cy, .cz, .swap {
				append_str(mut buf, op.kind.name(), max_b)!
				append_byte(mut buf, ` `, max_b)!
				append_qarg(mut buf, op.q0, max_b)!
				append_str(mut buf, ', ', max_b)!
				append_qarg(mut buf, op.q1, max_b)!
				append_str(mut buf, ';\n', max_b)!
			}
			.ccx {
				append_str(mut buf, 'ccx ', max_b)!
				append_qarg(mut buf, op.q0, max_b)!
				append_str(mut buf, ', ', max_b)!
				append_qarg(mut buf, op.q1, max_b)!
				append_str(mut buf, ', ', max_b)!
				append_qarg(mut buf, op.q2, max_b)!
				append_str(mut buf, ';\n', max_b)!
			}
			.measure {
				if op.basis != .z {
					return errors.new_literal(err_unsupported_feature, .unsupported, 'non-Z basis measurement is not supported in OpenQASM')
				}
				if profile == .openqasm_2 {
					append_str(mut buf, 'measure ', max_b)!
					append_qarg(mut buf, op.q0, max_b)!
					append_str(mut buf, ' -> ', max_b)!
					append_carg(mut buf, op.cbit, max_b)!
					append_str(mut buf, ';\n', max_b)!
				} else {
					append_carg(mut buf, op.cbit, max_b)!
					append_str(mut buf, ' = measure ', max_b)!
					append_qarg(mut buf, op.q0, max_b)!
					append_str(mut buf, ';\n', max_b)!
				}
			}
			.unset {
				return errors.new_literal(err_invalid_config, .invalid_input, 'unset operation kind')
			}
		}
	}
}

// write_qasm_into formats c into caller-provided dst in OpenQASM 2.0 or 3.0.
// Error-atomic: dst is left untouched if validation fails or dst.len is too small.
pub fn write_qasm_into(c &quantum.Circuit, profile FormatProfile, mut dst []u8, limits IoLimits) !int {
	mut measured := QasmOutput{ mode: .count }
	encode_qasm_into_buf(c, profile, limits, mut measured)!
	if dst.len < measured.len {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small')
	}
	// With the same immutable circuit and limits, the preflight covers all errors.
	mut output := QasmOutput{
		mode: .fixed
		buf:  dst
	}
	encode_qasm_into_buf(c, profile, limits, mut output)!
	return output.len
}

// to_qasm formats c into a newly allocated OpenQASM string (caller frees under -gc none).
pub fn to_qasm(c &quantum.Circuit, profile FormatProfile, limits IoLimits) !string {
	if profile != .openqasm_2 && profile != .openqasm_3 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'profile must be openqasm_2 or openqasm_3')
	}
	limits.validate()!
	init_cap := if limits.max_output_bytes < initial_qasm_buf_cap {
		limits.max_output_bytes
	} else {
		initial_qasm_buf_cap
	}
	mut output := QasmOutput{
		mode: .grow
		buf:  []u8{cap: init_cap}
	}
	unsafe {
		output.buf.flags.set(.noslices)
	}
	defer {
		unsafe { output.buf.free() }
	}
	encode_qasm_into_buf(c, profile, limits, mut output)!
	return output.buf.bytestr()
}

// --- OpenQASM 2.0 / 3.0 Parser ---

struct ParsedReg {
	name_start int
	name_len   int
	is_quantum bool
	offset     int
	size       int
}

struct QasmParser {
	src     string
	profile FormatProfile
	limits  IoLimits
mut:
	pos          int
	line         int = 1
	col          int = 1
	regs         []ParsedReg
	ops          []quantum.Operation
	total_qubits int
	total_cbits  int
	has_diag     bool
	diag         Diagnostic
}

fn new_qasm_parser(src string, profile FormatProfile, limits IoLimits) QasmParser {
	init_ops := if limits.circuit_limits.max_ops < 64 {
		limits.circuit_limits.max_ops
	} else {
		64
	}
	init_regs := if limits.circuit_limits.max_registers < 8 {
		limits.circuit_limits.max_registers
	} else {
		8
	}
	mut regs := []ParsedReg{cap: init_regs}
	mut ops := []quantum.Operation{cap: init_ops}
	unsafe {
		regs.flags.set(.noslices)
		ops.flags.set(.noslices)
	}
	return QasmParser{
		src:     src
		profile: profile
		limits:  limits
		regs:    regs
		ops:     ops
	}
}

fn (mut p QasmParser) free_buffers() {
	unsafe {
		p.regs.free()
		p.ops.free()
	}
	if p.has_diag {
		p.diag.destroy()
		p.has_diag = false
	}
}

fn (mut p QasmParser) fail_at(kind DiagnosticKind, code int, cat errors.Code, line int, col int, msg string) IError {
	if !p.has_diag {
		p.diag = new_diag(.error, kind, line, col, code, msg)
		p.has_diag = true
	}
	return errors.new_literal(code, cat, msg)
}

fn (p &QasmParser) eof() bool {
	return p.pos >= p.src.len
}

fn (p &QasmParser) peek() u8 {
	return if p.pos < p.src.len { p.src[p.pos] } else { 0 }
}

fn (mut p QasmParser) advance() u8 {
	if p.pos >= p.src.len {
		return 0
	}
	b := p.src[p.pos]
	p.pos++
	if b == `\n` {
		p.line++
		p.col = 1
	} else {
		p.col++
	}
	return b
}

fn is_ident_start(b u8) bool {
	return (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || b == `_`
}

fn is_ident_char(b u8) bool {
	return is_ident_start(b) || (b >= `0` && b <= `9`)
}

fn is_digit(b u8) bool {
	return b >= `0` && b <= `9`
}

fn (mut p QasmParser) skip_ws_and_comments() ! {
	for p.pos < p.src.len {
		b := p.src[p.pos]
		if b == ` ` || b == `\t` || b == `\r` || b == `\n` {
			p.advance()
			continue
		}
		if b == `/` && p.pos + 1 < p.src.len && p.src[p.pos + 1] == `/` {
			p.advance()
			p.advance()
			for p.pos < p.src.len && p.src[p.pos] != `\n` {
				p.advance()
			}
			continue
		}
		if b == `/` && p.pos + 1 < p.src.len && p.src[p.pos + 1] == `*` {
			sl := p.line
			sc := p.col
			p.advance()
			p.advance()
			mut closed := false
			for p.pos + 1 < p.src.len {
				if p.src[p.pos] == `*` && p.src[p.pos + 1] == `/` {
					p.advance()
					p.advance()
					closed = true
					break
				}
				p.advance()
			}
			if !closed {
				return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input,
					sl, sc, 'unterminated block comment')
			}
			continue
		}
		break
	}
}

fn (p &QasmParser) span_eq(start int, len int, lit string) bool {
	if len != lit.len || start < 0 || start + len > p.src.len {
		return false
	}
	for i in 0 .. len {
		if p.src[start + i] != lit[i] {
			return false
		}
	}
	return true
}

fn (p &QasmParser) spans_eq(a_start int, a_len int, b_start int, b_len int) bool {
	if a_len != b_len {
		return false
	}
	for i in 0 .. a_len {
		if p.src[a_start + i] != p.src[b_start + i] {
			return false
		}
	}
	return true
}

fn (mut p QasmParser) read_ident() !(int, int, int, int) {
	p.skip_ws_and_comments()!
	sl := p.line
	sc := p.col
	if p.eof() || !is_ident_start(p.peek()) {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl, sc,
			'expected identifier')
	}
	start := p.pos
	for !p.eof() && is_ident_char(p.peek()) {
		p.advance()
	}
	return start, p.pos - start, sl, sc
}

fn (mut p QasmParser) read_uint() !int {
	p.skip_ws_and_comments()!
	sl := p.line
	sc := p.col
	if p.eof() || !is_digit(p.peek()) {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl, sc,
			'expected non-negative integer')
	}
	mut val := i64(0)
	for !p.eof() && is_digit(p.peek()) {
		d := i64(p.advance() - `0`)
		if val > (i64(max_int) - d) / 10 {
			return p.fail_at(.limit_exceeded, err_limit_exceeded, .limit_exceeded, sl,
				sc, 'integer literal overflow')
		}
		val = val * 10 + d
	}
	return int(val)
}

fn (mut p QasmParser) expect_char(ch u8) ! {
	p.skip_ws_and_comments()!
	sl := p.line
	sc := p.col
	if p.eof() || p.peek() != ch {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl, sc,
			'unexpected token')
	}
	p.advance()
}

fn (mut p QasmParser) expect_semicolon() ! {
	last_line := p.line
	last_col := p.col
	p.skip_ws_and_comments()!
	if p.eof() || p.peek() != `;` {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, last_line,
			last_col, 'expected ;')
	}
	p.advance()
}

fn (mut p QasmParser) parse_number() !f64 {
	sl := p.line
	sc := p.col
	start := p.pos
	mut seen_digit := false
	for !p.eof() && is_digit(p.peek()) {
		seen_digit = true
		p.advance()
	}
	if !p.eof() && p.peek() == `.` {
		p.advance()
		for !p.eof() && is_digit(p.peek()) {
			seen_digit = true
			p.advance()
		}
	}
	if !seen_digit {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl, sc,
			'invalid numeric literal')
	}
	if !p.eof() && (p.peek() == `e` || p.peek() == `E`) {
		p.advance()
		if !p.eof() && (p.peek() == `-` || p.peek() == `+`) {
			p.advance()
		}
		if p.eof() || !is_digit(p.peek()) {
			return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, p.line,
				p.col, 'invalid scientific exponent')
		}
		for !p.eof() && is_digit(p.peek()) {
			p.advance()
		}
	}
	if !p.eof() && (is_ident_char(p.peek()) || p.peek() == `.`) {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, p.line,
			p.col, 'invalid numeric literal')
	}
	end := p.pos
	tok := unsafe { tos(&u8(p.src.str) + start, end - start) }
	val := strconv.atof64(tok) or {
		errors.destroy_error(err)
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl, sc,
			'invalid numeric literal')
	}
	if !math.is_finite(val) {
		return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input, sl,
			sc, 'non-finite numeric literal')
	}
	return val
}

fn (mut p QasmParser) parse_expr(depth int) !f64 {
	if depth > max_expr_depth {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, p.line,
			p.col, 'angle expression nesting depth exceeded')
	}
	mut lhs := p.parse_term(depth + 1)!
	for {
		p.skip_ws_and_comments()!
		if p.eof() {
			break
		}
		ch := p.peek()
		if ch == `+` {
			p.advance()
			rhs := p.parse_term(depth + 1)!
			lhs += rhs
		} else if ch == `-` {
			p.advance()
			rhs := p.parse_term(depth + 1)!
			lhs -= rhs
		} else {
			break
		}
		if !math.is_finite(lhs) {
			return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input,
				p.line, p.col, 'non-finite angle expression')
		}
	}
	return lhs
}

fn (mut p QasmParser) parse_term(depth int) !f64 {
	if depth > max_expr_depth {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, p.line,
			p.col, 'angle expression nesting depth exceeded')
	}
	mut lhs := p.parse_unary(depth + 1)!
	for {
		p.skip_ws_and_comments()!
		if p.eof() {
			break
		}
		ch := p.peek()
		if ch == `*` {
			p.advance()
			rhs := p.parse_unary(depth + 1)!
			lhs *= rhs
		} else if ch == `/` {
			sl := p.line
			sc := p.col
			p.advance()
			rhs := p.parse_unary(depth + 1)!
			if rhs == 0.0 {
				return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input,
					sl, sc, 'division by zero in angle expression')
			}
			lhs /= rhs
		} else {
			break
		}
		if !math.is_finite(lhs) {
			return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input,
				p.line, p.col, 'non-finite angle expression')
		}
	}
	return lhs
}

fn (mut p QasmParser) parse_unary(depth int) !f64 {
	if depth > max_expr_depth {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, p.line,
			p.col, 'angle expression nesting depth exceeded')
	}
	p.skip_ws_and_comments()!
	if !p.eof() && p.peek() == `-` {
		p.advance()
		return -p.parse_unary(depth + 1)!
	}
	if !p.eof() && p.peek() == `+` {
		p.advance()
		return p.parse_unary(depth + 1)!
	}
	return p.parse_primary(depth + 1)
}

fn (mut p QasmParser) parse_primary(depth int) !f64 {
	if depth > max_expr_depth {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, p.line,
			p.col, 'angle expression nesting depth exceeded')
	}
	p.skip_ws_and_comments()!
	sl := p.line
	sc := p.col
	if p.eof() {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl, sc,
			'unexpected end of angle expression')
	}
	ch := p.peek()
	if ch == `(` {
		p.advance()
		v := p.parse_expr(depth + 1)!
		p.expect_char(`)`)!
		return v
	}
	if is_digit(ch) || ch == `.` {
		return p.parse_number()
	}
	if is_ident_start(ch) {
		start, len, il, ic := p.read_ident()!
		if p.span_eq(start, len, 'pi') {
			return math.pi
		}
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, il, ic,
			'unknown constant in angle expression')
	}
	return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl, sc, 'invalid token in angle expression')
}

fn (p &QasmParser) is_reserved_reg_name(start int, len int) bool {
	if p.span_eq(start, len, 'OPENQASM') || p.span_eq(start, len, 'include')
		|| p.span_eq(start, len, 'qreg') || p.span_eq(start, len, 'creg')
		|| p.span_eq(start, len, 'gate') || p.span_eq(start, len, 'barrier')
		|| p.span_eq(start, len, 'reset') || p.span_eq(start, len, 'measure')
		|| p.span_eq(start, len, 'if') || p.span_eq(start, len, 'pi') {
		return true
	}
	if p.profile == .openqasm_2 {
		return p.span_eq(start, len, 'opaque') || p.span_eq(start, len, 'sin')
			|| p.span_eq(start, len, 'cos') || p.span_eq(start, len, 'tan')
			|| p.span_eq(start, len, 'exp') || p.span_eq(start, len, 'ln')
			|| p.span_eq(start, len, 'sqrt')
	}
	if p.profile == .openqasm_3 {
		return p.span_eq(start, len, 'defcalgrammar') || p.span_eq(start, len, 'def')
			|| p.span_eq(start, len, 'cal') || p.span_eq(start, len, 'defcal')
			|| p.span_eq(start, len, 'extern') || p.span_eq(start, len, 'box')
			|| p.span_eq(start, len, 'let') || p.span_eq(start, len, 'break')
			|| p.span_eq(start, len, 'continue') || p.span_eq(start, len, 'else')
			|| p.span_eq(start, len, 'end') || p.span_eq(start, len, 'return')
			|| p.span_eq(start, len, 'for') || p.span_eq(start, len, 'while')
			|| p.span_eq(start, len, 'in') || p.span_eq(start, len, 'input')
			|| p.span_eq(start, len, 'output') || p.span_eq(start, len, 'const')
			|| p.span_eq(start, len, 'readonly') || p.span_eq(start, len, 'mutable')
			|| p.span_eq(start, len, 'qubit') || p.span_eq(start, len, 'bool')
			|| p.span_eq(start, len, 'bit') || p.span_eq(start, len, 'int')
			|| p.span_eq(start, len, 'uint') || p.span_eq(start, len, 'float')
			|| p.span_eq(start, len, 'angle') || p.span_eq(start, len, 'complex')
			|| p.span_eq(start, len, 'array') || p.span_eq(start, len, 'void')
			|| p.span_eq(start, len, 'duration') || p.span_eq(start, len, 'stretch')
			|| p.span_eq(start, len, 'gphase') || p.span_eq(start, len, 'inv')
			|| p.span_eq(start, len, 'pow') || p.span_eq(start, len, 'ctrl')
			|| p.span_eq(start, len, 'negctrl') || p.span_eq(start, len, 'durationof')
			|| p.span_eq(start, len, 'delay') || p.span_eq(start, len, 'im')
			|| p.span_eq(start, len, 'true') || p.span_eq(start, len, 'false')
			|| p.span_eq(start, len, 'tau') || p.span_eq(start, len, 'euler')
			|| p.span_eq(start, len, 'pragma')
	}
	return false
}

fn (mut p QasmParser) add_reg(name_start int, name_len int, is_quantum bool, size int, line int, col int) ! {
	if name_len <= 0 || name_len > quantum.max_register_name_bytes {
		return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input, line,
			col, 'invalid register name length')
	}
	b0 := p.src[name_start]
	if b0 < `a` || b0 > `z` || p.is_reserved_reg_name(name_start, name_len) {
		return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input, line,
			col, 'invalid register name')
	}
	if size <= 0 {
		return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input, line,
			col, 'register size must be positive')
	}
	for r in p.regs {
		if p.spans_eq(r.name_start, r.name_len, name_start, name_len) {
			return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input,
				line, col, 'duplicate register declaration')
		}
	}
	if p.regs.len >= p.limits.circuit_limits.max_registers {
		return p.fail_at(.limit_exceeded, err_limit_exceeded, .limit_exceeded, line,
			col, 'register limit exceeded')
	}
	mut offset := 0
	if is_quantum {
		if size > p.limits.circuit_limits.max_qubits - p.total_qubits {
			return p.fail_at(.limit_exceeded, err_limit_exceeded, .limit_exceeded, line,
				col, 'total qubits exceed circuit_limits.max_qubits')
		}
		offset = p.total_qubits
		p.total_qubits += size
	} else {
		if size > p.limits.circuit_limits.max_cbits - p.total_cbits {
			return p.fail_at(.limit_exceeded, err_limit_exceeded, .limit_exceeded, line,
				col, 'total cbits exceed circuit_limits.max_cbits')
		}
		offset = p.total_cbits
		p.total_cbits += size
	}
	p.regs << ParsedReg{
		name_start: name_start
		name_len:   name_len
		is_quantum: is_quantum
		offset:     offset
		size:       size
	}
}

fn (mut p QasmParser) parse_indexed_arg(want_quantum bool) !int {
	start, len, sl, sc := p.read_ident()!
	p.skip_ws_and_comments()!
	if !p.eof() && p.peek() != `[` {
		mut is_known_reg := false
		for i in 0 .. p.regs.len {
			if p.spans_eq(p.regs[i].name_start, p.regs[i].name_len, start, len) {
				is_known_reg = true
				break
			}
		}
		is_broadcast_delim := p.peek() == `;` || p.peek() == `,`
			|| (p.pos + 1 < p.src.len && p.src[p.pos] == `-` && p.src[p.pos + 1] == `>`)
		if is_known_reg && is_broadcast_delim {
			return p.fail_at(.unsupported_gate, err_unsupported_feature, .unsupported,
				sl, sc, 'register broadcast is not supported')
		}
	}
	p.expect_char(`[`)!
	idx := p.read_uint()!
	p.expect_char(`]`)!
	mut found_idx := -1
	for i in 0 .. p.regs.len {
		if p.spans_eq(p.regs[i].name_start, p.regs[i].name_len, start, len) {
			found_idx = i
			break
		}
	}
	if found_idx < 0 {
		return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input, sl,
			sc, 'undeclared register')
	}
	reg := p.regs[found_idx]
	if reg.is_quantum != want_quantum {
		return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input, sl,
			sc, 'register kind mismatch (quantum vs classical)')
	}
	if idx < 0 || idx >= reg.size {
		return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input, sl,
			sc, 'register index out of range')
	}
	return reg.offset + idx
}

fn (mut p QasmParser) push_op(op quantum.Operation, line int, col int) ! {
	if p.ops.len >= p.limits.circuit_limits.max_ops {
		return p.fail_at(.limit_exceeded, err_limit_exceeded, .limit_exceeded, line,
			col, 'operation count exceeds circuit_limits.max_ops')
	}
	p.ops << op
}

fn (mut p QasmParser) parse_header() ! {
	start, len, sl, sc := p.read_ident()!
	if !p.span_eq(start, len, 'OPENQASM') {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl, sc,
			'expected OPENQASM header')
	}
	p.skip_ws_and_comments()!
	vl := p.line
	vc := p.col
	if p.profile == .openqasm_2 {
		expected_ver := '2.0'
		mut matched := true
		for i in 0 .. expected_ver.len {
			if p.eof() || p.peek() != expected_ver[i] {
				matched = false
				break
			}
			p.advance()
		}
		if !matched {
			return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, vl,
				vc, 'OPENQASM version mismatch for selected profile')
		}
	} else {
		if p.eof() || p.peek() != `3` {
			return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, vl,
				vc, 'OPENQASM version mismatch for selected profile')
		}
		p.advance()
		if !p.eof() && p.peek() == `.` {
			p.advance()
			if p.eof() || p.peek() != `0` {
				return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input,
					vl, vc, 'OPENQASM version mismatch for selected profile')
			}
			p.advance()
		}
	}
	p.expect_semicolon()!
}

fn (mut p QasmParser) parse_include() ! {
	p.skip_ws_and_comments()!
	sl := p.line
	sc := p.col
	if p.eof() || p.peek() != `"` {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl, sc,
			'expected quoted include path')
	}
	p.advance()
	path_start := p.pos
	mut closed := false
	for !p.eof() {
		b := p.advance()
		if b == `\n` {
			break
		}
		if b == `"` {
			closed = true
			break
		}
	}
	if !closed {
		return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl, sc,
			'unterminated include string')
	}
	path_len := p.pos - 1 - path_start
	p.expect_semicolon()!
	expected_inc := if p.profile == .openqasm_2 { 'qelib1.inc' } else { 'stdgates.inc' }
	if !p.span_eq(path_start, path_len, expected_inc) {
		return p.fail_at(.unsupported_gate, err_unsupported_feature, .unsupported, sl,
			sc, 'unsupported include file')
	}
}

fn (mut p QasmParser) parse_statement() ! {
	start, len, sl, sc := p.read_ident()!
	if p.span_eq(start, len, 'include') {
		p.parse_include()!
		return
	}
	if p.span_eq(start, len, 'if') || p.span_eq(start, len, 'for') || p.span_eq(start, len, 'while')
		|| p.span_eq(start, len, 'else') {
		return p.fail_at(.unsupported_control_flow, err_unsupported_feature, .unsupported,
			sl, sc, 'control flow is not supported')
	}
	if p.span_eq(start, len, 'switch') {
		p.skip_ws_and_comments()!
		if p.eof() || p.peek() != `[` {
			return p.fail_at(.unsupported_control_flow, err_unsupported_feature, .unsupported,
				sl, sc, 'control flow is not supported')
		}
	}
	if p.span_eq(start, len, 'gate') {
		return p.fail_at(.unsupported_gate, err_unsupported_feature, .unsupported, sl,
			sc, 'custom gate declarations are not supported')
	}
	if p.span_eq(start, len, 'qreg') || p.span_eq(start, len, 'creg') {
		if p.profile != .openqasm_2 {
			return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl,
				sc, 'qreg/creg declarations are only valid in OpenQASM 2.0')
		}
		is_q := p.span_eq(start, len, 'qreg')
		r_start, r_len, rl, rc := p.read_ident()!
		p.expect_char(`[`)!
		sz := p.read_uint()!
		p.expect_char(`]`)!
		p.expect_semicolon()!
		p.add_reg(r_start, r_len, is_q, sz, rl, rc)!
		return
	}
	if p.span_eq(start, len, 'qubit') || p.span_eq(start, len, 'bit') {
		if p.profile != .openqasm_3 {
			return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl,
				sc, 'qubit/bit declarations are only valid in OpenQASM 3.0')
		}
		is_q := p.span_eq(start, len, 'qubit')
		p.skip_ws_and_comments()!
		mut sz := 1
		if !p.eof() && p.peek() == `[` {
			p.advance()
			sz = p.read_uint()!
			p.expect_char(`]`)!
		}
		r_start, r_len, rl, rc := p.read_ident()!
		p.expect_semicolon()!
		p.add_reg(r_start, r_len, is_q, sz, rl, rc)!
		return
	}
	if p.span_eq(start, len, 'measure') {
		if p.profile != .openqasm_2 {
			return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl,
				sc, 'measure -> syntax is only valid in OpenQASM 2.0')
		}
		q0 := p.parse_indexed_arg(true)!
		p.skip_ws_and_comments()!
		if p.pos + 1 >= p.src.len || p.src[p.pos] != `-` || p.src[p.pos + 1] != `>` {
			return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, p.line,
				p.col, 'expected -> in measure statement')
		}
		p.advance()
		p.advance()
		c0 := p.parse_indexed_arg(false)!
		p.expect_semicolon()!
		p.push_op(quantum.Operation{
			kind:  .measure
			q0:    q0
			cbit:  c0
			basis: .z
		}, sl, sc)!
		return
	}
	// Check OpenQASM 3.0 assignment measurement: c[0] = measure q[0];
	p.skip_ws_and_comments()!
	if !p.eof() && p.peek() == `[` {
		if p.profile != .openqasm_3 {
			return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, sl,
				sc, 'assignment measurement is only valid in OpenQASM 3.0')
		}
		p.advance()
		c_idx := p.read_uint()!
		p.expect_char(`]`)!
		mut found_c := -1
		for i in 0 .. p.regs.len {
			if p.spans_eq(p.regs[i].name_start, p.regs[i].name_len, start, len) {
				found_c = i
				break
			}
		}
		if found_c < 0 {
			return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input,
				sl, sc, 'undeclared classical register')
		}
		creg := p.regs[found_c]
		if creg.is_quantum {
			return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input,
				sl, sc, 'expected classical register on left of measurement assignment')
		}
		if c_idx < 0 || c_idx >= creg.size {
			return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input,
				sl, sc, 'classical bit index out of range')
		}
		p.expect_char(`=`)!
		m_start, m_len, ml, mc := p.read_ident()!
		if !p.span_eq(m_start, m_len, 'measure') {
			return p.fail_at(.syntax_invalid, err_syntax_invalid, .invalid_input, ml,
				mc, 'expected measure keyword')
		}
		q0 := p.parse_indexed_arg(true)!
		p.expect_semicolon()!
		p.push_op(quantum.Operation{
			kind:  .measure
			q0:    q0
			cbit:  creg.offset + c_idx
			basis: .z
		}, sl, sc)!
		return
	}
	// Match standard gate names.
	mut kind := quantum.GateKind.unset
	if p.span_eq(start, len, 'id') {
		kind = .id
	} else if p.span_eq(start, len, 'x') {
		kind = .x
	} else if p.span_eq(start, len, 'y') {
		kind = .y
	} else if p.span_eq(start, len, 'z') {
		kind = .z
	} else if p.span_eq(start, len, 'h') {
		kind = .h
	} else if p.span_eq(start, len, 's') {
		kind = .s
	} else if p.span_eq(start, len, 'sdg') {
		kind = .sdg
	} else if p.span_eq(start, len, 't') {
		kind = .t
	} else if p.span_eq(start, len, 'tdg') {
		kind = .tdg
	} else if p.span_eq(start, len, 'sx') {
		kind = .sx
	} else if p.span_eq(start, len, 'rx') {
		kind = .rx
	} else if p.span_eq(start, len, 'ry') {
		kind = .ry
	} else if p.span_eq(start, len, 'rz') {
		kind = .rz
	} else if p.span_eq(start, len, 'p') || p.span_eq(start, len, 'u1') {
		kind = .phase
	} else if p.span_eq(start, len, 'u3') || p.span_eq(start, len, 'u')
		|| (p.profile == .openqasm_2 && p.span_eq(start, len, 'U')) {
		kind = .u3
	} else if p.span_eq(start, len, 'cx')
		|| (p.profile == .openqasm_2 && p.span_eq(start, len, 'CX')) {
		kind = .cx
	} else if p.span_eq(start, len, 'cy') {
		kind = .cy
	} else if p.span_eq(start, len, 'cz') {
		kind = .cz
	} else if p.span_eq(start, len, 'swap') {
		kind = .swap
	} else if p.span_eq(start, len, 'ccx') {
		kind = .ccx
	} else if p.span_eq(start, len, 'reset') {
		kind = .reset
	} else if p.span_eq(start, len, 'barrier') {
		kind = .barrier
	} else {
		return p.fail_at(.unsupported_gate, err_unsupported_feature, .unsupported, sl,
			sc, 'unsupported gate')
	}
	mut theta := 0.0
	mut phi := 0.0
	mut lam := 0.0
	n_params := kind.param_count()
	if n_params == 1 {
		p.expect_char(`(`)!
		ang := p.parse_expr(0)!
		p.expect_char(`)`)!
		if kind == .phase {
			lam = ang
		} else {
			theta = ang
		}
	} else if n_params == 3 {
		p.expect_char(`(`)!
		theta = p.parse_expr(0)!
		p.expect_char(`,`)!
		phi = p.parse_expr(0)!
		p.expect_char(`,`)!
		lam = p.parse_expr(0)!
		p.expect_char(`)`)!
	}
	if kind == .barrier {
		q0 := p.parse_indexed_arg(true)!
		p.push_op(quantum.Operation{
			kind: .barrier
			q0:   q0
		}, sl, sc)!
		for {
			p.skip_ws_and_comments()!
			if !p.eof() && p.peek() == `,` {
				p.advance()
				qk := p.parse_indexed_arg(true)!
				p.push_op(quantum.Operation{
					kind: .barrier
					q0:   qk
				}, sl, sc)!
			} else {
				break
			}
		}
		p.expect_semicolon()!
		return
	}
	ar := kind.arity()
	if ar == 1 {
		q0 := p.parse_indexed_arg(true)!
		p.expect_semicolon()!
		p.push_op(quantum.Operation{
			kind:  kind
			q0:    q0
			theta: theta
			phi:   phi
			lam:   lam
		}, sl, sc)!
	} else if ar == 2 {
		q0 := p.parse_indexed_arg(true)!
		p.expect_char(`,`)!
		q1 := p.parse_indexed_arg(true)!
		p.expect_semicolon()!
		if q0 == q1 {
			return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input,
				sl, sc, 'duplicate qubit operand in two-qubit gate')
		}
		p.push_op(quantum.Operation{
			kind: kind
			q0:   q0
			q1:   q1
		}, sl, sc)!
	} else {
		q0 := p.parse_indexed_arg(true)!
		p.expect_char(`,`)!
		q1 := p.parse_indexed_arg(true)!
		p.expect_char(`,`)!
		q2 := p.parse_indexed_arg(true)!
		p.expect_semicolon()!
		if q0 == q1 || q0 == q2 || q1 == q2 {
			return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input,
				sl, sc, 'duplicate qubit operand in three-qubit gate')
		}
		p.push_op(quantum.Operation{
			kind: kind
			q0:   q0
			q1:   q1
			q2:   q2
		}, sl, sc)!
	}
}

fn (mut p QasmParser) parse_statements() ! {
	p.parse_header()!
	for {
		p.skip_ws_and_comments()!
		if p.eof() {
			break
		}
		p.parse_statement()!
	}
	if p.total_qubits < 1 {
		return p.fail_at(.semantic_invalid, err_semantic_invalid, .invalid_input, 1,
			1, 'circuit must declare at least one qubit')
	}
}

fn build_circuit_from_parsed(src string, regs []ParsedReg, ops []quantum.Operation, total_qubits int, total_cbits int, limits quantum.CircuitLimits) !quantum.Circuit {
	mut circ := quantum.new_circuit(total_qubits, total_cbits, limits)!
	mut ok := false
	defer {
		if !ok {
			circ.destroy()
		}
	}
	mut name_buf := []u8{cap: quantum.max_register_name_bytes}
	unsafe {
		name_buf.flags.set(.noslices)
	}
	defer {
		unsafe { name_buf.free() }
	}
	for r in regs {
		name_buf.clear()
		for k in 0 .. r.name_len {
			name_buf << src[r.name_start + k]
		}
		rname := name_buf.bytestr()
		if r.is_quantum {
			_ = circ.register_quantum(rname, r.size) or {
				unsafe { rname.free() }
				return err
			}
		} else {
			_ = circ.register_classical(rname, r.size) or {
				unsafe { rname.free() }
				return err
			}
		}
		unsafe { rname.free() }
	}
	for op in ops {
		circ.add_op(op)!
	}
	ok = true
	return circ
}

fn is_forbidden_control_byte(b u8) bool {
	return (b < 0x20 && b != `\t` && b != `\r` && b != `\n`) || b == 0x7f
}

fn check_qasm_preconditions(src string, profile FormatProfile, limits IoLimits) ! {
	if profile != .openqasm_2 && profile != .openqasm_3 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'profile must be openqasm_2 or openqasm_3')
	}
	limits.validate()!
	if src.len > limits.max_input_bytes {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'input exceeds max_input_bytes')
	}
	mut lines := 1
	for i in 0 .. src.len {
		b := src[i]
		if is_forbidden_control_byte(b) {
			return errors.new_literal(err_syntax_invalid, .invalid_input, 'control byte not allowed in OpenQASM input')
		}
		if b == `\r` && (i + 1 >= src.len || src[i + 1] != `\n`) {
			return errors.new_literal(err_syntax_invalid, .invalid_input, 'bare carriage return not allowed in OpenQASM input')
		}
		if b == `\n` {
			lines++
			if lines > limits.max_lines {
				return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'input exceeds max_lines')
			}
		}
	}
}

// parse_qasm parses bounded OpenQASM 2.0 or 3.0 text into an owned ParseResult.
// Unsupported control flow and custom gates fail closed with err_unsupported_feature.
pub fn parse_qasm(src string, profile FormatProfile, limits IoLimits) !ParseResult {
	check_qasm_preconditions(src, profile, limits)!
	mut parser := new_qasm_parser(src, profile, limits)
	parser.parse_statements() or {
		parser.free_buffers()
		return err
	}
	circ := build_circuit_from_parsed(src, parser.regs, parser.ops, parser.total_qubits,
		parser.total_cbits, limits.circuit_limits) or {
		parser.free_buffers()
		return err
	}
	parser.free_buffers()
	return ParseResult{
		initialized: true
		prof:        profile
		circ:        circ
		diags:       []Diagnostic{}
	}
}

// diagnose_qasm inspects OpenQASM source and returns the primary source-located Diagnostic
// when parsing fails, distinguishing unsupported features from syntax or semantic errors.
pub fn diagnose_qasm(src string, profile FormatProfile, limits IoLimits) !Diagnostic {
	if profile != .openqasm_2 && profile != .openqasm_3 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'profile must be openqasm_2 or openqasm_3')
	}
	limits.validate()!
	if src.len > limits.max_input_bytes {
		return new_diag(.error, .limit_exceeded, 1, 1, err_limit_exceeded, 'input exceeds max_input_bytes')
	}
	mut lines := 1
	mut col := 1
	for i in 0 .. src.len {
		b := src[i]
		if is_forbidden_control_byte(b) {
			return new_diag(.error, .syntax_invalid, lines, col, err_syntax_invalid,
				'control byte not allowed in OpenQASM input')
		}
		if b == `\r` && (i + 1 >= src.len || src[i + 1] != `\n`) {
			return new_diag(.error, .syntax_invalid, lines, col, err_syntax_invalid,
				'bare carriage return not allowed in OpenQASM input')
		}
		if b == `\n` {
			lines++
			col = 1
			if lines > limits.max_lines {
				return new_diag(.error, .limit_exceeded, lines, 1, err_limit_exceeded,
					'input exceeds max_lines')
			}
		} else {
			col++
		}
	}
	mut parser := new_qasm_parser(src, profile, limits)
	mut parsed_ok := true
	mut err_code := 0
	parser.parse_statements() or {
		parsed_ok = false
		err_code = errors.code_of(err)
		errors.destroy_error(err)
	}
	if parsed_ok {
		if mut c := build_circuit_from_parsed(src, parser.regs, parser.ops, parser.total_qubits,
			parser.total_cbits, limits.circuit_limits)
		{
			c.destroy()
			parser.free_buffers()
			return new_diag(.info_ok, .none_valid, 1, 1, 0, 'ok')
		} else {
			err_code = errors.code_of(err)
			errors.destroy_error(err)
		}
	}
	if parser.has_diag {
		d := parser.diag
		parser.diag = Diagnostic{}
		parser.has_diag = false
		parser.free_buffers()
		return d
	}
	parser.free_buffers()
	return new_diag(.error, .syntax_invalid, 1, 1, err_code, 'parse failed')
}

fn map_json_err(err IError) IError {
	code := errors.code_of(err)
	errors.destroy_error(err)
	if code == json.err_buffer_too_small || code == json.err_limit_exceeded {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'QIR manifest exceeds max_output_bytes')
	}
	return errors.new_literal(err_invalid_config, .invalid_input, 'failed to encode QIR manifest JSON')
}

// write_qir_manifest_json_into encodes a QIR profile compatibility manifest for c
// as deterministic JSON into dst via codec.json. Error-atomic on dst overflow.
pub fn write_qir_manifest_json_into(c &quantum.Circuit, profile QirProfile, mut dst []u8, limits IoLimits) !int {
	limits.validate()!
	profile.validate()!
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	c.validate()!
	if c.num_qubits() > limits.circuit_limits.max_qubits
		|| c.num_cbits() > limits.circuit_limits.max_cbits
		|| c.op_count() > limits.circuit_limits.max_ops
		|| c.register_count() > limits.circuit_limits.max_registers {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'circuit exceeds IoLimits.circuit_limits')
	}
	rep := profile.check_circuit(c)!
	staged_len := if limits.max_output_bytes < max_qir_manifest_staged_bytes {
		limits.max_output_bytes
	} else {
		max_qir_manifest_staged_bytes
	}
	mut storage := [max_qir_manifest_staged_bytes]u8{}
	mut staged := unsafe { (&storage[0]).vbytes(staged_len) }
	jlim := json.JsonLimits{
		max_bytes:        u64(staged_len)
		max_depth:        8
		max_tokens:       64
		max_string_bytes: 256
		max_members:      32
	}
	mut enc := json.new_encoder_into(mut staged, jlim, .minimal) or { return map_json_err(err) }
	prof_name := if profile.profile == .qir_base_profile {
		'qir_base_profile'
	} else {
		'qir_adaptive_profile'
	}
	enc.begin_object() or { return map_json_err(err) }
	enc.write_key('profile') or { return map_json_err(err) }
	enc.write_string(prof_name) or { return map_json_err(err) }
	enc.write_key('major_version') or { return map_json_err(err) }
	enc.write_i64(i64(profile.major_version)) or { return map_json_err(err) }
	enc.write_key('minor_version') or { return map_json_err(err) }
	enc.write_i64(i64(profile.minor_version)) or { return map_json_err(err) }
	enc.write_key('num_qubits') or { return map_json_err(err) }
	enc.write_i64(i64(c.num_qubits())) or { return map_json_err(err) }
	enc.write_key('num_cbits') or { return map_json_err(err) }
	enc.write_i64(i64(c.num_cbits())) or { return map_json_err(err) }
	enc.write_key('op_count') or { return map_json_err(err) }
	enc.write_i64(i64(c.op_count())) or { return map_json_err(err) }
	enc.write_key('compatible') or { return map_json_err(err) }
	enc.write_bool(rep.compatible) or { return map_json_err(err) }
	enc.write_key('mid_circuit_measures') or { return map_json_err(err) }
	enc.write_i64(i64(rep.mid_circuit_measures)) or { return map_json_err(err) }
	enc.write_key('reset_count') or { return map_json_err(err) }
	enc.write_i64(i64(rep.reset_count)) or { return map_json_err(err) }
	enc.write_key('violation_code') or { return map_json_err(err) }
	enc.write_i64(i64(rep.violation_code)) or { return map_json_err(err) }
	enc.end_object() or { return map_json_err(err) }
	enc.finish() or { return map_json_err(err) }
	n := enc.written_len()
	if dst.len < n {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small')
	}
	for i in 0 .. n {
		dst[i] = staged[i]
	}
	return n
}
