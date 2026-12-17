module qec

import base.clock as bclock
import base.context as bctx
import base.errors
import collections.bitset
import math
import observe
import quantum.stabilizer

struct ExtProviderState {
mut:
	calls       int
	fail_mode   int // 0=ok, 1=write_then_err, 2=bad_syndrome, 3=limit_exceeded, 4=uncorrectable, 5=bad_status, 6=dirty_uncorrectable, 7=zero_syn_logical
	target_mask u32
}

fn ext_decode_cb(self voidptr, spec &CodeSpec, sector ErrorSector, syndrome &stabilizer.Syndrome, mut scratch bitset.BitSet) !DecodeReply {
	_ = sector
	mut st := unsafe { &ExtProviderState(self) }
	st.calls++
	if st.fail_mode == 1 && syndrome.weight() > 0 {
		scratch.set(0)!
		return error('injected provider failure')
	}
	if st.fail_mode == 2 && syndrome.weight() > 0 {
		// Leave scratch all-zero for a non-zero syndrome
		return DecodeReply{
			status:     .converged
			iterations: 1
		}
	}
	if st.fail_mode == 3 && syndrome.weight() > 0 {
		return DecodeReply{
			status:     .converged
			iterations: 999
		}
	}
	if st.fail_mode == 4 && syndrome.weight() > 0 {
		return DecodeReply{
			status:     .uncorrectable
			iterations: 2
		}
	}
	if st.fail_mode == 5 {
		return DecodeReply{
			status:     .unset
			iterations: 1
		}
	}
	if st.fail_mode == 6 && syndrome.weight() > 0 {
		scratch.set(0)!
		scratch.set(1)!
		return DecodeReply{
			status:     .uncorrectable
			iterations: 2
		}
	}
	if st.fail_mode == 7 && syndrome.weight() == 0 {
		for i in 0 .. spec.num_data_qubits() {
			scratch.set(i)!
		}
		return DecodeReply{
			status:     .converged
			iterations: 0
		}
	}
	if st.fail_mode == 8 && syndrome.weight() == 0 {
		scratch.destroy()
		return DecodeReply{
			status:     .converged
			iterations: 0
		}
	}
	if st.fail_mode == 9 && syndrome.weight() > 0 {
		scratch.destroy()
		return DecodeReply{
			status:     .converged
			iterations: 1
		}
	}
	if st.fail_mode == 10 && syndrome.weight() == 0 {
		scratch.destroy()
		scratch = bitset.new_bit_set(spec.num_data_qubits() + 2)!
		return DecodeReply{
			status:     .converged
			iterations: 0
		}
	}
	if st.fail_mode == 11 && syndrome.weight() > 0 {
		scratch.destroy()
		scratch = bitset.new_bit_set(spec.num_data_qubits() + 2)!
		return DecodeReply{
			status:     .converged
			iterations: 1
		}
	}
	if st.fail_mode == 12 && syndrome.weight() == 0 && st.calls > 1 {
		for i in 0 .. spec.num_data_qubits() {
			scratch.set(i)!
		}
		return DecodeReply{
			status:     .converged
			iterations: 1
		}
	}
	if syndrome.weight() == 0 {
		return DecodeReply{
			status:     .converged
			iterations: 0
		}
	}
	for i in 0 .. spec.num_data_qubits() {
		if (st.target_mask & (u32(1) << u32(i))) != 0 {
			scratch.set(i)!
		}
	}
	return DecodeReply{
		status:     .converged
		iterations: 1
	}
}

struct StepClockState {
mut:
	calls   int
	step_ns u64
	regress bool
}

fn step_mono_cb(data voidptr) u64 {
	mut st := unsafe { &StepClockState(data) }
	st.calls++
	if st.regress && st.calls > 1 {
		return 100
	}
	return u64(st.calls) * st.step_ns
}

fn dummy_wall_cb(data voidptr) !bclock.Timestamp {
	_ = data
	return bclock.now_utc()
}

fn test_is_safety_certified_false() {
	assert !is_safety_certified()
}

