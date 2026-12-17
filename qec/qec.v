// Module qec implements the V6 `quantum.qec` surface: Repetition [[d,1,d]] and
// Steane [[7,1,3]] code specifications, BitSet/Syndrome parity checks, validated
// built-in and audited external decoders, and LogicalErrorRate benchmarking.
// Research and benchmarking only; not safety-certified.
module qec

import base.errors
import collections.bitset
import math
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
	if distance < 3 || distance % 2 == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'repetition code distance must be an odd integer >= 3')
	}
	return CodeSpec{
		fam:         .repetition_bit_flip
		dist:        distance
		n_data:      distance
		n_checks:    distance - 1
		n_logical:   1
		initialized: true
		ver:         'rep-1.0'.clone()
	}
}

// new_repetition_phase_code constructs a phase-flip Repetition [[distance, 1, distance]] CodeSpec
// for any odd distance >= 3.
pub fn new_repetition_phase_code(distance int) !CodeSpec {
	if distance < 3 || distance % 2 == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'repetition phase code distance must be an odd integer >= 3')
	}
	return CodeSpec{
		fam:         .repetition_phase_flip
		dist:        distance
		n_data:      distance
		n_checks:    distance - 1
		n_logical:   1
		initialized: true
		ver:         'rep-phase-1.0'.clone()
	}
}

// new_steane_code constructs the Steane [[7, 1, 3]] CSS CodeSpec (3 parity checks per sector).
pub fn new_steane_code() !CodeSpec {
	return CodeSpec{
		fam:         .steane_7_1_3
		dist:        3
		n_data:      7
		n_checks:    3
		n_logical:   1
		initialized: true
		ver:         'steane-713-1.0'.clone()
	}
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

fn (s &CodeSpec) validate_sector(sector ErrorSector) ! {
	if sector == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'error sector must not be .unset')
	}
	match s.fam {
		.repetition_bit_flip {
			if sector != .bit_flip_x {
				return errors.new_literal(err_unsupported_sector, .unsupported, 'bit-flip repetition code supports only .bit_flip_x sector')
			}
		}
		.repetition_phase_flip {
			if sector != .phase_flip_z {
				return errors.new_literal(err_unsupported_sector, .unsupported, 'phase-flip repetition code supports only .phase_flip_z sector')
			}
		}
		.steane_7_1_3 {}
		.unset {
			return errors.new_literal(err_uninitialized, .invalid_input, 'code spec is uninitialized')
		}
	}
}

// validate verifies structural consistency of s.
pub fn (s &CodeSpec) validate() ! {
	if !s.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'code spec is uninitialized')
	}
	match s.fam {
		.repetition_bit_flip, .repetition_phase_flip {
			if s.dist < 3 || s.dist % 2 == 0 || s.n_data != s.dist || s.n_checks != s.dist - 1
				|| s.n_logical != 1 {
				return errors.new_literal(err_invalid_config, .invalid_input, 'invalid repetition code parameters')
			}
		}
		.steane_7_1_3 {
			if s.dist != 3 || s.n_data != 7 || s.n_checks != 3 || s.n_logical != 1 {
				return errors.new_literal(err_invalid_config, .invalid_input, 'invalid steane code parameters')
			}
		}
		.unset {
			return errors.new_literal(err_uninitialized, .invalid_input, 'code spec is uninitialized')
		}
	}
}

fn (s &CodeSpec) fill_syndrome(error_bits &bitset.BitSet, mut syn stabilizer.Syndrome) ! {
	match s.fam {
		.repetition_bit_flip, .repetition_phase_flip {
			for i in 0 .. s.n_checks {
				b0 := error_bits.test(i)!
				b1 := error_bits.test(i + 1)!
				if b0 != b1 {
					syn.set_triggered(i, true)!
				}
			}
		}
		.steane_7_1_3 {
			p0 := (error_bits.test(0)! != error_bits.test(2)!) != (error_bits.test(4)! != error_bits.test(6)!)
			p1 := (error_bits.test(1)! != error_bits.test(2)!) != (error_bits.test(5)! != error_bits.test(6)!)
			p2 := (error_bits.test(3)! != error_bits.test(4)!) != (error_bits.test(5)! != error_bits.test(6)!)
			if p0 {
				syn.set_triggered(0, true)!
			}
			if p1 {
				syn.set_triggered(1, true)!
			}
			if p2 {
				syn.set_triggered(2, true)!
			}
		}
		.unset {
			return errors.new_literal(err_uninitialized, .invalid_input, 'code spec is uninitialized')
		}
	}
}

