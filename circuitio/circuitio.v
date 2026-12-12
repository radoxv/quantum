// Module circuitio implements the V6 `quantum.io` surface (renamed to avoid
// shadowing vlib/io): bounded OpenQASM 2.0/3.0 parsing and serialization,
// QIR execution profile checks, JSON manifest export, and source diagnostics.
module circuitio

import base.errors
import quantum

// Local stable error codes for quantum.circuitio (210100..210199).
pub const err_invalid_config = 210101
pub const err_uninitialized = 210102
pub const err_limit_exceeded = 210103
pub const err_buffer_too_small = 210104
pub const err_syntax_invalid = 210105
pub const err_unsupported_feature = 210106
pub const err_profile_violation = 210107
pub const err_semantic_invalid = 210108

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

// is_valid reports whether d holds a constructed diagnostic.
pub fn (d &Diagnostic) is_valid() bool {
	return d.initialized && d.severity != .unset && d.kind != .unset
}

// destroy releases owned diagnostic storage idempotently under -gc none.
pub fn (mut d Diagnostic) destroy() {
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
	_ = l
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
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
	_ = p
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// preset_qir_base_profile constructs a QIR 1.0 Base Profile (no mid-circuit measurement, reset, or dynamic control flow).
pub fn preset_qir_base_profile(max_qubits int, max_cbits int) !QirProfile {
	_ = max_qubits
	_ = max_cbits
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// preset_qir_adaptive_profile constructs a QIR 1.0 Adaptive Profile allowing mid-circuit measurement and reset.
pub fn preset_qir_adaptive_profile(max_qubits int, max_cbits int) !QirProfile {
	_ = max_qubits
	_ = max_cbits
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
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
	_ = p
	_ = c
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// enforce_circuit validates c against p and fails closed with err_profile_violation
// when c is incompatible with p.
pub fn (p QirProfile) enforce_circuit(c &quantum.Circuit) ! {
	_ = p
	_ = c
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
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
	_ = r
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// take_circuit transfers ownership of the parsed Circuit out of r, invalidating r's circuit slot.
pub fn (mut r ParseResult) take_circuit() !quantum.Circuit {
	_ = r
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// diagnostic_count returns the number of recorded diagnostics in r.
pub fn (r &ParseResult) diagnostic_count() int {
	return r.diags.len
}

// diagnostic_at returns a cloned Diagnostic at 0 <= index < diagnostic_count().
pub fn (r &ParseResult) diagnostic_at(index int) !Diagnostic {
	_ = r
	_ = index
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy releases owned circuit and diagnostics idempotently under -gc none.
pub fn (mut r ParseResult) destroy() {
	r.circ.destroy()
	r = ParseResult{}
}

// write_qasm_into formats c into caller-provided dst in OpenQASM 2.0 or 3.0.
// Error-atomic: dst is left untouched if validation fails or dst.len is too small.
pub fn write_qasm_into(c &quantum.Circuit, profile FormatProfile, mut dst []u8, limits IoLimits) !int {
	_ = c
	_ = profile
	_ = dst
	_ = limits
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// to_qasm formats c into a newly allocated OpenQASM string (caller frees under -gc none).
pub fn to_qasm(c &quantum.Circuit, profile FormatProfile, limits IoLimits) !string {
	_ = c
	_ = profile
	_ = limits
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// parse_qasm parses bounded OpenQASM 2.0 or 3.0 text into an owned ParseResult.
// Unsupported control flow and custom gates fail closed with err_unsupported_feature.
pub fn parse_qasm(src string, profile FormatProfile, limits IoLimits) !ParseResult {
	_ = src
	_ = profile
	_ = limits
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// diagnose_qasm inspects OpenQASM source and returns the primary source-located Diagnostic
// when parsing fails, distinguishing unsupported features from syntax or semantic errors.
pub fn diagnose_qasm(src string, profile FormatProfile, limits IoLimits) !Diagnostic {
	_ = src
	_ = profile
	_ = limits
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// write_qir_manifest_json_into encodes a QIR profile compatibility manifest for c
// as deterministic JSON into dst via codec.json. Error-atomic on dst overflow.
pub fn write_qir_manifest_json_into(c &quantum.Circuit, profile QirProfile, mut dst []u8, limits IoLimits) !int {
	_ = c
	_ = profile
	_ = dst
	_ = limits
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}