fn test_code_spec_constructors_and_lifecycle() ! {
	mut rep3 := new_repetition_code(3)!
	defer {
		rep3.destroy()
	}
	assert rep3.is_valid()
	assert rep3.family() == .repetition_bit_flip
	assert rep3.version() == 'rep-1.0'
	assert rep3.distance() == 3
	assert rep3.num_data_qubits() == 3
	assert rep3.num_checks() == 2
	assert rep3.num_logical_qubits() == 1
	rep3.validate()!

	mut rep_clone := rep3.clone()!
	assert rep_clone.is_valid()
	assert rep_clone.version() == 'rep-1.0'
	rep_clone.destroy()
	rep_clone.destroy() // idempotent
	assert !rep_clone.is_valid()
	assert rep3.is_valid()

	mut rep_phase := new_repetition_phase_code(5)!
	defer {
		rep_phase.destroy()
	}
	assert rep_phase.is_valid()
	assert rep_phase.family() == .repetition_phase_flip
	assert rep_phase.version() == 'rep-phase-1.0'
	assert rep_phase.distance() == 5
	assert rep_phase.num_data_qubits() == 5
	assert rep_phase.num_checks() == 4
	assert rep_phase.num_logical_qubits() == 1
	rep_phase.validate()!

	mut steane := new_steane_code()!
	defer {
		steane.destroy()
	}
	assert steane.is_valid()
	assert steane.family() == .steane_7_1_3
	assert steane.version() == 'steane-713-1.0'
	assert steane.distance() == 3
	assert steane.num_data_qubits() == 7
	assert steane.num_checks() == 3
	assert steane.num_logical_qubits() == 1
	steane.validate()!

	bad_ds := [-1, 0, 1, 2, 4, 6]!
	for bad_d in bad_ds {
		if _ := new_repetition_code(bad_d) {
			assert false
		} else {
			assert errors.code_of(err) == err_invalid_config
			errors.destroy_error(err)
		}
		if _ := new_repetition_phase_code(bad_d) {
			assert false
		} else {
			assert errors.code_of(err) == err_invalid_config
			errors.destroy_error(err)
		}
	}

	z := CodeSpec{}
	assert !z.is_valid()
	if _ := z.validate() {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
}

fn test_sector_validation_and_syndrome_errors() ! {
	mut rep_x := new_repetition_code(3)!
	defer {
		rep_x.destroy()
	}
	mut rep_z := new_repetition_phase_code(3)!
	defer {
		rep_z.destroy()
	}
	mut steane := new_steane_code()!
	defer {
		steane.destroy()
	}
	mut bs3 := bitset.new_bit_set(3)!
	defer {
		bs3.destroy()
	}
	bs3.set(1)!

	if _ := rep_x.compute_syndrome(&bs3, .phase_flip_z) {
		assert false
	} else {
		assert errors.code_of(err) == err_unsupported_sector
		errors.destroy_error(err)
	}
	if _ := rep_x.logical_parity(&bs3, .unset) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}
	if _ := rep_z.compute_syndrome(&bs3, .bit_flip_x) {
		assert false
	} else {
		assert errors.code_of(err) == err_unsupported_sector
		errors.destroy_error(err)
	}
	if _ := steane.compute_syndrome(&bs3, .bit_flip_x) {
		assert false
	} else {
		assert errors.code_of(err) == err_dimension_mismatch
		errors.destroy_error(err)
	}
}

