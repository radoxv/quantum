// Module noise implements the V6 `quantum.noise` surface: CPTP 1-qubit quantum
// channels with Frobenius completeness validation, coherence-checked hardware
// calibration metadata, composable NoiseModel, statistical confidence intervals,
// and readout / zero-noise extrapolation mitigation.
module noise

import base.clock
import base.errors
import kernels.stats
import quantum

// Local stable error codes for quantum.noise (210600..210699).
pub const err_invalid_config = 210601
pub const err_uninitialized = 210602
pub const err_non_cptp_channel = 210603
pub const err_invalid_calibration = 210604
pub const err_non_finite_param = 210605
pub const err_invalid_samples = 210606
pub const err_singular_mitigation = 210607
pub const err_out_of_bounds = 210608

// max_cptp_tolerance caps the Frobenius completeness tolerance accepted by from_kraus_1q/verify_cptp.
pub const max_cptp_tolerance = 1e-3

// ChannelKind identifies a 1-qubit CPTP quantum noise channel. Zero value .unset fails closed.
pub enum ChannelKind {
	unset
	depolarizing
	bit_flip
	phase_flip
	bit_phase_flip
	amplitude_damping
	phase_damping
	pauli_1q
	kraus_1q
}

// CiMethod selects the binomial confidence interval construction method. Zero value .unset fails closed.
pub enum CiMethod {
	unset
	wilson
	normal_wald
	clopper_pearson_approx
}

// MitigationKind identifies an error-mitigation method. Zero value .unset fails closed.
pub enum MitigationKind {
	unset
	none
	readout_confusion_2x2
	zero_noise_linear
}

// KrausOp represents one 2x2 complex Kraus operator for a 1-qubit channel.
// Pure value type with zero heap allocations.
pub struct KrausOp {
pub:
	k00 quantum.Complex
	k01 quantum.Complex
	k10 quantum.Complex
	k11 quantum.Complex
}

// is_finite reports whether all four matrix entries are finite complex numbers.
pub fn (k KrausOp) is_finite() bool {
	return k.k00.is_finite() && k.k01.is_finite() && k.k10.is_finite() && k.k11.is_finite()
}

// Channel represents a validated 1-qubit CPTP channel with up to 4 inline Kraus operators.
// Pure value type with zero heap allocations (no fixed arrays to avoid V 0.5.3 memdup).
pub struct Channel {
	ch_kind   ChannelKind
	kraus_len int
	k0        KrausOp
	k1        KrausOp
	k2        KrausOp
	k3        KrausOp
	ready     bool
}

// depolarizing constructs a 1-qubit symmetric depolarizing channel under the total
// Pauli error probability convention: E(rho) = (1 - p)*rho + (p/3)*(X*rho*X + Y*rho*Y + Z*rho*Z)
// for p in [0, 1] (p = 0.75 yields the maximally mixed state I/2; p = 1 gives P(1|0) = 2/3).
pub fn depolarizing(p f64) !Channel {
	_ = p
	return errors.new_literal(err_non_cptp_channel, .unsupported, 'not implemented')
}

// bit_flip constructs a 1-qubit Pauli-X bit-flip channel with probability p in [0, 1].
pub fn bit_flip(p f64) !Channel {
	_ = p
	return errors.new_literal(err_non_cptp_channel, .unsupported, 'not implemented')
}

// phase_flip constructs a 1-qubit Pauli-Z phase-flip channel with probability p in [0, 1].
pub fn phase_flip(p f64) !Channel {
	_ = p
	return errors.new_literal(err_non_cptp_channel, .unsupported, 'not implemented')
}

// bit_phase_flip constructs a 1-qubit Pauli-Y error channel with probability p in [0, 1].
pub fn bit_phase_flip(p f64) !Channel {
	_ = p
	return errors.new_literal(err_non_cptp_channel, .unsupported, 'not implemented')
}

// amplitude_damping constructs a 1-qubit T1 relaxation channel with damping gamma in [0, 1].
pub fn amplitude_damping(gamma f64) !Channel {
	_ = gamma
	return errors.new_literal(err_non_cptp_channel, .unsupported, 'not implemented')
}

// phase_damping constructs a 1-qubit pure dephasing channel with parameter lam in [0, 1].
pub fn phase_damping(lam f64) !Channel {
	_ = lam
	return errors.new_literal(err_non_cptp_channel, .unsupported, 'not implemented')
}

// pauli_channel constructs a general 1-qubit Pauli channel with px, py, pz >= 0 and px+py+pz <= 1.
pub fn pauli_channel(px f64, py f64, pz f64) !Channel {
	_ = px
	_ = py
	_ = pz
	return errors.new_literal(err_non_cptp_channel, .unsupported, 'not implemented')
}

// from_kraus_1q constructs a custom 1-qubit channel from 1..4 Kraus operators after
// verifying trace-preserving completeness ||sum_k K_k^dag K_k - I||_F <= tol.
pub fn from_kraus_1q(ops []KrausOp, tol f64) !Channel {
	_ = ops
	_ = tol
	return errors.new_literal(err_non_cptp_channel, .unsupported, 'not implemented')
}

