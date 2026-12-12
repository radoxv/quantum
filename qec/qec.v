// Module qec implements the V6 `quantum.qec` surface: Repetition [[d,1,d]] and
// Steane [[7,1,3]] code specifications, BitSet/Syndrome parity checks, validated
// built-in and audited external decoders, and LogicalErrorRate benchmarking.
// Research and benchmarking only; not safety-certified.
module qec

import base.errors
import collections.bitset
import observe
import quantum.noise
import quantum.stabilizer

// Local stable error codes for quantum.qec (210700..210799).
pub const err_invalid_config = 210701
pub const err_uninitialized = 210702
pub const err_unreviewed_provider = 210703
pub const err_dimension_mismatch = 210704
pub const err_out_of_bounds = 210705
pub const err_limit_exceeded = 210706
pub const err_provider_failed = 210707
pub const err_incompatible_decoder = 210708
pub const err_unsupported_sector = 210709
pub const err_invalid_clock = 210710

// is_safety_certified reports whether qec is qualified for safety-critical use.
// Always false: research and benchmarking decoder library only.
pub fn is_safety_certified() bool {
	return false
}

// ErrorSector selects the Pauli error sector for CSS syndrome computation and decoding.
// Zero value .unset fails closed.
pub enum ErrorSector {
	unset
	bit_flip_x
	phase_flip_z
}

// CodeFamily identifies a supported QEC code family. Zero value .unset fails closed.
pub enum CodeFamily {
	unset
	repetition_bit_flip
	repetition_phase_flip
	steane_7_1_3
}

// DecoderKind selects a validated built-in or audited external decoder.
// Zero value .unset fails closed.
pub enum DecoderKind {
	unset
	repetition_min_weight
	steane_lookup
	external_provider
}

// DecodeStatus reports the termination status of one syndrome decoding attempt.
// Zero value .unset fails closed.
pub enum DecodeStatus {
	unset
	converged
	uncorrectable
	limit_exceeded
}

// CodeSpec defines the parameters and parity-check geometry of a QEC code.
// Single owner; call destroy() idempotently under -gc none.
pub struct CodeSpec {
	fam         CodeFamily
	dist        int
	n_data      int
	n_checks    int
	n_logical   int
	initialized bool
mut:
	ver string
}

