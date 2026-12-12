module main

import base.clock as bclock
import base.errors
import collections.bitset
import drift_v
import observe
import quantum.qec
import quantum.stabilizer
import x.json2

struct DriftProviderState {
mut:
	calls       int
	inject_fail bool
	target_q    int
}

fn drift_ext_decode_cb(self voidptr, spec &qec.CodeSpec, sector qec.ErrorSector, syndrome &stabilizer.Syndrome, mut scratch bitset.BitSet) !qec.DecodeReply {
	_ = spec
	_ = sector
	mut st := unsafe { &DriftProviderState(self) }
	st.calls++
	if st.inject_fail && syndrome.weight() > 0 {
		scratch.set(0)!
		return error('injected provider failure')
	}
	if syndrome.weight() == 0 {
		return qec.DecodeReply{
			status:     .converged
			iterations: 0
		}
	}
	scratch.set(st.target_q)!
	return qec.DecodeReply{
		status:     .converged
		iterations: 1
	}
}

fn independent_steane_residual_parity(err_bs &bitset.BitSet, corr &bitset.BitSet) !bool {
	mut parity := false
	for i in 0 .. 7 {
		e_bit := err_bs.test(i)!
		c_bit := corr.test(i)!
		if e_bit != c_bit {
			parity = !parity
		}
	}
	return parity
}

fn check_steane_literal_syndrome(q int, syn &stabilizer.Syndrome) !bool {
	b0 := syn.is_triggered(0)!
	b1 := syn.is_triggered(1)!
	b2 := syn.is_triggered(2)!
	if q == 0 {
		return b0 && !b1 && !b2
	}
	if q == 2 {
		return b0 && b1 && !b2
	}
	if q == 6 {
		return b0 && b1 && b2
	}
	return true
}

