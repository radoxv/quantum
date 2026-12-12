module main

import base.clock
import base.errors
import drift_v
import math
import quantum
import quantum.noise
import x.json2

fn independent_cptp_residual(ch noise.Channel) !f64 {
	n := ch.kraus_count()
	mut s00 := 0.0
	mut s11 := 0.0
	mut s01 := quantum.complex_zero()
	mut s10 := quantum.complex_zero()
	for i in 0 .. n {
		k := ch.kraus_at(i)!
		s00 += k.k00.norm_sq() + k.k10.norm_sq()
		s11 += k.k01.norm_sq() + k.k11.norm_sq()
		t01 := k.k00.conj().mul(k.k01).add(k.k10.conj().mul(k.k11))
		t10 := k.k01.conj().mul(k.k00).add(k.k11.conj().mul(k.k10))
		s01 = s01.add(t01)
		s10 = s10.add(t10)
	}
	d00 := s00 - 1.0
	d11 := s11 - 1.0
	return math.sqrt(d00 * d00 + d11 * d11 + s01.norm_sq() + s10.norm_sq())
}

fn run_noise_case(mut ctx drift_v.DriftContext, case_id string) ! {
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
		'noise_standard_channels_cptp' {
			dep := noise.depolarizing(0.75)!
			ad := noise.amplitude_damping(0.5)!
			int_out = i64(dep.kraus_count())
			int_sec = i64(ad.kraus_count())
			dep_k0 := dep.kraus_at(0)!
			// amplitude_damping(0.5) on |1><1| gives P(0) = |K1_{01}|^2 = 0.5
			ad_k1 := ad.kraus_at(1)!
			p0_ad := ad_k1.k01.norm_sq()
			float_out = math.round(p0_ad * 1e12) / 1e12
			res_dep := independent_cptp_residual(dep)!
			res_ad := independent_cptp_residual(ad)!
			bool_out = res_dep < 1e-12 && res_ad < 1e-12 && dep_k0.k00.re == 0.5
				&& math.abs(p0_ad - 0.5) < 1e-12
		}
		'noise_non_cptp_kraus' {
			two_i := noise.KrausOp{
				k00: quantum.Complex{ re: 2.0, im: 0.0 }
				k01: quantum.complex_zero()
				k10: quantum.complex_zero()
				k11: quantum.Complex{ re: 2.0, im: 0.0 }
			}
			mut ops := [two_i]
			defer {
				unsafe { ops.free() }
			}
			if _ := noise.from_kraus_1q(ops, 1e-9) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'noise_oversized_tol_rejected' {
			tol := ctx.when_any(case_id, 'float_input')!.f64()
			one_i := noise.KrausOp{
				k00: quantum.complex_one()
				k01: quantum.complex_zero()
				k10: quantum.complex_zero()
				k11: quantum.complex_one()
			}
			mut ops := [one_i]
			defer {
				unsafe { ops.free() }
			}
			if _ := noise.from_kraus_1q(ops, tol) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'noise_pauli_sum_invalid' {
			if _ := noise.pauli_channel(0.4, 0.4, 0.4) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'noise_nan_param' {
			if _ := noise.depolarizing(math.nan()) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'noise_calibration_t2_violation' {
			ts := clock.new_timestamp(1_700_000_000, 0, 0, .utc_z, 0, .manual)!
			cfg := noise.CalibrationConfig{
				provider_id:        'prov-drift'
				calibrated_at:      ts
				max_age_sec:        3600
				t1_ns:              100.0
				t2_ns:              250.0
				single_qubit_error: 1e-3
				two_qubit_error:    1e-2
				readout_error:      2e-2
			}
			if _ := noise.new_calibration(cfg) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'noise_calibration_freshness' {
			ts := clock.new_timestamp(1_700_000_000, 0, 0, .utc_z, 0, .manual)!
			cfg := noise.CalibrationConfig{
				provider_id:        'prov-drift'
				calibrated_at:      ts
				max_age_sec:        3600
				t1_ns:              100.0
				t2_ns:              150.0
				single_qubit_error: 1e-3
				two_qubit_error:    1e-2
				readout_error:      2e-2
			}
			mut cal := noise.new_calibration(cfg)!
			defer {
				cal.destroy()
			}
			ts_mid := clock.new_timestamp(1_700_001_800, 0, 0, .utc_z, 0, .manual)!
			ts_late := clock.new_timestamp(1_700_007_200, 0, 0, .utc_z, 0, .manual)!
			bool_out = cal.is_fresh_at(ts_mid)!
			bool_sec = cal.is_fresh_at(ts_late)!
		}
		'noise_wilson_ci' {
			succ := u64(ctx.when_int(case_id, 'int_input')!)
			trials := u64(ctx.when_int(case_id, 'int_arg')!)
			ci := noise.proportion_ci(succ, trials, 0.95, .wilson)!
			float_out = ci.estimate
			bool_out = ci.lower >= 0.4036 && ci.lower <= 0.4041 && ci.upper >= 0.5959
				&& ci.upper <= 0.5964
		}
		'noise_invalid_samples' {
			succ := u64(ctx.when_int(case_id, 'int_input')!)
			trials := u64(ctx.when_int(case_id, 'int_arg')!)
			if _ := noise.proportion_ci(succ, trials, 0.95, .wilson) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'noise_readout_inverse_and_singular' {
			res := noise.mitigate_readout_1q(0.53, 0.05, 0.15, 0.02, 1e-6)!
			float_out = math.round(res.mitigated_estimate * 1e12) / 1e12
			bool_out = math.abs(res.mitigated_estimate - 0.6) < 1e-12
				&& math.abs(res.condition_factor - 1.25) < 1e-12
			if _ := noise.mitigate_readout_1q(0.5, 0.5, 0.5, 0.01, 1e-6) {
				bool_sec = false
			} else {
				bool_sec = errors.code_of(err) == noise.err_singular_mitigation
				errors.destroy_error(err)
			}
		}
		'noise_zne_linear' {
			res := noise.extrapolate_zne_linear(1.0, 0.80, 0.01, 3.0, 0.40, 0.01)!
			float_out = math.round(res.mitigated_estimate * 1e12) / 1e12
			expected_hw := math.hypot(1.5 * 0.01, -0.5 * 0.01)
			bool_out = math.abs(res.mitigated_estimate - 1.0) < 1e-12
				&& math.abs(res.uncertainty_half_width - expected_hw) < 1e-12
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
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, observed_writes)
	}
}

fn test_quantum_noise_contract() ! {
	cases := [
		'depolarizing-and-amplitude-damping-cptp-and-action',
		'non-cptp-kraus-rejected',
		'oversized-cptp-tolerance-rejected',
		'pauli-probability-sum-gt-1-rejected',
		'non-finite-channel-param-rejected',
		'calibration-t2-gt-2t1-rejected',
		'calibration-freshness-window',
		'wilson-proportion-ci-exact-bounds',
		'invalid-sample-count-rejected',
		'readout-mitigation-asymmetric-inverse-and-singular',
		'zne-linear-extrapolation-recovers-zero-noise',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'quantum-noise'
		test:     'tools.drift.tests.quantum_noise_drift_test#test_quantum_noise_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_noise_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