// compute_syndrome computes H_sector * error_bits (mod 2) as an owned stabilizer.Syndrome.
// Rejects unsupported sectors (e.g., .phase_flip_z on bit-flip repetition) with err_unsupported_sector.
pub fn (s &CodeSpec) compute_syndrome(error_bits &bitset.BitSet, sector ErrorSector) !stabilizer.Syndrome {
	s.validate()!
	if !error_bits.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'error_bits is uninitialized')
	}
	if error_bits.universe() != s.n_data {
		return errors.new_literal(err_dimension_mismatch, .invalid_input, 'error_bits universe does not match num_data_qubits')
	}
	s.validate_sector(sector)!
	mut syn := stabilizer.new_syndrome(s.n_checks)!
	s.fill_syndrome(error_bits, mut syn) or {
		syn.destroy()
		return err
	}
	return syn
}

// logical_parity computes whether error_bits anticommutes with the sector's logical observable.
pub fn (s &CodeSpec) logical_parity(error_bits &bitset.BitSet, sector ErrorSector) !bool {
	s.validate()!
	if !error_bits.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'error_bits is uninitialized')
	}
	if error_bits.universe() != s.n_data {
		return errors.new_literal(err_dimension_mismatch, .invalid_input, 'error_bits universe does not match num_data_qubits')
	}
	s.validate_sector(sector)!
	return (error_bits.count() & 1) == 1
}

// clone creates an independent owned copy of s.
pub fn (s &CodeSpec) clone() !CodeSpec {
	s.validate()!
	return CodeSpec{
		fam:         s.fam
		dist:        s.dist
		n_data:      s.n_data
		n_checks:    s.n_checks
		n_logical:   s.n_logical
		initialized: true
		ver:         s.ver.clone()
	}
}

// destroy releases owned specification strings idempotently under -gc none.
pub fn (mut s CodeSpec) destroy() {
	unsafe {
		s.ver.free()
	}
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
	if p.name == '' || p.version == '' || !p.caller_attests_review
		|| p.decode_fn == unsafe { nil } {
		return errors.new_literal(err_unreviewed_provider, .conflict, 'external decoder provider requires non-empty name/version, caller_attests_review, and decode_fn')
	}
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
	if cfg.kind == .unset || cfg.sector == .unset || cfg.max_iterations <= 0 || cfg.max_shots <= 0
		|| !math.is_finite(cfg.confidence_level) || cfg.confidence_level <= 0.0
		|| cfg.confidence_level >= 1.0 || cfg.ci_method == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid decoder configuration')
	}
	if cfg.kind == .external_provider {
		cfg.provider.validate()!
	}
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

fn smoke_check_provider_inner(code &CodeSpec, cfg DecoderConfig, zero_syn &stabilizer.Syndrome, mut scratch bitset.BitSet, mut check_syn stabilizer.Syndrome) ! {
	reply := cfg.provider.decode_fn(cfg.provider.self, code, cfg.sector, zero_syn, mut
		scratch) or {
		errors.destroy_error(err)
		return errors.new_literal(err_unreviewed_provider, .conflict, 'external decoder failed zero-syndrome smoke-check')
	}
	if reply.status != .converged || reply.iterations < 0 || reply.iterations > cfg.max_iterations {
		return errors.new_literal(err_unreviewed_provider, .conflict, 'external decoder failed zero-syndrome status check')
	}
	if !scratch.is_valid() || scratch.universe() != code.n_data {
		return errors.new_literal(err_unreviewed_provider, .conflict, 'external decoder corrupted scratch bitset during smoke-check')
	}
	code.fill_syndrome(scratch, mut check_syn)!
	w := check_syn.weight()
	if w != 0 {
		return errors.new_literal(err_unreviewed_provider, .conflict, 'external decoder failed zero-syndrome parity check')
	}
	if code.logical_parity(scratch, cfg.sector)! {
		return errors.new_literal(err_unreviewed_provider, .conflict, 'external decoder returned logical operator on zero syndrome')
	}
}

fn smoke_check_provider(code &CodeSpec, cfg DecoderConfig) ! {
	mut zero_syn := stabilizer.new_syndrome(code.n_checks)!
	defer {
		zero_syn.destroy()
	}
	mut scratch := bitset.new_bit_set(code.n_data)!
	defer {
		scratch.destroy()
	}
	mut check_syn := stabilizer.new_syndrome(code.n_checks)!
	defer {
		check_syn.destroy()
	}
	smoke_check_provider_inner(code, cfg, &zero_syn, mut scratch, mut check_syn)!
}

