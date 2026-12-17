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

fn test_hardening_cptp_frobenius_no_squaring_underflow() {
	// BUG-7: Off-diagonal violation 1e-170 has true Frobenius norm sqrt(2)*1e-170 >> tol=1e-200,
	// but squaring (1e-170)^2 underflows to 0.0 unless computed via hypot.
	bad_k := KrausOp{
		k00: quantum.complex_one()
		k01: quantum.Complex{
			re: 1e-170
			im: 0.0
		}
		k10: quantum.complex_zero()
		k11: quantum.complex_one()
	}
	mut ops := [bad_k]
	defer {
		unsafe { ops.free() }
	}
	if _ := from_kraus_1q(ops, 1e-200) {
		assert false, 'non-CPTP channel with 1e-170 violation must fail tol=1e-200'
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}

	// Adv H2: K0 = I, K1 = 1e-10*I has true residual sqrt(2)*1e-20 >> tol=1e-30;
	// compensated accumulation prevents 1.0 + 1e-20 from rounding away the violation in either order.
	k_id := kraus_identity(1.0)
	k_eps := kraus_identity(1e-10)
	mut ops_fwd := [k_id, k_eps]
	defer {
		unsafe { ops_fwd.free() }
	}
	if _ := from_kraus_1q(ops_fwd, 1e-30) {
		assert false, 'non-CPTP [I, 1e-10*I] must fail tol=1e-30'
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}
	mut ops_rev := [k_eps, k_id]
	defer {
		unsafe { ops_rev.free() }
	}
	if _ := from_kraus_1q(ops_rev, 1e-30) {
		assert false, 'non-CPTP [1e-10*I, I] must fail tol=1e-30'
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}

	// Adv Round-2 H1: Exact Shewchuk expansion rejects order-independently across all 6 permutations.
	// z = 2^-53, a = 1 - z, b = 2^-26 * a => exact residual sqrt(2) * 2^-158 ~= 3.87e-48 >> tol=1e-50.
	z := math.ldexp(1.0, -53)
	a := 1.0 - z
	b := math.ldexp(a, -26)
	k_zb := KrausOp{
		k00: quantum.Complex{ re: z, im: b }
		k01: quantum.complex_zero()
		k10: quantum.complex_zero()
		k11: quantum.Complex{ re: z, im: b }
	}
	k_zz := KrausOp{
		k00: quantum.Complex{ re: z, im: z }
		k01: quantum.complex_zero()
		k10: quantum.complex_zero()
		k11: quantum.Complex{ re: z, im: z }
	}
	k_a := kraus_identity(a)
	perms := [
		[0, 1, 2],
		[0, 2, 1],
		[1, 0, 2],
		[1, 2, 0],
		[2, 0, 1],
		[2, 1, 0],
	]
	defer {
		for i in 0 .. perms.len {
			unsafe { perms[i].free() }
		}
		unsafe { perms.free() }
	}
	base_k := [k_zb, k_zz, k_a]
	defer {
		unsafe { base_k.free() }
	}
	mut perm_ops := []KrausOp{len: 3}
	defer {
		unsafe { perm_ops.free() }
	}
	for p in perms {
		perm_ops[0] = base_k[p[0]]
		perm_ops[1] = base_k[p[1]]
		perm_ops[2] = base_k[p[2]]
		if _ := from_kraus_1q(perm_ops, 1e-50) {
			assert false, 'non-CPTP 3-Kraus permutation must fail tol=1e-50'
		} else {
			expect_err_code(err, err_non_cptp_channel)
		}
	}

	// Adv Round-3 H1: Underflowing individual products a = 2^-538 (a^2 = 2^-1076 -> 0 in f64)
	// still sum to exact residual sqrt(9/2) * 2^-1074 > tol = 2^-1074.
	a_tiny := math.ldexp(1.0, -538)
	tol_min := math.ldexp(1.0, -1074)
	k_tiny := KrausOp{
		k00: quantum.Complex{ re: a_tiny, im: a_tiny }
		k01: quantum.complex_zero()
		k10: quantum.complex_zero()
		k11: quantum.Complex{ re: a_tiny, im: a_tiny }
	}
	mut ops_tiny := [k_id, k_tiny, k_tiny, k_tiny]
	defer {
		unsafe { ops_tiny.free() }
	}
	if _ := from_kraus_1q(ops_tiny, tol_min) {
		assert false, 'underflowing Kraus products summing above tol=2^-1074 must fail'
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}

	// Rev Round-3 L3: Huge Kraus entries (> 1e150) fail closed with err_non_cptp_channel.
	mut ops_huge := [kraus_identity(1e200)]
	defer {
		unsafe { ops_huge.free() }
	}
	if _ := from_kraus_1q(ops_huge, 1e-6) {
		assert false, 'huge Kraus operator must fail CPTP'
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}

	// Adv Round-4 H1: Cross-scale cancellation across 4 Kraus operators K_j = [[0.5, b_j], [0, 0.5]]
	// with b = [2^-901, -2^-902, -2^-902, 2^-1030]: off-diagonal cancels to 0.5*2^-1030 = 2^-1031 >> tol = 2^-1060.
	b0 := math.ldexp(1.0, -901)
	b1 := -math.ldexp(1.0, -902)
	b3 := math.ldexp(1.0, -1030)
	half := quantum.Complex{
		re: 0.5
		im: 0.0
	}
	mut ops_cross := [
		KrausOp{
			k00: half
			k01: quantum.Complex{ re: b0, im: 0.0 }
			k10: quantum.complex_zero()
			k11: half
		},
		KrausOp{
			k00: half
			k01: quantum.Complex{ re: b1, im: 0.0 }
			k10: quantum.complex_zero()
			k11: half
		},
		KrausOp{
			k00: half
			k01: quantum.Complex{ re: b1, im: 0.0 }
			k10: quantum.complex_zero()
			k11: half
		},
		KrausOp{
			k00: half
			k01: quantum.Complex{ re: b3, im: 0.0 }
			k10: quantum.complex_zero()
			k11: half
		},
	]
	defer {
		unsafe { ops_cross.free() }
	}
	if _ := from_kraus_1q(ops_cross, math.ldexp(1.0, -1060)) {
		assert false, 'cross-scale cancellation residual 2^-1031 must fail tol=2^-1060'
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}

	// Rev Round-4 L1: Tight same-exponent boundary pair around residual sqrt(2)*2^-20.
	k_b := kraus_identity(math.ldexp(1.0, -10))
	mut ops_bnd := [k_id, k_b]
	defer {
		unsafe { ops_bnd.free() }
	}
	if _ := from_kraus_1q(ops_bnd, 1.2 * math.ldexp(1.0, -20)) {
		assert false, 'residual sqrt(2)*2^-20 must fail tol=1.2*2^-20'
	} else {
		expect_err_code(err, err_non_cptp_channel)
	}
	ch_bnd := from_kraus_1q(ops_bnd, 1.5 * math.ldexp(1.0, -20)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert ch_bnd.is_valid()
}