fn test_decoder_config_and_compatibility() ! {
	mut rep := new_repetition_code(3)!
	defer {
		rep.destroy()
	}
	mut steane := new_steane_code()!
	defer {
		steane.destroy()
	}

	z_cfg := DecoderConfig{}
	if _ := z_cfg.validate() {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	bad_nan := DecoderConfig{
		kind:             .repetition_min_weight
		sector:           .bit_flip_x
		max_iterations:   4
		max_shots:        100
		confidence_level: math.nan()
		ci_method:        .wilson
	}
	if _ := bad_nan.validate() {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}

	// Incompatible built-in decoders
	if _ := new_decoder(&rep, DecoderConfig{
		kind:             .steane_lookup
		sector:           .bit_flip_x
		max_iterations:   4
		max_shots:        100
		confidence_level: 0.95
		ci_method:        .wilson
	})
	{
		assert false
	} else {
		assert errors.code_of(err) == err_incompatible_decoder
		errors.destroy_error(err)
	}

	if _ := new_decoder(&steane, DecoderConfig{
		kind:             .repetition_min_weight
		sector:           .bit_flip_x
		max_iterations:   4
		max_shots:        100
		confidence_level: 0.95
		ci_method:        .wilson
	})
	{
		assert false
	} else {
		assert errors.code_of(err) == err_incompatible_decoder
		errors.destroy_error(err)
	}
}

fn bit_is_set(b &bitset.BitSet, idx int) bool {
	return b.test(idx) or {
		errors.destroy_error(err)
		return false
	}
}

fn test_external_provider_smoke_check_and_atomicity() ! {
	mut rep := new_repetition_code(3)!
	defer {
		rep.destroy()
	}

	// Unreviewed provider rejected
	mut st_ok := ExtProviderState{
		target_mask: 2 // qubit 1
	}
	if _ := new_decoder(&rep, DecoderConfig{
		kind:             .external_provider
		sector:           .bit_flip_x
		max_iterations:   8
		max_shots:        100
		confidence_level: 0.95
		ci_method:        .wilson
		provider:         DecoderProviderRef{
			self:                  voidptr(&st_ok)
			name:                  'ext'
			version:               '1.0'
			caller_attests_review: false
			decode_fn:             ext_decode_cb
		}
	})
	{
		assert false
	} else {
		assert errors.code_of(err) == err_unreviewed_provider
		errors.destroy_error(err)
	}

	// Provider failing zero-syndrome smoke check rejected
	mut st_bad_smoke := ExtProviderState{
		fail_mode: 5
	}
	if _ := new_decoder(&rep, DecoderConfig{
		kind:             .external_provider
		sector:           .bit_flip_x
		max_iterations:   8
		max_shots:        100
		confidence_level: 0.95
		ci_method:        .wilson
		provider:         DecoderProviderRef{
			self:                  voidptr(&st_bad_smoke)
			name:                  'ext'
			version:               '1.0'
			caller_attests_review: true
			decode_fn:             ext_decode_cb
		}
	})
	{
		assert false
	} else {
		assert errors.code_of(err) == err_unreviewed_provider
		errors.destroy_error(err)
	}

	// Build non-zero syndrome for qubit 1
	mut err_bs := bitset.new_bit_set(3)!
	defer {
		err_bs.destroy()
	}
	err_bs.set(1)!
	mut syn := rep.compute_syndrome(&err_bs, .bit_flip_x)!
	defer {
		syn.destroy()
	}

	// Reviewed provider succeeds smoke check + decode
	mut dec := new_decoder(&rep, DecoderConfig{
		kind:             .external_provider
		sector:           .bit_flip_x
		max_iterations:   8
		max_shots:        100
		confidence_level: 0.95
		ci_method:        .wilson
		provider:         DecoderProviderRef{
			self:                  voidptr(&st_ok)
			name:                  'ext'
			version:               '1.0'
			caller_attests_review: true
			decode_fn:             ext_decode_cb
		}
	})!
	defer {
		dec.destroy()
	}
	assert dec.is_valid()
	assert dec.spec_family() == .repetition_bit_flip
	assert dec.spec_distance() == 3
	assert dec.sector() == .bit_flip_x

	mut dst := bitset.new_bit_set(3)!
	defer {
		dst.destroy()
	}
	outcome := dec.decode(&syn, mut dst)!
	assert outcome.is_valid()
	assert outcome.status == .converged
	assert outcome.correction_weight == 1
	assert outcome.logical_flip == true
	assert st_ok.calls == 2
	assert bit_is_set(&dst, 1)

	// Failure mode 1: write to scratch then return error -> dst untouched
	mut st_err := ExtProviderState{
		fail_mode: 1
	}
	mut dec_err := new_decoder(&rep, DecoderConfig{
		kind:             .external_provider
		sector:           .bit_flip_x
		max_iterations:   8
		max_shots:        100
		confidence_level: 0.95
		ci_method:        .wilson
		provider:         DecoderProviderRef{
			self:                  voidptr(&st_err)
			name:                  'ext-err'
			version:               '1.0'
			caller_attests_review: true
			decode_fn:             ext_decode_cb
		}
	})!
	defer {
		dec_err.destroy()
	}
	dst.clear()
	dst.set(2)!
	if _ := dec_err.decode(&syn, mut dst) {
		assert false
	} else {
		assert errors.code_of(err) == err_provider_failed
		errors.destroy_error(err)
	}
	assert dst.count() == 1 && bit_is_set(&dst, 2)

	// Failure mode 3: iteration limit exceeded -> err_limit_exceeded, dst untouched
	st_err.fail_mode = 3
	if _ := dec_err.decode(&syn, mut dst) {
		assert false
	} else {
		assert errors.code_of(err) == err_limit_exceeded
		errors.destroy_error(err)
	}
	assert dst.count() == 1 && bit_is_set(&dst, 2)

	// Failure mode 2: converged with wrong syndrome -> err_provider_failed, dst untouched
	st_err.fail_mode = 2
	if _ := dec_err.decode(&syn, mut dst) {
		assert false
	} else {
		assert errors.code_of(err) == err_provider_failed
		errors.destroy_error(err)
	}
	assert dst.count() == 1 && bit_is_set(&dst, 2)

	// Uncorrectable status propagates cleanly
	st_err.fail_mode = 4
	unc := dec_err.decode(&syn, mut dst)!
	assert unc.is_valid()
	assert unc.status == .uncorrectable
	assert dst.count() == 0
}

fn run_evaluate_checks(dec &Decoder, syns []stabilizer.Syndrome, refs []bool) ! {
	mut mc := bclock.new_manual_clock(bclock.now_utc(), 1000)!
	mclk := observe.manual_clock_ref(mc)!
	res_zero := dec.evaluate(syns, refs, mclk)!
	mc.destroy()
	assert res_zero.is_valid()
	assert res_zero.total_shots == 10
	assert res_zero.logical_errors == 1
	assert math.abs(res_zero.rate - 0.1) < 1e-12
	assert !res_zero.timing_available
	assert res_zero.mean_latency_ns == 0.0
	assert res_zero.throughput_shots_per_sec == 0.0

	// Non-zero elapsed deterministic custom clock
	mut cst := StepClockState{
		step_ns: 1000
	}
	mono := bctx.new_monotonic_source(step_mono_cb, voidptr(&cst), 42)!
	cclk := observe.custom_clock_ref(dummy_wall_cb, unsafe { nil }, mono)!
	res_timed := dec.evaluate(syns, refs, cclk)!
	assert res_timed.is_valid()
	assert res_timed.timing_available
	assert math.abs(res_timed.mean_latency_ns - 100.0) < 1e-9
	assert math.abs(res_timed.throughput_shots_per_sec - 1e7) < 1e-3

	// Clock regression -> err_invalid_clock
	mut rst := StepClockState{
		step_ns: 1000
		regress: true
	}
	rmono := bctx.new_monotonic_source(step_mono_cb, voidptr(&rst), 43)!
	rclk := observe.custom_clock_ref(dummy_wall_cb, unsafe { nil }, rmono)!
	if _ := dec.evaluate(syns, refs, rclk) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_clock
		errors.destroy_error(err)
	}
}