fn run_qec_case(mut ctx drift_v.DriftContext, case_id string) ! {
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
		'qec_repetition_d3_single' {
			q := int(ctx.when_int(case_id, 'int_input')!)
			mut spec := qec.new_repetition_code(3)!
			defer {
				spec.destroy()
			}
			mut dec := qec.new_decoder(&spec, qec.DecoderConfig{
				kind:             .repetition_min_weight
				sector:           .bit_flip_x
				max_iterations:   4
				max_shots:        64
				confidence_level: 0.95
				ci_method:        .wilson
			})!
			defer {
				dec.destroy()
			}
			mut err_bs := bitset.new_bit_set(3)!
			defer {
				err_bs.destroy()
			}
			err_bs.set(q)!
			mut syn := spec.compute_syndrome(&err_bs, .bit_flip_x)!
			defer {
				syn.destroy()
			}
			mut corr := bitset.new_bit_set(3)!
			defer {
				corr.destroy()
			}
			out := dec.decode(&syn, mut corr)!
			status = '${out.status}'
			int_out = i64(out.correction_weight)
			ref_flip := spec.logical_parity(&err_bs, .bit_flip_x)!
			bool_out = corr.equals(&err_bs) && (out.logical_flip == ref_flip)
			bool_sec = qec.is_safety_certified()
		}
		'qec_repetition_d5_weight2' {
			mut spec := qec.new_repetition_code(5)!
			defer {
				spec.destroy()
			}
			mut dec := qec.new_decoder(&spec, qec.DecoderConfig{
				kind:             .repetition_min_weight
				sector:           .bit_flip_x
				max_iterations:   4
				max_shots:        64
				confidence_level: 0.95
				ci_method:        .wilson
			})!
			defer {
				dec.destroy()
			}
			mut err_bs := bitset.new_bit_set(5)!
			defer {
				err_bs.destroy()
			}
			err_bs.set(1)!
			err_bs.set(3)!
			mut syn := spec.compute_syndrome(&err_bs, .bit_flip_x)!
			defer {
				syn.destroy()
			}
			mut corr := bitset.new_bit_set(5)!
			defer {
				corr.destroy()
			}
			out := dec.decode(&syn, mut corr)!
			status = '${out.status}'
			int_out = i64(out.correction_weight)
			ref_flip := spec.logical_parity(&err_bs, .bit_flip_x)!
			bool_out = corr.equals(&err_bs) && (out.logical_flip == ref_flip)
		}
		'qec_steane_all_21_pauli' {
			mut steane := qec.new_steane_code()!
			defer {
				steane.destroy()
			}
			mut dec_x := qec.new_decoder(&steane, qec.DecoderConfig{
				kind:             .steane_lookup
				sector:           .bit_flip_x
				max_iterations:   4
				max_shots:        64
				confidence_level: 0.95
				ci_method:        .wilson
			})!
			defer {
				dec_x.destroy()
			}
			mut dec_z := qec.new_decoder(&steane, qec.DecoderConfig{
				kind:             .steane_lookup
				sector:           .phase_flip_z
				max_iterations:   4
				max_shots:        64
				confidence_level: 0.95
				ci_method:        .wilson
			})!
			defer {
				dec_z.destroy()
			}
			mut err_bs := bitset.new_bit_set(7)!
			defer {
				err_bs.destroy()
			}
			mut corr_x := bitset.new_bit_set(7)!
			defer {
				corr_x.destroy()
			}
			mut corr_z := bitset.new_bit_set(7)!
			defer {
				corr_z.destroy()
			}
			mut count := i64(0)
			mut all_zero_res := true
			for q in 0 .. 7 {
				err_bs.clear()
				err_bs.set(q)!
				// X
				mut sx := steane.compute_syndrome(&err_bs, .bit_flip_x)!
				syn_x_ok := check_steane_literal_syndrome(q, &sx)!
				ox := dec_x.decode(&sx, mut corr_x)!
				sx.destroy()
				if !syn_x_ok || ox.status != .converged || !corr_x.equals(&err_bs)
					|| independent_steane_residual_parity(&err_bs, &corr_x)! {
					all_zero_res = false
				}
				count++
				// Z
				mut sz := steane.compute_syndrome(&err_bs, .phase_flip_z)!
				syn_z_ok := check_steane_literal_syndrome(q, &sz)!
				oz := dec_z.decode(&sz, mut corr_z)!
				sz.destroy()
				if !syn_z_ok || oz.status != .converged || !corr_z.equals(&err_bs)
					|| independent_steane_residual_parity(&err_bs, &corr_z)! {
					all_zero_res = false
				}
				count++
				// Y = X + Z
				mut syx := steane.compute_syndrome(&err_bs, .bit_flip_x)!
				mut syz := steane.compute_syndrome(&err_bs, .phase_flip_z)!
				oyx := dec_x.decode(&syx, mut corr_x)!
				oyz := dec_z.decode(&syz, mut corr_z)!
				syx.destroy()
				syz.destroy()
				if oyx.status != .converged || oyz.status != .converged
					|| !corr_x.equals(&err_bs) || !corr_z.equals(&err_bs)
					|| independent_steane_residual_parity(&err_bs, &corr_x)!
					|| independent_steane_residual_parity(&err_bs, &corr_z)! {
					all_zero_res = false
				}
				count++
			}
			int_out = count
			bool_out = all_zero_res
		}
		'qec_unsupported_sector' {
			mut spec := qec.new_repetition_code(3)!
			defer {
				spec.destroy()
			}
			if _ := qec.new_decoder(&spec, qec.DecoderConfig{
				kind:             .repetition_min_weight
				sector:           .phase_flip_z
				max_iterations:   4
				max_shots:        64
				confidence_level: 0.95
				ci_method:        .wilson
			})
			{
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'qec_even_distance_rejected' {
			d := int(ctx.when_int(case_id, 'int_input')!)
			if mut spec := qec.new_repetition_code(d) {
				spec.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'qec_unreviewed_provider_rejected' {
			mut spec := qec.new_repetition_code(3)!
			defer {
				spec.destroy()
			}
			mut st := DriftProviderState{
				target_q: 1
			}
			if mut dec := qec.new_decoder(&spec, qec.DecoderConfig{
				kind:             .external_provider
				sector:           .bit_flip_x
				max_iterations:   4
				max_shots:        64
				confidence_level: 0.95
				ci_method:        .wilson
				provider:         qec.DecoderProviderRef{
					self:                  voidptr(&st)
					name:                  'drift-ext'
					version:               '1.0'
					caller_attests_review: false
					decode_fn:             drift_ext_decode_cb
				}
			})
			{
				dec.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'qec_reviewed_provider_ok' {
			mut spec := qec.new_repetition_code(3)!
			defer {
				spec.destroy()
			}
			mut st := DriftProviderState{
				target_q: 1
			}
			mut dec := qec.new_decoder(&spec, qec.DecoderConfig{
				kind:             .external_provider
				sector:           .bit_flip_x
				max_iterations:   4
				max_shots:        64
				confidence_level: 0.95
				ci_method:        .wilson
				provider:         qec.DecoderProviderRef{
					self:                  voidptr(&st)
					name:                  'drift-ext'
					version:               '1.0'
					caller_attests_review: true
					decode_fn:             drift_ext_decode_cb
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
			mut syn := spec.compute_syndrome(&err_bs, .bit_flip_x)!
			defer {
				syn.destroy()
			}
			mut corr := bitset.new_bit_set(3)!
			defer {
				corr.destroy()
			}
			out := dec.decode(&syn, mut corr)!
			status = '${out.status}'
			int_out = i64(st.calls)
			bool_out = corr.equals(&err_bs) && out.logical_flip == true
		}
		'qec_provider_error_dst_atomic' {
			mut spec := qec.new_repetition_code(3)!
			defer {
				spec.destroy()
			}
			mut st := DriftProviderState{
				inject_fail: true
				target_q:    1
			}
			mut dec := qec.new_decoder(&spec, qec.DecoderConfig{
				kind:             .external_provider
				sector:           .bit_flip_x
				max_iterations:   4
				max_shots:        64
				confidence_level: 0.95
				ci_method:        .wilson
				provider:         qec.DecoderProviderRef{
					self:                  voidptr(&st)
					name:                  'drift-ext-fail'
					version:               '1.0'
					caller_attests_review: true
					decode_fn:             drift_ext_decode_cb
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
			mut syn := spec.compute_syndrome(&err_bs, .bit_flip_x)!
			defer {
				syn.destroy()
			}
			mut dst := bitset.new_bit_set(3)!
			defer {
				dst.destroy()
			}
			dst.set(2)!
			if _ := dec.decode(&syn, mut dst) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			bool_out = dst.count() == 1 && dst.test(2)!
		}
		'qec_incompatible_decoder' {
			mut spec := qec.new_repetition_code(3)!
			defer {
				spec.destroy()
			}
			if mut dec := qec.new_decoder(&spec, qec.DecoderConfig{
				kind:             .steane_lookup
				sector:           .bit_flip_x
				max_iterations:   4
				max_shots:        64
				confidence_level: 0.95
				ci_method:        .wilson
			})
			{
				dec.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'qec_syndrome_dim_mismatch' {
			mut spec := qec.new_repetition_code(3)!
			defer {
				spec.destroy()
			}
			mut dec := qec.new_decoder(&spec, qec.DecoderConfig{
				kind:             .repetition_min_weight
				sector:           .bit_flip_x
				max_iterations:   4
				max_shots:        64
				confidence_level: 0.95
				ci_method:        .wilson
			})!
			defer {
				dec.destroy()
			}
			mut bad_syn := stabilizer.new_syndrome(3)!
			defer {
				bad_syn.destroy()
			}
			mut dst := bitset.new_bit_set(3)!
			defer {
				dst.destroy()
			}
			dst.set(0)!
			if _ := dec.decode(&bad_syn, mut dst) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			bool_out = dst.count() == 1 && dst.test(0)!
		}
		'qec_evaluate_metrics' {
			n_shots := int(ctx.when_int(case_id, 'int_input')!)
			mut spec := qec.new_repetition_code(3)!
			defer {
				spec.destroy()
			}
			mut dec := qec.new_decoder(&spec, qec.DecoderConfig{
				kind:             .repetition_min_weight
				sector:           .bit_flip_x
				max_iterations:   4
				max_shots:        100
				confidence_level: 0.95
				ci_method:        .wilson
			})!
			defer {
				dec.destroy()
			}
			mut syns := []stabilizer.Syndrome{cap: n_shots}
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
			mut refs := []bool{len: n_shots, init: false}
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
			err_bs.set(1)!
			for i in 0 .. n_shots {
				s := spec.compute_syndrome(&err_bs, .bit_flip_x)!
				syns << s
				refs[i] = if i < 2 { false } else { true }
			}
			mut mc := bclock.new_manual_clock(bclock.now_utc(), 1000)!
			defer {
				mc.destroy()
			}
			clk := observe.manual_clock_ref(mc)!
			res := dec.evaluate(syns, refs, clk)!
			int_out = i64(res.total_shots)
			int_sec = i64(res.logical_errors)
			float_out = res.rate
			bool_out = res.is_valid() && !res.timing_available && res.mean_latency_ns == 0.0
				&& res.throughput_shots_per_sec == 0.0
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
			if status != '' {
				status.free()
			}
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, observed_writes)
	}
}

fn test_quantum_qec_contract() ! {
	cases := [
		'repetition-d3-corrects-single-bit-flip',
		'repetition-d5-corrects-weight2-error',
		'steane-713-css-corrects-all-21-single-pauli-errors',
		'unsupported-sector-rejected',
		'even-repetition-distance-rejected',
		'unreviewed-external-decoder-rejected',
		'reviewed-external-decoder-verified-and-invoked',
		'external-decoder-write-then-error-leaves-dst-atomic',
		'incompatible-decoder-for-code-rejected',
		'syndrome-dimension-mismatch-atomic',
		'evaluate-reports-exact-logical-error-rate-ci-and-timing',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'quantum-qec'
		test:     'tools.drift.tests.quantum_qec_drift_test#test_quantum_qec_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_qec_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