// is_valid reports whether ch is a validated CPTP channel.
pub fn (ch Channel) is_valid() bool {
	return ch.ready && ch.ch_kind != .unset && ch.kraus_len >= 1 && ch.kraus_len <= 4
}

// kind returns the ChannelKind of ch.
pub fn (ch Channel) kind() ChannelKind {
	return ch.ch_kind
}

// kraus_count returns the number of Kraus operators in ch (1..4).
pub fn (ch Channel) kraus_count() int {
	return ch.kraus_len
}

// kraus_at returns the KrausOp at 0 <= index < kraus_count().
pub fn (ch Channel) kraus_at(index int) !KrausOp {
	_ = ch
	_ = index
	return errors.new_literal(err_out_of_bounds, .unsupported, 'not implemented')
}

// verify_cptp computes ||sum_k K_k^dag K_k - I||_F and fails closed if > tol.
pub fn (ch Channel) verify_cptp(tol f64) !f64 {
	_ = ch
	_ = tol
	return errors.new_literal(err_non_cptp_channel, .unsupported, 'not implemented')
}

// CalibrationConfig supplies explicit parameters for constructing a Calibration record.
// Zero value fails validate() closed.
pub struct CalibrationConfig {
pub:
	provider_id        string
	calibrated_at      clock.Timestamp
	max_age_sec        i64
	t1_ns              f64
	t2_ns              f64
	single_qubit_error f64
	two_qubit_error    f64
	readout_error      f64
}

// validate verifies non-empty provider_id, valid timestamp, positive T1/T2 with T2 <= 2*T1,
// positive max_age_sec, and error rates in [0, 1].
pub fn (c CalibrationConfig) validate() ! {
	_ = c
	return errors.new_literal(err_invalid_calibration, .unsupported, 'not implemented')
}

// Calibration holds owned, validated hardware/model calibration metadata.
// Single owner; call destroy() idempotently under -gc none.
pub struct Calibration {
	initialized bool
mut:
	prov_id   string
	cal_ts    clock.Timestamp
	max_age_s i64
	t1        f64
	t2        f64
	err_1q    f64
	err_2q    f64
	err_ro    f64
}

// new_calibration validates cfg and clones provider_id into an owned Calibration.
pub fn new_calibration(cfg CalibrationConfig) !Calibration {
	_ = cfg
	return errors.new_literal(err_invalid_calibration, .unsupported, 'not implemented')
}

// is_valid reports whether c is initialized and not destroyed.
pub fn (c &Calibration) is_valid() bool {
	return c.initialized
}

// provider_id returns a borrowed view of the calibration provider identifier.
pub fn (c &Calibration) provider_id() string {
	return c.prov_id
}

// calibrated_at returns the calibration civil Timestamp.
pub fn (c &Calibration) calibrated_at() clock.Timestamp {
	return c.cal_ts
}

// max_age_sec returns the maximum freshness window in seconds.
pub fn (c &Calibration) max_age_sec() i64 {
	return c.max_age_s
}

// t1_ns returns the energy relaxation time T1 in nanoseconds.
pub fn (c &Calibration) t1_ns() f64 {
	return c.t1
}

// t2_ns returns the dephasing coherence time T2 in nanoseconds (guaranteed <= 2*T1).
pub fn (c &Calibration) t2_ns() f64 {
	return c.t2
}

// single_qubit_error returns the calibrated 1-qubit gate error rate.
pub fn (c &Calibration) single_qubit_error() f64 {
	return c.err_1q
}

// two_qubit_error returns the calibrated 2-qubit gate error rate.
pub fn (c &Calibration) two_qubit_error() f64 {
	return c.err_2q
}

// readout_error returns the calibrated readout assignment error rate.
pub fn (c &Calibration) readout_error() f64 {
	return c.err_ro
}