fn build_eval_fixture(rep &CodeSpec, total int, mut err_bs bitset.BitSet, mut syns []stabilizer.Syndrome, mut refs []bool) ! {
	err_bs.set(1)!
	for i in 0 .. total {
		s := rep.compute_syndrome(&err_bs, .bit_flip_x)!
		syns << s
		refs[i] = if i == 0 { false } else { true } // 1 logical error out of 10
	}
}

fn test_evaluate_timing_and_clock_errors() ! {
	mut rep := new_repetition_code(3)!
	defer {
		rep.destroy()
	}
	mut dec := new_decoder(&rep, DecoderConfig{
		kind:             .repetition_min_weight
		sector:           .bit_flip_x
		max_iterations:   4
		max_shots:        50
		confidence_level: 0.95
		ci_method:        .wilson
	})!
	defer {
		dec.destroy()
	}

	total := 10
	mut syns := []stabilizer.Syndrome{cap: total}
	unsafe {
		syns.flags.set(.noslices)
	}
	defer {
		for mut s in syns {
			s.destroy()
		}
		unsafe {
			syns.free()
		}
	}
	mut refs := []bool{len: total, init: false}
	unsafe {
		refs.flags.set(.noslices)
	}
	defer {
		unsafe {
			refs.free()
		}
	}

	mut err_bs := bitset.new_bit_set(3)!
	defer {
		err_bs.destroy()
	}
	build_eval_fixture(&rep, total, mut err_bs, mut syns, mut refs)!
	run_evaluate_checks(&dec, syns, refs)!
}