// new_decoder validates spec, cfg, and sector compatibility, clones metadata, runs a trivial
// zero-syndrome conformance check for external providers, and constructs a Decoder.
pub fn new_decoder(spec &CodeSpec, cfg DecoderConfig) !Decoder {
	spec.validate()!
	cfg.validate()!
	spec.validate_sector(cfg.sector)!
	match cfg.kind {
		.repetition_min_weight {
			if spec.fam != .repetition_bit_flip && spec.fam != .repetition_phase_flip {
				return errors.new_literal(err_incompatible_decoder, .conflict, 'repetition_min_weight decoder requires repetition code family')
			}
		}
		.steane_lookup {
			if spec.fam != .steane_7_1_3 {
				return errors.new_literal(err_incompatible_decoder, .conflict, 'steane_lookup decoder requires steane_7_1_3 code family')
			}
		}
		.external_provider {}
		.unset {
			return errors.new_literal(err_invalid_config, .invalid_input, 'decoder kind must not be .unset')
		}
	}
	mut cloned_spec := spec.clone()!
	if cfg.kind == .external_provider {
		smoke_check_provider(&cloned_spec, cfg) or {
			cloned_spec.destroy()
			return err
		}
	}
	prov_name := if cfg.provider.name.len > 0 { cfg.provider.name.clone() } else { '' }
	prov_ver := if cfg.provider.version.len > 0 { cfg.provider.version.clone() } else { '' }
	return Decoder{
		cfg:         cfg
		initialized: true
		code:        cloned_spec
		prov_name:   prov_name
		prov_ver:    prov_ver
	}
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

fn (d &Decoder) verify_scratch_syndrome(scratch &bitset.BitSet, syndrome &stabilizer.Syndrome) ! {
	mut check_syn := d.code.compute_syndrome(scratch, d.cfg.sector)!
	for i in 0 .. d.code.n_checks {
		a := check_syn.is_triggered(i) or {
			check_syn.destroy()
			return err
		}
		b := syndrome.is_triggered(i) or {
			check_syn.destroy()
			return err
		}
		if a != b {
			check_syn.destroy()
			return errors.new_literal(err_provider_failed, .unavailable, 'external decoder correction does not satisfy syndrome')
		}
	}
	check_syn.destroy()
}

fn (d &Decoder) decode_with_scratch(syndrome &stabilizer.Syndrome, mut scratch bitset.BitSet, mut dst bitset.BitSet) !DecodeOutcome {
	mut status := DecodeStatus.unset
	mut iterations := 0
	match d.cfg.kind {
		.repetition_min_weight {
			mut cur := false
			for i in 0 .. d.code.n_checks {
				if syndrome.is_triggered(i)! {
					cur = !cur
				}
				if cur {
					scratch.set(i + 1)!
				}
			}
			w_a := scratch.count()
			if w_a > d.code.n_data - w_a {
				for q in 0 .. d.code.n_data {
					scratch.toggle(q)!
				}
			}
			status = .converged
			iterations = 1
		}
		.steane_lookup {
			s0 := syndrome.is_triggered(0)!
			s1 := syndrome.is_triggered(1)!
			s2 := syndrome.is_triggered(2)!
			idx := (if s0 { 1 } else { 0 }) + (if s1 { 2 } else { 0 }) + (if s2 { 4 } else { 0 })
			if idx > 0 {
				scratch.set(idx - 1)!
			}
			status = .converged
			iterations = 1
		}
		.external_provider {
			reply := d.cfg.provider.decode_fn(d.cfg.provider.self, &d.code, d.cfg.sector,
				syndrome, mut scratch) or {
				errors.destroy_error(err)
				return errors.new_literal(err_provider_failed, .unavailable, 'external decoder failed')
			}
			if reply.status == .unset || reply.iterations < 0 {
				return errors.new_literal(err_provider_failed, .unavailable, 'external decoder returned invalid reply')
			}
			if reply.iterations > d.cfg.max_iterations {
				return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'external decoder exceeded max_iterations')
			}
			if !scratch.is_valid() || scratch.universe() != d.code.n_data {
				return errors.new_literal(err_provider_failed, .unavailable, 'external decoder corrupted scratch bitset')
			}
			if reply.status == .converged {
				d.verify_scratch_syndrome(&scratch, syndrome)!
				if syndrome.weight() == 0 && d.code.logical_parity(&scratch, d.cfg.sector)! {
					return errors.new_literal(err_provider_failed, .unavailable, 'external decoder returned logical operator on zero syndrome')
				}
			}
			status = reply.status
			iterations = reply.iterations
		}
		.unset {
			return errors.new_literal(err_uninitialized, .invalid_input, 'decoder kind is unset')
		}
	}
	if status != .converged {
		dst.clear()
		return DecodeOutcome{
			ready:             true
			status:            status
			correction_weight: 0
			logical_flip:      false
			iterations:        iterations
		}
	}
	weight := scratch.count()
	lflip := d.code.logical_parity(&scratch, d.cfg.sector)!
	scratch.intersection_into(&scratch, mut dst)!
	return DecodeOutcome{
		ready:             true
		status:            status
		correction_weight: weight
		logical_flip:      lflip
		iterations:        iterations
	}
}