// is_fresh_at reports whether now is within [calibrated_at, calibrated_at + max_age_sec].
pub fn (c &Calibration) is_fresh_at(now clock.Timestamp) !bool {
	_ = c
	_ = now
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// clone creates an independent owned copy of c.
pub fn (c &Calibration) clone() !Calibration {
	_ = c
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy releases owned calibration strings idempotently under -gc none.
pub fn (mut c Calibration) destroy() {
	c = Calibration{}
}

// NoiseModel composes CPTP gate noise, readout error, and optional Calibration metadata.
// Single owner; call destroy() idempotently under -gc none.
pub struct NoiseModel {
	initialized bool
mut:
	cptp_tol   f64
	has_1q     bool
	ch_1q      Channel
	p_2q_depol f64
	p_readout  f64
	has_cal    bool
	cal        Calibration
}

// new_noise_model constructs an empty NoiseModel with explicit positive CPTP tolerance.
pub fn new_noise_model(cptp_tol f64) !NoiseModel {
	_ = cptp_tol
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// is_valid reports whether m is initialized and not destroyed.
pub fn (m &NoiseModel) is_valid() bool {
	return m.initialized
}

// set_single_qubit_channel validates ch against m's CPTP tolerance and attaches it atomically.
pub fn (mut m NoiseModel) set_single_qubit_channel(ch Channel) ! {
	_ = m
	_ = ch
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// set_two_qubit_depolarizing sets the 2-qubit depolarizing error probability p in [0, 1].
pub fn (mut m NoiseModel) set_two_qubit_depolarizing(p f64) ! {
	_ = m
	_ = p
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// set_readout_error sets the symmetric readout bit-flip probability p in [0, 0.5).
pub fn (mut m NoiseModel) set_readout_error(p f64) ! {
	_ = m
	_ = p
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// set_calibration clones cal and attaches calibration provenance to m atomically.
pub fn (mut m NoiseModel) set_calibration(cal &Calibration) ! {
	_ = m
	_ = cal
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// has_single_qubit_channel reports whether a 1-qubit CPTP channel is configured.
pub fn (m &NoiseModel) has_single_qubit_channel() bool {
	return m.initialized && m.has_1q
}

// single_qubit_channel returns the configured 1-qubit CPTP channel or fails if unset.
pub fn (m &NoiseModel) single_qubit_channel() !Channel {
	_ = m
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// two_qubit_depolarizing_p returns the configured 2-qubit depolarizing probability.
pub fn (m &NoiseModel) two_qubit_depolarizing_p() f64 {
	return m.p_2q_depol
}

// readout_error_p returns the configured symmetric readout error probability.
pub fn (m &NoiseModel) readout_error_p() f64 {
	return m.p_readout
}

// has_calibration reports whether calibration provenance is attached to m.
pub fn (m &NoiseModel) has_calibration() bool {
	return m.initialized && m.has_cal
}

// calibration_is_fresh_at checks whether the attached calibration is fresh at timestamp now.
pub fn (m &NoiseModel) calibration_is_fresh_at(now clock.Timestamp) !bool {
	_ = m
	_ = now
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// validate re-verifies all attached channels, probabilities, and calibration metadata.
pub fn (m &NoiseModel) validate() ! {
	_ = m
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy releases owned calibration data idempotently under -gc none.
pub fn (mut m NoiseModel) destroy() {
	m.cal.destroy()
	m = NoiseModel{}
}

// ConfidenceInterval holds a validated statistical uncertainty interval.
// Pure value type with zero heap allocations.
pub struct ConfidenceInterval {
	ready bool
pub:
	method           CiMethod
	confidence_level f64
	samples          u64
	estimate         f64
	lower            f64
	upper            f64
}

// is_valid reports whether ci is a well-formed constructed confidence interval.
pub fn (ci ConfidenceInterval) is_valid() bool {
	return ci.ready && ci.method != .unset && ci.samples > 0
}

// proportion_ci computes a binomial confidence interval for successes out of trials.
pub fn proportion_ci(successes u64, trials u64, confidence_level f64, method CiMethod) !ConfidenceInterval {
	_ = successes
	_ = trials
	_ = confidence_level
	_ = method
	return errors.new_literal(err_invalid_samples, .unsupported, 'not implemented')
}

// mean_ci computes a normal-approximation confidence interval from kernels.stats.Moments.
pub fn mean_ci(moments stats.Moments, confidence_level f64) !ConfidenceInterval {
	_ = moments
	_ = confidence_level
	return errors.new_literal(err_invalid_samples, .unsupported, 'not implemented')
}

// MitigationResult records raw vs mitigated expectation values and amplified uncertainty.
// Pure value type with zero heap allocations.
pub struct MitigationResult {
	ready bool
pub:
	kind                   MitigationKind
	raw_estimate           f64
	mitigated_estimate     f64
	uncertainty_half_width f64
	condition_factor       f64
}

// is_valid reports whether r was produced by a mitigation helper.
pub fn (r MitigationResult) is_valid() bool {
	return r.ready && r.kind != .unset
}

// mitigate_readout_1q inverts a 2x2 single-qubit confusion matrix defined by
// p01 = P(meas 1 | prep 0) and p10 = P(meas 0 | prep 1), rejecting singular matrices
// with determinant 1 - p01 - p10 <= min_det.
pub fn mitigate_readout_1q(observed_p1 f64, p01 f64, p10 f64, raw_half_width f64, min_det f64) !MitigationResult {
	_ = observed_p1
	_ = p01
	_ = p10
	_ = raw_half_width
	_ = min_det
	return errors.new_literal(err_singular_mitigation, .unsupported, 'not implemented')
}

// extrapolate_zne_linear performs 2-point Richardson linear zero-noise extrapolation
// from noise scale factors (scale1, val1, err1) and (scale2, val2, err2) with 0 < scale1 < scale2.
pub fn extrapolate_zne_linear(scale1 f64, val1 f64, err1 f64, scale2 f64, val2 f64, err2 f64) !MitigationResult {
	_ = scale1
	_ = val1
	_ = err1
	_ = scale2
	_ = val2
	_ = err2
	return errors.new_literal(err_singular_mitigation, .unsupported, 'not implemented')
}