fn test_external_provider_non_converged_and_zero_syndrome_logical() ! {
	mut rep := new_repetition_code(3)!
	defer {
		rep.destroy()
	}

	// Adapter returning a logical operator on zero syndrome must be rejected
	mut st_log := ExtProviderState{
		fail_mode: 7
	}
	if _ := new_decoder(&rep, DecoderConfig{
		kind:             .external_provider
		sector:           .bit_flip_x
		max_iterations:   8
		max_shots:        100
		confidence_level: 0.95
		ci_method:        .wilson
		provider:         DecoderProviderRef{
			self:                  voidptr(&st_log)
			name:                  'ext-logical-zero'
			version:               '1.0'
			caller_attests_review: true
			decode_fn:             ext_decode_cb
		}
	})
	{
		assert false
	} else {
		assert errors.code_of(err) == err_unreviewed_provider
		errors.destroy_error(err)
	}

	// Adapter writing nonzero bits to scratch and returning .uncorrectable must clear dst and zero outcome
	mut st_dirty := ExtProviderState{
		fail_mode: 6
	}
	mut dec := new_decoder(&rep, DecoderConfig{
		kind:             .external_provider
		sector:           .bit_flip_x
		max_iterations:   8
		max_shots:        100
		confidence_level: 0.95
		ci_method:        .wilson
		provider:         DecoderProviderRef{
			self:                  voidptr(&st_dirty)
			name:                  'ext-dirty-unc'
			version:               '1.0'
			caller_attests_review: true
			decode_fn:             ext_decode_cb
		}
	})!
	defer {
		dec.destroy()
	}
	mut err_bs := bitset.new_bit_set(3)!
	defer {
		err_bs.destroy()
	}
	err_bs.set(1)!
	mut syn := rep.compute_syndrome(&err_bs, .bit_flip_x)!
	defer {
		syn.destroy()
	}
	mut dst := bitset.new_bit_set(3)!
	defer {
		dst.destroy()
	}
	dst.set(2)!
	out := dec.decode(&syn, mut dst)!
	assert out.status == .uncorrectable
	assert out.correction_weight == 0
	assert out.logical_flip == false
	assert dst.count() == 0
}

