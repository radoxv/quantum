module noise

import base.clock
import base.errors
import kernels
import kernels.stats
import math
import quantum

fn expect_err_code(err IError, expected_code int) {
	code := errors.code_of(err)
	errors.destroy_error(err)
	assert code == expected_code
}

// apply_kraus_prob1 computes P(1) after applying ch to a pure state |0><0| (init_state=0) or |1><1| (init_state=1).
fn apply_kraus_prob1(ch Channel, init_state int) f64 {
	mut p1 := 0.0
	for i in 0 .. ch.kraus_count() {
		k := ch.kraus_at(i) or {
			errors.destroy_error(err)
			return -1.0
		}
		if init_state == 0 {
			p1 += k.k10.norm_sq()
		} else {
			p1 += k.k11.norm_sq()
		}
	}
	return p1
}

fn test_depolarizing_and_pauli_channels() {
	// Total Pauli error probability convention:
	// p = 0.75 => E(|0><0|) = I/2 => P(1|0) = 0.5
	ch75 := depolarizing(0.75) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert ch75.is_valid()
	assert ch75.kind() == .depolarizing
	assert ch75.kraus_count() == 4
	res75 := ch75.verify_cptp(1e-12) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert res75 < 1e-12
	assert math.abs(apply_kraus_prob1(ch75, 0) - 0.5) < 1e-12

	// p = 1.0 => P(1|0) = 2/3
	ch100 := depolarizing(1.0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.abs(apply_kraus_prob1(ch100, 0) - (2.0 / 3.0)) < 1e-12

	// bit_flip, phase_flip, bit_phase_flip, phase_damping, amplitude_damping
	bf := bit_flip(0.2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert bf.kind() == .bit_flip && bf.kraus_count() == 2
	assert math.abs(apply_kraus_prob1(bf, 0) - 0.2) < 1e-12

	pf := phase_flip(0.3) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert pf.kind() == .phase_flip && pf.kraus_count() == 2
	assert math.abs(apply_kraus_prob1(pf, 0)) < 1e-12

	bpf := bit_phase_flip(0.25) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert bpf.kind() == .bit_phase_flip && bpf.kraus_count() == 2
	assert math.abs(apply_kraus_prob1(bpf, 0) - 0.25) < 1e-12

	ad := amplitude_damping(0.5) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert ad.kind() == .amplitude_damping && ad.kraus_count() == 2
	assert math.abs(apply_kraus_prob1(ad, 1) - 0.5) < 1e-12

	pd := phase_damping(0.4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert pd.kind() == .phase_damping && pd.kraus_count() == 2
	assert math.abs(apply_kraus_prob1(pd, 1) - 1.0) < 1e-12

	pc := pauli_channel(0.1, 0.2, 0.3) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert pc.kind() == .pauli_1q && pc.kraus_count() == 4
	_ = pc.verify_cptp(1e-12) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.abs(apply_kraus_prob1(pc, 0) - 0.3) < 1e-12
}

fn test_channel_rejections_and_bounds() {
	if _ := depolarizing(math.nan()) {
		assert false
	} else {
		expect_err_code(err, err_non_finite_param)
	}
	if _ := depolarizing(-0.01) {
		assert false
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}
	if _ := depolarizing(1.01) {
		assert false
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}
	if _ := pauli_channel(0.5, 0.4, 0.3) {
		assert false
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}
	if _ := pauli_channel(-0.1, 0.2, 0.2) {
		assert false
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}

	// Custom Kraus validation: 2*I is non-CPTP
	two_i := KrausOp{
		k00: quantum.Complex{ re: 2.0, im: 0.0 }
		k01: quantum.complex_zero()
		k10: quantum.complex_zero()
		k11: quantum.Complex{ re: 2.0, im: 0.0 }
	}
	mut bad_ops := [two_i]
	defer {
		unsafe { bad_ops.free() }
	}
	if _ := from_kraus_1q(bad_ops, 1e-9) {
		assert false
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}
	if _ := from_kraus_1q(bad_ops, 2.0) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	mut empty_ops := []KrausOp{}
	defer {
		unsafe { empty_ops.free() }
	}
	if _ := from_kraus_1q(empty_ops, 1e-9) {
		assert false
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}

	// Valid custom Kraus: Hadamard
	inv_sq2 := 1.0 / math.sqrt2
	h_op := KrausOp{
		k00: quantum.Complex{ re: inv_sq2, im: 0.0 }
		k01: quantum.Complex{ re: inv_sq2, im: 0.0 }
		k10: quantum.Complex{ re: inv_sq2, im: 0.0 }
		k11: quantum.Complex{ re: -inv_sq2, im: 0.0 }
	}
	mut h_ops := [h_op]
	defer {
		unsafe { h_ops.free() }
	}
	h_ch := from_kraus_1q(h_ops, 1e-12) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert h_ch.kind() == .kraus_1q && h_ch.kraus_count() == 1
	if _ := h_ch.kraus_at(1) {
		assert false
	} else {
		expect_err_code(err, err_out_of_bounds)
	}
	zero_ch := Channel{}
	assert !zero_ch.is_valid()
	if _ := zero_ch.verify_cptp(1e-9) {
		assert false
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}
}

fn check_calibration_fields(cal &Calibration, ts_mid clock.Timestamp, ts_late clock.Timestamp, ts_early clock.Timestamp) ! {
	assert cal.is_valid()
	assert cal.provider_id() == 'prov-a'
	assert cal.max_age_sec() == 3600
	assert cal.t1_ns() == 100.0 && cal.t2_ns() == 150.0
	assert cal.single_qubit_error() == 1e-3
	assert cal.two_qubit_error() == 1e-2
	assert cal.readout_error() == 2e-2
	assert cal.is_fresh_at(ts_mid)!
	assert !cal.is_fresh_at(ts_late)!
	assert !cal.is_fresh_at(ts_early)!
}

fn test_calibration_lifecycle() ! {
	ts0 := clock.new_timestamp(1_700_000_000, 0, 0, .utc_z, 0, .manual)!
	bad_t2 := CalibrationConfig{
		provider_id:        'prov-a'
		calibrated_at:      ts0
		max_age_sec:        3600
		t1_ns:              100.0
		t2_ns:              250.0
		single_qubit_error: 1e-3
		two_qubit_error:    1e-2
		readout_error:      2e-2
	}
	if _ := bad_t2.validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_calibration)
	}

	cfg := CalibrationConfig{
		provider_id:        'prov-a'
		calibrated_at:      ts0
		max_age_sec:        3600
		t1_ns:              100.0
		t2_ns:              150.0
		single_qubit_error: 1e-3
		two_qubit_error:    1e-2
		readout_error:      2e-2
	}
	mut cal := new_calibration(cfg)!
	ts_mid := clock.new_timestamp(1_700_001_800, 0, 0, .utc_z, 0, .manual)!
	ts_late := clock.new_timestamp(1_700_007_200, 0, 0, .utc_z, 0, .manual)!
	ts_early := clock.new_timestamp(1_699_999_999, 0, 0, .utc_z, 0, .manual)!
	check_calibration_fields(&cal, ts_mid, ts_late, ts_early)!

	mut cal_clone := cal.clone()!
	assert cal_clone.provider_id() == 'prov-a'
	cal_clone.destroy()
	cal.destroy()
}

fn check_noise_model_fields(mut nm NoiseModel, cal &Calibration, ts_mid clock.Timestamp) ! {
	assert nm.is_valid()
	assert !nm.has_single_qubit_channel()
	assert !nm.has_calibration()
	ch := depolarizing(0.01)!
	nm.set_single_qubit_channel(ch)!
	nm.set_two_qubit_depolarizing(0.02)!
	nm.set_readout_error(0.03)!
	nm.set_calibration(cal)!
	assert nm.has_single_qubit_channel()
	assert nm.has_calibration()
	assert nm.two_qubit_depolarizing_p() == 0.02
	assert nm.readout_error_p() == 0.03
	assert nm.calibration_is_fresh_at(ts_mid)!
	nm.validate()!
}

fn test_noise_model_lifecycle() ! {
	ts0 := clock.new_timestamp(1_700_000_000, 0, 0, .utc_z, 0, .manual)!
	ts_mid := clock.new_timestamp(1_700_001_800, 0, 0, .utc_z, 0, .manual)!
	cfg := CalibrationConfig{
		provider_id:        'prov-a'
		calibrated_at:      ts0
		max_age_sec:        3600
		t1_ns:              100.0
		t2_ns:              150.0
		single_qubit_error: 1e-3
		two_qubit_error:    1e-2
		readout_error:      2e-2
	}
	mut cal := new_calibration(cfg)!
	mut nm := new_noise_model(1e-9)!
	check_noise_model_fields(mut nm, &cal, ts_mid)!
	cal.destroy()
	nm.destroy()
}

fn test_calibration_and_noise_model_destroy_idempotent() ! {
	ts0 := clock.new_timestamp(1_700_000_000, 0, 0, .utc_z, 0, .manual)!
	cfg := CalibrationConfig{
		provider_id:        'prov-b'
		calibrated_at:      ts0
		max_age_sec:        3600
		t1_ns:              100.0
		t2_ns:              150.0
		single_qubit_error: 1e-3
		two_qubit_error:    1e-2
		readout_error:      2e-2
	}
	mut cal := new_calibration(cfg)!
	mut nm := new_noise_model(1e-9)!
	nm.set_calibration(&cal)!
	cal.destroy()
	cal.destroy()
	assert !cal.is_valid()
	nm.destroy()
	nm.destroy()
	assert !nm.is_valid()
}

fn test_confidence_intervals_and_mitigation() {
	ci := proportion_ci(50, 100, 0.95, .wilson) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert ci.is_valid()
	assert ci.method == .wilson
	assert ci.samples == 100
	assert math.abs(ci.estimate - 0.5) < 1e-12
	assert ci.lower > 0.402 && ci.lower < 0.405
	assert ci.upper > 0.595 && ci.upper < 0.598

	if _ := proportion_ci(101, 100, 0.95, .wilson) {
		assert false
	} else {
		expect_err_code(err, err_invalid_samples)
	}
	if _ := proportion_ci(5, 10, 0.95, .unset) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	mut mom := stats.new_moments(kernels.NanPolicy.reject) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut vals := [1.0, 2.0, 3.0, 4.0]
	defer {
		unsafe { vals.free() }
	}
	for v in vals {
		mom.add(v) or {
			errors.destroy_error(err)
			assert false
			return
		}
	}
	mci := mean_ci(mom, 0.95) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert mci.is_valid()
	assert math.abs(mci.estimate - 2.5) < 1e-12
	assert mci.lower < 2.5 && mci.upper > 2.5

	// Asymmetric readout mitigation
	ro := mitigate_readout_1q(0.53, 0.05, 0.15, 0.02, 1e-6) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert ro.is_valid() && ro.kind == .readout_confusion_2x2
	assert math.abs(ro.mitigated_estimate - 0.6) < 1e-12
	assert math.abs(ro.condition_factor - 1.25) < 1e-12
	assert math.abs(ro.uncertainty_half_width - 0.025) < 1e-12

	if _ := mitigate_readout_1q(0.5, 0.5, 0.5, 0.01, 1e-6) {
		assert false
	} else {
		expect_err_code(err, err_singular_mitigation)
	}

	// Linear ZNE
	zne := extrapolate_zne_linear(1.0, 0.80, 0.01, 3.0, 0.40, 0.01) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert zne.is_valid() && zne.kind == .zero_noise_linear
	assert math.abs(zne.mitigated_estimate - 1.0) < 1e-12
	assert math.abs(zne.condition_factor - 2.0) < 1e-12
	expected_hw := math.hypot(1.5 * 0.01, -0.5 * 0.01)
	assert math.abs(zne.uncertainty_half_width - expected_hw) < 1e-12

	if _ := extrapolate_zne_linear(2.0, 0.5, 0.01, 2.0, 0.4, 0.01) {
		assert false
	} else {
		expect_err_code(err, err_singular_mitigation)
	}

	// Extreme confidence_level near 1.0 must fail closed instead of producing Inf/NaN
	extreme_conf := 1.0 - 1e-17
	if _ := proportion_ci(5, 10, extreme_conf, .wilson) {
		assert false
	} else {
		expect_err_code(err, err_invalid_samples)
	}
	if _ := mean_ci(mom, extreme_conf) {
		assert false
	} else {
		expect_err_code(err, err_invalid_samples)
	}

	bad_ci := ConfidenceInterval{
		ready:            true
		method:           .wilson
		confidence_level: 0.95
		samples:          10
		estimate:         0.5
		lower:            0.6
		upper:            0.4
	}
	assert !bad_ci.is_valid()
	nan_ci := ConfidenceInterval{
		ready:            true
		method:           .wilson
		confidence_level: 0.95
		samples:          10
		estimate:         math.nan()
		lower:            0.2
		upper:            0.8
	}
	assert !nan_ci.is_valid()
}