// new_repetition_code constructs a bit-flip Repetition [[distance, 1, distance]] CodeSpec
// for any odd distance >= 3.
pub fn new_repetition_code(distance int) !CodeSpec {
	_ = distance
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// new_repetition_phase_code constructs a phase-flip Repetition [[distance, 1, distance]] CodeSpec
// for any odd distance >= 3.
pub fn new_repetition_phase_code(distance int) !CodeSpec {
	_ = distance
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// new_steane_code constructs the Steane [[7, 1, 3]] CSS CodeSpec (3 parity checks per sector).
pub fn new_steane_code() !CodeSpec {
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// is_valid reports whether s is initialized and not destroyed.
pub fn (s &CodeSpec) is_valid() bool {
	return s.initialized && s.fam != .unset && s.dist >= 3
}

// family returns the CodeFamily of s.
pub fn (s &CodeSpec) family() CodeFamily {
	return s.fam
}

// version returns a borrowed view of the code specification version label.
pub fn (s &CodeSpec) version() string {
	return s.ver
}

// distance returns the code distance d >= 3.
pub fn (s &CodeSpec) distance() int {
	return s.dist
}

// num_data_qubits returns the number of physical data qubits n.
pub fn (s &CodeSpec) num_data_qubits() int {
	return s.n_data
}

// num_checks returns the number of parity checks m.
pub fn (s &CodeSpec) num_checks() int {
	return s.n_checks
}

// num_logical_qubits returns the number of encoded logical qubits k.
pub fn (s &CodeSpec) num_logical_qubits() int {
	return s.n_logical
}

// validate verifies structural consistency of s.
pub fn (s &CodeSpec) validate() ! {
	_ = s
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// compute_syndrome computes H_sector * error_bits (mod 2) as an owned stabilizer.Syndrome.
// Rejects unsupported sectors (e.g., .phase_flip_z on bit-flip repetition) with err_unsupported_sector.
pub fn (s &CodeSpec) compute_syndrome(error_bits &bitset.BitSet, sector ErrorSector) !stabilizer.Syndrome {
	_ = s
	_ = error_bits
	_ = sector
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// logical_parity computes whether error_bits anticommutes with the sector's logical observable.
pub fn (s &CodeSpec) logical_parity(error_bits &bitset.BitSet, sector ErrorSector) !bool {
	_ = s
	_ = error_bits
	_ = sector
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// clone creates an independent owned copy of s.
pub fn (s &CodeSpec) clone() !CodeSpec {
	_ = s
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy releases owned specification strings idempotently under -gc none.
pub fn (mut s CodeSpec) destroy() {
	s = CodeSpec{}
}

// DecodeReply is the constructible status returned by an external DecodeFn adapter.
// Decoder independently validates scratch correction weight, syndrome match, and logical flip
// before committing into caller dst and constructing DecodeOutcome.
pub struct DecodeReply {
pub:
	status     DecodeStatus
	iterations int
}

// DecodeFn is the callback signature for an external reviewed QEC decoder adapter.
// self is the borrowed provider context; scratch is a Decoder-owned fresh BitSet of size num_data_qubits.
pub type DecodeFn = fn (self voidptr, spec &CodeSpec, sector ErrorSector, syndrome &stabilizer.Syndrome, mut scratch bitset.BitSet) !DecodeReply

// DecoderProviderRef is a borrowed vtable handle to an external reviewed decoder.
// caller_attests_review is an explicit caller attestation (not independent audit proof or sandbox isolation);
// new_decoder also runs a conformance smoke-check on the all-zero syndrome.
pub struct DecoderProviderRef {
pub:
	self                  voidptr
	name                  string
	version               string
	caller_attests_review bool
	decode_fn             DecodeFn = unsafe { nil }
}

// validate enforces non-empty name/version, explicit caller attestation, and non-nil decode_fn.
pub fn (p DecoderProviderRef) validate() ! {
	_ = p
	return errors.new_literal(err_unreviewed_provider, .unsupported, 'not implemented')
}

// DecodeOutcome summarizes a single independently verified syndrome decoding invocation.
// Pure value type with zero heap allocations.
pub struct DecodeOutcome {
	ready bool
pub:
	status            DecodeStatus
	correction_weight int
	logical_flip      bool
	iterations        int
}

// is_valid reports whether o holds a valid constructed outcome.
pub fn (o DecodeOutcome) is_valid() bool {
	return o.ready && o.status != .unset
}

// DecoderConfig configures decoder selection, bounds, CI policy, and optional external provider.
// Zero value fails validate() closed.
pub struct DecoderConfig {
pub:
	kind             DecoderKind
	sector           ErrorSector
	max_iterations   int
	max_shots        int
	confidence_level f64
	ci_method        noise.CiMethod
	provider         DecoderProviderRef
}

// validate checks decoder kind, error sector, positive bounds, confidence level, CI method, and provider.
pub fn (cfg DecoderConfig) validate() ! {
	_ = cfg
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// LogicalErrorRate reports logical failure rate, exact denominator, CI, latency, and throughput.
// When monotonic elapsed time is 0 ns, timing_available is false and throughput_shots_per_sec is 0.0.
// Pure value type with zero heap allocations.
pub struct LogicalErrorRate {
	ready bool
pub:
	logical_errors           u64
	total_shots              u64
	rate                     f64
	ci                       noise.ConfidenceInterval
	timing_available         bool
	mean_latency_ns          f64
	throughput_shots_per_sec f64
}

// is_valid reports whether r holds a validated benchmark result.
pub fn (r LogicalErrorRate) is_valid() bool {
	return r.ready && r.total_shots > 0 && r.ci.is_valid()
}

// Decoder executes validated QEC syndrome decoding and benchmark evaluation against a CodeSpec.
// Single owner; call destroy() idempotently under -gc none.
pub struct Decoder {
	cfg         DecoderConfig
	initialized bool
mut:
	code      CodeSpec
	prov_name string
	prov_ver  string
}

// new_decoder validates spec, cfg, and sector compatibility, clones metadata, runs a trivial
// zero-syndrome conformance check for external providers, and constructs a Decoder.
pub fn new_decoder(spec &CodeSpec, cfg DecoderConfig) !Decoder {
	_ = spec
	_ = cfg
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// is_valid reports whether d is initialized and not destroyed.
pub fn (d &Decoder) is_valid() bool {
	return d.initialized && d.code.is_valid()
}

// spec_family returns the CodeFamily of d's CodeSpec.
pub fn (d &Decoder) spec_family() CodeFamily {
	return d.code.family()
}

// spec_distance returns the code distance of d's CodeSpec.
pub fn (d &Decoder) spec_distance() int {
	return d.code.distance()
}

// sector returns the ErrorSector decoded by d.
pub fn (d &Decoder) sector() ErrorSector {
	return d.cfg.sector
}

// decode infers a minimum-weight correction for syndrome into caller-supplied dst BitSet.
// External adapters execute on isolated scratch and commit to dst only after syndrome and
// bound verification; dst is left untouched on any error.
pub fn (d &Decoder) decode(syndrome &stabilizer.Syndrome, mut dst bitset.BitSet) !DecodeOutcome {
	_ = d
	_ = syndrome
	_ = dst
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// evaluate benchmarks d over borrowed syndromes against reference_logical_flips without
// retaining or destroying any element, timing monotonic latency via clk.
// .uncorrectable and .limit_exceeded outcomes count as logical errors in logical_errors/total_shots.
pub fn (d &Decoder) evaluate(syndromes []stabilizer.Syndrome, reference_logical_flips []bool, clk observe.ClockRef) !LogicalErrorRate {
	_ = d
	_ = syndromes
	_ = reference_logical_flips
	_ = clk
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy releases owned CodeSpec and metadata strings idempotently under -gc none.
pub fn (mut d Decoder) destroy() {
	d.code.destroy()
	d = Decoder{}
}