fn test_hardening_external_provider_corrupted_scratch() ! {
	mut rep := new_repetition_code(3)!
	defer {
		rep.destroy()
	}

	// BUG-10a: External provider destroying scratch during smoke-check must fail with err_unreviewed_provider.
	mut st_destroy_smoke := ExtProviderState{
		fail_mode: 8
	}
	if _ := new_decoder(&rep, DecoderConfig{
		kind:             .external_provider
		sector:           .bit_flip_x
		max_iterations:   8
		max_shots:        100
		confidence_level: 0.95
		ci_method:        .wilson
		provider:         DecoderProviderRef{
			self:                  voidptr(&st_destroy_smoke)
			name:                  'ext-destroy-smoke'
			version:               '1.0'
			caller_attests_review: true
			decode_fn:             ext_decode_cb
		}
	})
	{
		assert false
	} else {
		assert errors.code_of(err) == err_unreviewed_provider
		errors.destroy_error(err)
	}

	// BUG-10b: External provider resizing scratch during smoke-check must fail with err_unreviewed_provider.
	mut st_resize_smoke := ExtProviderState{
		fail_mode: 10
	}
	if _ := new_decoder(&rep, DecoderConfig{
		kind:             .external_provider
		sector:           .bit_flip_x
		max_iterations:   8
		max_shots:        100
		confidence_level: 0.95
		ci_method:        .wilson
		provider:         DecoderProviderRef{
			self:                  voidptr(&st_resize_smoke)
			name:                  'ext-resize-smoke'
			version:               '1.0'
			caller_attests_review: true
			decode_fn:             ext_decode_cb
		}
	})
	{
		assert false
	} else {
		assert errors.code_of(err) == err_unreviewed_provider
		errors.destroy_error(err)
	}

	// BUG-10c: External provider destroying scratch during decode must fail with err_provider_failed leaving dst untouched.
	mut st_destroy_dec := ExtProviderState{
		fail_mode: 9
	}
	mut dec := new_decoder(&rep, DecoderConfig{
		kind:             .external_provider
		sector:           .bit_flip_x
		max_iterations:   8
		max_shots:        100
		confidence_level: 0.95
		ci_method:        .wilson
		provider:         DecoderProviderRef{
			self:                  voidptr(&st_destroy_dec)
			name:                  'ext-destroy-dec'
			version:               '1.0'
			caller_attests_review: true
			decode_fn:             ext_decode_cb
		}
	})!
	defer {
		dec.destroy()
	}
	mut err_bs := bitset.new_bit_set(3)!
	defer {
		err_bs.destroy()
	}
	err_bs.set(1)!
	mut syn := rep.compute_syndrome(&err_bs, .bit_flip_x)!
	defer {
		syn.destroy()
	}
	mut dst := bitset.new_bit_set(3)!
	defer {
		dst.destroy()
	}
	dst.set(2)!
	if _ := dec.decode(&syn, mut dst) {
		assert false
	} else {
		assert errors.code_of(err) == err_provider_failed
		errors.destroy_error(err)
	}
	assert dst.count() == 1 && bit_is_set(&dst, 2)

	// Rev L4: External provider resizing scratch during decode must fail with err_provider_failed leaving dst untouched.
	st_destroy_dec.fail_mode = 11
	if _ := dec.decode(&syn, mut dst) {
		assert false
	} else {
		assert errors.code_of(err) == err_provider_failed
		errors.destroy_error(err)
	}
	assert dst.count() == 1 && bit_is_set(&dst, 2)

	// Adv L1: Stateful external provider passing smoke-check then returning logical operator
	// on zero syndrome during decode must fail with err_provider_failed leaving dst untouched.
	mut st_stateful := ExtProviderState{
		fail_mode: 12
	}
	mut dec_sf := new_decoder(&rep, DecoderConfig{
		kind:             .external_provider
		sector:           .bit_flip_x
		max_iterations:   8
		max_shots:        100
		confidence_level: 0.95
		ci_method:        .wilson
		provider:         DecoderProviderRef{
			self:                  voidptr(&st_stateful)
			name:                  'ext-stateful-zero'
			version:               '1.0'
			caller_attests_review: true
			decode_fn:             ext_decode_cb
		}
	})!
	defer {
		dec_sf.destroy()
	}
	mut zero_syn := stabilizer.new_syndrome(2)!
	defer {
		zero_syn.destroy()
	}
	if _ := dec_sf.decode(&zero_syn, mut dst) {
		assert false
	} else {
		assert errors.code_of(err) == err_provider_failed
		errors.destroy_error(err)
	}
	assert dst.count() == 1 && bit_is_set(&dst, 2)
}