// decode infers a minimum-weight correction for syndrome into caller-supplied dst BitSet.
// External adapters execute on isolated scratch and commit to dst only after syndrome and
// bound verification; dst is left untouched on any error.
pub fn (d &Decoder) decode(syndrome &stabilizer.Syndrome, mut dst bitset.BitSet) !DecodeOutcome {
	if !d.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'decoder is uninitialized')
	}
	if !syndrome.is_valid() || !dst.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'syndrome or dst bitset is uninitialized')
	}
	if syndrome.len() != d.code.n_checks || dst.universe() != d.code.n_data {
		return errors.new_literal(err_dimension_mismatch, .invalid_input, 'syndrome or dst dimension mismatch')
	}
	mut scratch := bitset.new_bit_set(d.code.n_data)!
	defer {
		scratch.destroy()
	}
	return d.decode_with_scratch(syndrome, mut scratch, mut dst)
}

fn (d &Decoder) evaluate_with_corr(syndromes []stabilizer.Syndrome, reference_logical_flips []bool, clk observe.ClockRef, mut corr bitset.BitSet) !LogicalErrorRate {
	start_ns := clk.now_mono_ns()!
	mut logical_errors := u64(0)
	for i in 0 .. syndromes.len {
		outcome := d.decode(&syndromes[i], mut corr)!
		if outcome.status != .converged || outcome.logical_flip != reference_logical_flips[i] {
			logical_errors++
		}
	}
	end_ns := clk.now_mono_ns()!
	if end_ns < start_ns {
		return errors.new_literal(err_invalid_clock, .invalid_input, 'monotonic clock regressed during evaluate')
	}
	total_shots := u64(syndromes.len)
	ci := noise.proportion_ci(logical_errors, total_shots, d.cfg.confidence_level, d.cfg.ci_method)!
	rate := f64(logical_errors) / f64(total_shots)
	mut timing_available := false
	mut mean_latency_ns := 0.0
	mut throughput := 0.0
	if end_ns > start_ns {
		elapsed := f64(end_ns - start_ns)
		timing_available = true
		mean_latency_ns = elapsed / f64(total_shots)
		throughput = f64(total_shots) * 1e9 / elapsed
	}
	return LogicalErrorRate{
		ready:                    true
		logical_errors:           logical_errors
		total_shots:              total_shots
		rate:                     rate
		ci:                       ci
		timing_available:         timing_available
		mean_latency_ns:          mean_latency_ns
		throughput_shots_per_sec: throughput
	}
}

// evaluate benchmarks d over borrowed syndromes against reference_logical_flips without
// retaining or destroying any element, timing monotonic latency via clk.
// .uncorrectable and .limit_exceeded outcomes count as logical errors in logical_errors/total_shots.
pub fn (d &Decoder) evaluate(syndromes []stabilizer.Syndrome, reference_logical_flips []bool, clk observe.ClockRef) !LogicalErrorRate {
	if !d.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'decoder is uninitialized')
	}
	if !clk.is_valid() {
		return errors.new_literal(err_invalid_clock, .invalid_input, 'clock is uninitialized')
	}
	if syndromes.len == 0 || syndromes.len != reference_logical_flips.len {
		return errors.new_literal(err_dimension_mismatch, .invalid_input, 'syndromes and reference_logical_flips must be non-empty and equal length')
	}
	if syndromes.len > d.cfg.max_shots {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'shot count exceeds max_shots')
	}
	for i in 0 .. syndromes.len {
		if !syndromes[i].is_valid() {
			return errors.new_literal(err_uninitialized, .invalid_input, 'syndrome element is uninitialized')
		}
		if syndromes[i].len() != d.code.n_checks {
			return errors.new_literal(err_dimension_mismatch, .invalid_input, 'syndrome length does not match code checks')
		}
	}
	mut corr := bitset.new_bit_set(d.code.n_data)!
	defer {
		corr.destroy()
	}
	return d.evaluate_with_corr(syndromes, reference_logical_flips, clk, mut corr)
}

// destroy releases owned CodeSpec and metadata strings idempotently under -gc none.
pub fn (mut d Decoder) destroy() {
	d.code.destroy()
	unsafe {
		d.prov_name.free()
		d.prov_ver.free()
	}
	d = Decoder{}
}
