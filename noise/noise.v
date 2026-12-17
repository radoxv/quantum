// Module noise implements the V6 `quantum.noise` surface: CPTP 1-qubit quantum
// channels with Frobenius completeness validation, coherence-checked hardware
// calibration metadata, composable NoiseModel, statistical confidence intervals,
// and readout / zero-noise extrapolation mitigation.
module noise

import base.clock
import base.errors
import kernels.stats
import math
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

fn kraus_identity(scale f64) KrausOp {
	z := quantum.complex_zero()
	s := quantum.Complex{
		re: scale
		im: 0.0
	}
	return KrausOp{
		k00: s
		k01: z
		k10: z
		k11: s
	}
}

fn kraus_pauli_x(scale f64) KrausOp {
	z := quantum.complex_zero()
	s := quantum.Complex{
		re: scale
		im: 0.0
	}
	return KrausOp{
		k00: z
		k01: s
		k10: s
		k11: z
	}
}

fn kraus_pauli_y(scale f64) KrausOp {
	z := quantum.complex_zero()
	return KrausOp{
		k00: z
		k01: quantum.Complex{
			re: 0.0
			im: -scale
		}
		k10: quantum.Complex{
			re: 0.0
			im: scale
		}
		k11: z
	}
}

fn kraus_pauli_z(scale f64) KrausOp {
	z := quantum.complex_zero()
	return KrausOp{
		k00: quantum.Complex{
			re: scale
			im: 0.0
		}
		k01: z
		k10: z
		k11: quantum.Complex{
			re: -scale
			im: 0.0
		}
	}
}

// depolarizing constructs a 1-qubit symmetric depolarizing channel under the total
// Pauli error probability convention: E(rho) = (1 - p)*rho + (p/3)*(X*rho*X + Y*rho*Y + Z*rho*Z)
// for p in [0, 1] (p = 0.75 yields the maximally mixed state I/2; p = 1 gives P(1|0) = 2/3).
pub fn depolarizing(p f64) !Channel {
	if !math.is_finite(p) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'depolarizing probability must be finite')
	}
	if p < 0.0 || p > 1.0 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'depolarizing probability must be in [0, 1]')
	}
	a := math.sqrt(1.0 - p)
	b := math.sqrt(p / 3.0)
	return Channel{
		ch_kind:   .depolarizing
		kraus_len: 4
		k0:        kraus_identity(a)
		k1:        kraus_pauli_x(b)
		k2:        kraus_pauli_y(b)
		k3:        kraus_pauli_z(b)
		ready:     true
	}
}

// bit_flip constructs a 1-qubit Pauli-X bit-flip channel with probability p in [0, 1].
pub fn bit_flip(p f64) !Channel {
	if !math.is_finite(p) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'bit_flip probability must be finite')
	}
	if p < 0.0 || p > 1.0 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'bit_flip probability must be in [0, 1]')
	}
	return Channel{
		ch_kind:   .bit_flip
		kraus_len: 2
		k0:        kraus_identity(math.sqrt(1.0 - p))
		k1:        kraus_pauli_x(math.sqrt(p))
		ready:     true
	}
}

// phase_flip constructs a 1-qubit Pauli-Z phase-flip channel with probability p in [0, 1].
pub fn phase_flip(p f64) !Channel {
	if !math.is_finite(p) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'phase_flip probability must be finite')
	}
	if p < 0.0 || p > 1.0 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'phase_flip probability must be in [0, 1]')
	}
	return Channel{
		ch_kind:   .phase_flip
		kraus_len: 2
		k0:        kraus_identity(math.sqrt(1.0 - p))
		k1:        kraus_pauli_z(math.sqrt(p))
		ready:     true
	}
}

// bit_phase_flip constructs a 1-qubit Pauli-Y error channel with probability p in [0, 1].
pub fn bit_phase_flip(p f64) !Channel {
	if !math.is_finite(p) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'bit_phase_flip probability must be finite')
	}
	if p < 0.0 || p > 1.0 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'bit_phase_flip probability must be in [0, 1]')
	}
	return Channel{
		ch_kind:   .bit_phase_flip
		kraus_len: 2
		k0:        kraus_identity(math.sqrt(1.0 - p))
		k1:        kraus_pauli_y(math.sqrt(p))
		ready:     true
	}
}

// amplitude_damping constructs a 1-qubit T1 relaxation channel with damping gamma in [0, 1].
pub fn amplitude_damping(gamma f64) !Channel {
	if !math.is_finite(gamma) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'amplitude_damping gamma must be finite')
	}
	if gamma < 0.0 || gamma > 1.0 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'amplitude_damping gamma must be in [0, 1]')
	}
	z := quantum.complex_zero()
	one := quantum.complex_one()
	return Channel{
		ch_kind:   .amplitude_damping
		kraus_len: 2
		k0:        KrausOp{
			k00: one
			k01: z
			k10: z
			k11: quantum.Complex{
				re: math.sqrt(1.0 - gamma)
				im: 0.0
			}
		}
		k1:        KrausOp{
			k00: z
			k01: quantum.Complex{
				re: math.sqrt(gamma)
				im: 0.0
			}
			k10: z
			k11: z
		}
		ready:     true
	}
}

// phase_damping constructs a 1-qubit pure dephasing channel with parameter lam in [0, 1].
pub fn phase_damping(lam f64) !Channel {
	if !math.is_finite(lam) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'phase_damping lambda must be finite')
	}
	if lam < 0.0 || lam > 1.0 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'phase_damping lambda must be in [0, 1]')
	}
	z := quantum.complex_zero()
	one := quantum.complex_one()
	return Channel{
		ch_kind:   .phase_damping
		kraus_len: 2
		k0:        KrausOp{
			k00: one
			k01: z
			k10: z
			k11: quantum.Complex{
				re: math.sqrt(1.0 - lam)
				im: 0.0
			}
		}
		k1:        KrausOp{
			k00: z
			k01: z
			k10: z
			k11: quantum.Complex{
				re: math.sqrt(lam)
				im: 0.0
			}
		}
		ready:     true
	}
}

// pauli_channel constructs a general 1-qubit Pauli channel with px, py, pz >= 0 and px+py+pz <= 1.
pub fn pauli_channel(px f64, py f64, pz f64) !Channel {
	if !math.is_finite(px) || !math.is_finite(py) || !math.is_finite(pz) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'pauli probabilities must be finite')
	}
	if px < 0.0 || py < 0.0 || pz < 0.0 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'pauli probabilities must be non-negative')
	}
	sum_p := px + py + pz
	if !math.is_finite(sum_p) || sum_p > 1.0 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'pauli probability sum must not exceed 1.0')
	}
	p0 := 1.0 - sum_p
	return Channel{
		ch_kind:   .pauli_1q
		kraus_len: 4
		k0:        kraus_identity(math.sqrt(p0))
		k1:        kraus_pauli_x(math.sqrt(px))
		k2:        kraus_pauli_y(math.sqrt(py))
		k3:        kraus_pauli_z(math.sqrt(pz))
		ready:     true
	}
}

// from_kraus_1q constructs a custom 1-qubit channel from 1..4 Kraus operators after
// verifying trace-preserving completeness ||sum_k K_k^dag K_k - I||_F <= tol.
pub fn from_kraus_1q(ops []KrausOp, tol f64) !Channel {
	if !math.is_finite(tol) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'cptp tolerance must be finite')
	}
	if tol <= 0.0 || tol > max_cptp_tolerance {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cptp tolerance must be in (0, max_cptp_tolerance]')
	}
	if ops.len < 1 || ops.len > 4 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'kraus operator count must be 1..4')
	}
	for op in ops {
		if !op.is_finite() {
			return errors.new_literal(err_non_finite_param, .invalid_input, 'kraus operator contains non-finite entry')
		}
	}
	ch := Channel{
		ch_kind:   .kraus_1q
		kraus_len: ops.len
		k0:        ops[0]
		k1:        if ops.len > 1 { ops[1] } else { KrausOp{} }
		k2:        if ops.len > 2 { ops[2] } else { KrausOp{} }
		k3:        if ops.len > 3 { ops[3] } else { KrausOp{} }
		ready:     true
	}
	_ = ch.verify_cptp(tol)!
	return ch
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
	if !ch.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized channel')
	}
	if index < 0 || index >= ch.kraus_len {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'kraus index out of bounds')
	}
	match index {
		0 { return ch.k0 }
		1 { return ch.k1 }
		2 { return ch.k2 }
		3 { return ch.k3 }
		else {
			return errors.new_literal(err_out_of_bounds, .invalid_input, 'kraus index out of bounds')
		}
	}
}

const dyadic_limbs = 70 // 2240 bits: exact multiples of 2^-2148 up to +-2^91
const dyadic_sq_limbs = 140 // 4480 bits: exact multiples of 2^-4296 up to 2^184
const dyadic_frac_bits = 2148

struct DyadicFixed {
mut:
	limbs [70]u32
}

struct DyadicSq {
mut:
	limbs [140]u32
}

// f64_to_dyadic_ge_m1074 decomposes finite x != 0 into exact (sign_neg, m, exp)
// with |x| == m * 2^exp, m < 2^53, and exp >= -1074.
fn f64_to_dyadic_ge_m1074(x f64) (bool, u64, int) {
	neg := x < 0.0
	f, e := math.frexp(math.abs(x))
	mut m := u64(math.ldexp(f, 53))
	mut exp := e - 53
	for exp < -1074 && (m & 1) == 0 {
		m >>= 1
		exp++
	}
	return neg, m, exp
}

fn mul_u64_to_4_u32(a u64, b u64) [4]u32 {
	a0 := a & u64(0xffffffff)
	a1 := a >> 32
	b0 := b & u64(0xffffffff)
	b1 := b >> 32
	p00 := a0 * b0
	p01 := a0 * b1
	p10 := a1 * b0
	p11 := a1 * b1
	mut out := [4]u32{}
	out[0] = u32(p00 & u64(0xffffffff))
	mid1 := (p00 >> 32) + (p01 & u64(0xffffffff)) + (p10 & u64(0xffffffff))
	out[1] = u32(mid1 & u64(0xffffffff))
	mid2 := (mid1 >> 32) + (p01 >> 32) + (p10 >> 32) + (p11 & u64(0xffffffff))
	out[2] = u32(mid2 & u64(0xffffffff))
	out[3] = u32((mid2 >> 32) + (p11 >> 32))
	return out
}

fn (mut d DyadicFixed) add_shifted_4(prod [4]u32, shift int, neg bool) {
	word_off := shift / 32
	bit_off := u32(shift % 32)
	mut shifted := [5]u32{}
	if bit_off == 0 {
		for k in 0 .. 4 {
			shifted[k] = prod[k]
		}
	} else {
		rshift := u32(32) - bit_off
		shifted[0] = prod[0] << bit_off
		shifted[1] = (prod[1] << bit_off) | (prod[0] >> rshift)
		shifted[2] = (prod[2] << bit_off) | (prod[1] >> rshift)
		shifted[3] = (prod[3] << bit_off) | (prod[2] >> rshift)
		shifted[4] = prod[3] >> rshift
	}
	if !neg {
		mut carry := u64(0)
		for i := word_off; i < dyadic_limbs; i++ {
			off := i - word_off
			if off >= 5 && carry == 0 {
				break
			}
			addend := if off < 5 { u64(shifted[off]) } else { u64(0) }
			sum := u64(d.limbs[i]) + addend + carry
			d.limbs[i] = u32(sum & u64(0xffffffff))
			carry = sum >> 32
		}
	} else {
		mut borrow := u64(0)
		for i := word_off; i < dyadic_limbs; i++ {
			off := i - word_off
			if off >= 5 && borrow == 0 {
				break
			}
			sub := if off < 5 { u64(shifted[off]) } else { u64(0) }
			need := sub + borrow
			cur := u64(d.limbs[i])
			if cur >= need {
				d.limbs[i] = u32(cur - need)
				borrow = 0
			} else {
				d.limbs[i] = u32((u64(1) << 32) + cur - need)
				borrow = 1
			}
		}
	}
}

fn (mut d DyadicFixed) sub_one() {
	// Subtract 1.0 = 2^2148 * 2^-2148 (bit 2148 => word 67, bit 4).
	mut one_p := [4]u32{}
	one_p[0] = 1
	d.add_shifted_4(one_p, dyadic_frac_bits, true)
}

fn (mut d DyadicFixed) add_prod(a f64, b f64) {
	if a == 0.0 || b == 0.0 {
		return
	}
	na, ma, ea := f64_to_dyadic_ge_m1074(a)
	nb, mb, eb := f64_to_dyadic_ge_m1074(b)
	prod := mul_u64_to_4_u32(ma, mb)
	shift := ea + eb + dyadic_frac_bits
	d.add_shifted_4(prod, shift, na != nb)
}

fn (d DyadicFixed) abs_limbs() [70]u32 {
	mut out := d.limbs
	if (out[dyadic_limbs - 1] & u32(0x80000000)) == 0 {
		return out
	}
	mut carry := u64(1)
	for i in 0 .. dyadic_limbs {
		sum := u64(~out[i]) + carry
		out[i] = u32(sum & u64(0xffffffff))
		carry = sum >> 32
	}
	return out
}

fn (mut acc DyadicSq) add_square_of(d DyadicFixed) {
	a := d.abs_limbs()
	mut lo_w := 0
	for lo_w < dyadic_limbs && a[lo_w] == 0 {
		lo_w++
	}
	if lo_w == dyadic_limbs {
		return
	}
	mut hi_w := dyadic_limbs - 1
	for hi_w > lo_w && a[hi_w] == 0 {
		hi_w--
	}
	for i := lo_w; i <= hi_w; i++ {
		ai := u64(a[i])
		if ai == 0 {
			continue
		}
		mut carry := u64(0)
		for j := lo_w; j <= hi_w; j++ {
			idx := i + j
			prod := ai * u64(a[j]) + u64(acc.limbs[idx]) + carry
			acc.limbs[idx] = u32(prod & u64(0xffffffff))
			carry = prod >> 32
		}
		mut k := i + hi_w + 1
		for carry > 0 && k < dyadic_sq_limbs {
			sum := u64(acc.limbs[k]) + carry
			acc.limbs[k] = u32(sum & u64(0xffffffff))
			carry = sum >> 32
			k++
		}
	}
}

fn dyadic_sq_from_tol(tol f64) DyadicSq {
	_, mt, et := f64_to_dyadic_ge_m1074(tol)
	prod := mul_u64_to_4_u32(mt, mt)
	shift := 2 * et + 2 * dyadic_frac_bits
	word_off := shift / 32
	bit_off := u32(shift % 32)
	mut out := DyadicSq{}
	if bit_off == 0 {
		for k in 0 .. 4 {
			out.limbs[word_off + k] = prod[k]
		}
	} else {
		rshift := u32(32) - bit_off
		out.limbs[word_off] = prod[0] << bit_off
		out.limbs[word_off + 1] = (prod[1] << bit_off) | (prod[0] >> rshift)
		out.limbs[word_off + 2] = (prod[2] << bit_off) | (prod[1] >> rshift)
		out.limbs[word_off + 3] = (prod[3] << bit_off) | (prod[2] >> rshift)
		out.limbs[word_off + 4] = prod[3] >> rshift
	}
	return out
}

fn (a DyadicSq) le(b DyadicSq) bool {
	for i := dyadic_sq_limbs - 1; i >= 0; i-- {
		if a.limbs[i] != b.limbs[i] {
			return a.limbs[i] < b.limbs[i]
		}
	}
	return true
}

fn (a DyadicSq) sqrt_to_f64() f64 {
	mut hi_w := dyadic_sq_limbs - 1
	for hi_w >= 0 && a.limbs[hi_w] == 0 {
		hi_w--
	}
	if hi_w < 0 {
		return 0.0
	}
	mut top := a.limbs[hi_w]
	mut top_bit := hi_w * 32 - 1
	for top > 0 {
		top_bit++
		top >>= 1
	}
	// Extract up to 53 leading bits starting from top_bit downward.
	mut mant := u64(0)
	start_bit := if top_bit >= 52 { top_bit - 52 } else { 0 }
	for bit := top_bit; bit >= start_bit; bit-- {
		w := bit / 32
		b := u32(bit % 32)
		mant = (mant << 1) | u64((a.limbs[w] >> b) & 1)
	}
	exp_sq := start_bit - 2 * dyadic_frac_bits
	if (exp_sq & 1) != 0 {
		return math.ldexp(math.sqrt(f64(mant) * 2.0), (exp_sq - 1) / 2)
	}
	return math.ldexp(math.sqrt(f64(mant)), exp_sq / 2)
}

// verify_cptp computes ||sum_k K_k^dag K_k - I||_F and fails closed if > tol.
pub fn (ch Channel) verify_cptp(tol f64) !f64 {
	if !ch.is_valid() {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'invalid or uninitialized channel')
	}
	if !math.is_finite(tol) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'cptp tolerance must be finite')
	}
	if tol <= 0.0 || tol > max_cptp_tolerance {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cptp tolerance must be in (0, max_cptp_tolerance]')
	}
	mut d00_re := DyadicFixed{}
	d00_re.sub_one()
	mut d11_re := DyadicFixed{}
	d11_re.sub_one()
	mut m01_re := DyadicFixed{}
	mut m01_im := DyadicFixed{}
	mut m10_re := DyadicFixed{}
	mut m10_im := DyadicFixed{}
	for i in 0 .. ch.kraus_len {
		k := ch.kraus_at(i)!
		if !k.is_finite() {
			return errors.new_literal(err_non_finite_param, .invalid_input, 'kraus operator contains non-finite entry')
		}
		// Any entry with |x| > 2.0 implies diagonal >= 4.0 => residual >= 3.0 >> max_cptp_tolerance.
		if math.abs(k.k00.re) > 2.0 || math.abs(k.k00.im) > 2.0 || math.abs(k.k01.re) > 2.0
			|| math.abs(k.k01.im) > 2.0 || math.abs(k.k10.re) > 2.0 || math.abs(k.k10.im) > 2.0
			|| math.abs(k.k11.re) > 2.0 || math.abs(k.k11.im) > 2.0 {
			return errors.new_literal(err_non_cptp_channel, .invalid_input, 'channel fails CPTP completeness')
		}
		d00_re.add_prod(k.k00.re, k.k00.re)
		d00_re.add_prod(k.k00.im, k.k00.im)
		d00_re.add_prod(k.k10.re, k.k10.re)
		d00_re.add_prod(k.k10.im, k.k10.im)

		d11_re.add_prod(k.k01.re, k.k01.re)
		d11_re.add_prod(k.k01.im, k.k01.im)
		d11_re.add_prod(k.k11.re, k.k11.re)
		d11_re.add_prod(k.k11.im, k.k11.im)

		m01_re.add_prod(k.k00.re, k.k01.re)
		m01_re.add_prod(k.k00.im, k.k01.im)
		m01_re.add_prod(k.k10.re, k.k11.re)
		m01_re.add_prod(k.k10.im, k.k11.im)

		m01_im.add_prod(k.k00.re, k.k01.im)
		m01_im.add_prod(-k.k00.im, k.k01.re)
		m01_im.add_prod(k.k10.re, k.k11.im)
		m01_im.add_prod(-k.k10.im, k.k11.re)

		m10_re.add_prod(k.k01.re, k.k00.re)
		m10_re.add_prod(k.k01.im, k.k00.im)
		m10_re.add_prod(k.k11.re, k.k10.re)
		m10_re.add_prod(k.k11.im, k.k10.im)

		m10_im.add_prod(k.k01.re, k.k00.im)
		m10_im.add_prod(-k.k01.im, k.k00.re)
		m10_im.add_prod(k.k11.re, k.k10.im)
		m10_im.add_prod(-k.k11.im, k.k10.re)
	}
	mut res_sq := DyadicSq{}
	res_sq.add_square_of(d00_re)
	res_sq.add_square_of(d11_re)
	res_sq.add_square_of(m01_re)
	res_sq.add_square_of(m01_im)
	res_sq.add_square_of(m10_re)
	res_sq.add_square_of(m10_im)
	tol_sq := dyadic_sq_from_tol(tol)
	if !res_sq.le(tol_sq) {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'channel fails CPTP completeness')
	}
	res := res_sq.sqrt_to_f64()
	if !math.is_finite(res) {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'channel fails CPTP completeness')
	}
	return if res > tol { tol } else { res }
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
	if !math.is_finite(c.t1_ns) || !math.is_finite(c.t2_ns)
		|| !math.is_finite(c.single_qubit_error) || !math.is_finite(c.two_qubit_error)
		|| !math.is_finite(c.readout_error) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'calibration parameters must be finite')
	}
	if c.provider_id.len == 0 {
		return errors.new_literal(err_invalid_calibration, .invalid_input, 'provider_id must not be empty')
	}
	if !c.calibrated_at.is_valid() {
		return errors.new_literal(err_invalid_calibration, .invalid_input, 'calibrated_at timestamp must be valid')
	}
	if c.max_age_sec <= 0 {
		return errors.new_literal(err_invalid_calibration, .invalid_input, 'max_age_sec must be positive')
	}
	if c.t1_ns <= 0.0 || c.t2_ns <= 0.0 || c.t2_ns > 2.0 * c.t1_ns {
		return errors.new_literal(err_invalid_calibration, .invalid_input, 'coherence times must satisfy T1 > 0, T2 > 0, T2 <= 2*T1')
	}
	if c.single_qubit_error < 0.0 || c.single_qubit_error > 1.0 || c.two_qubit_error < 0.0
		|| c.two_qubit_error > 1.0 || c.readout_error < 0.0 || c.readout_error > 1.0 {
		return errors.new_literal(err_invalid_calibration, .invalid_input, 'calibration error rates must be in [0, 1]')
	}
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
	cfg.validate()!
	return Calibration{
		initialized: true
		prov_id:     cfg.provider_id.clone()
		cal_ts:      cfg.calibrated_at
		max_age_s:   cfg.max_age_sec
		t1:          cfg.t1_ns
		t2:          cfg.t2_ns
		err_1q:      cfg.single_qubit_error
		err_2q:      cfg.two_qubit_error
		err_ro:      cfg.readout_error
	}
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
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized calibration')
	}
	if !now.is_valid() {
		return errors.new_literal(err_invalid_calibration, .invalid_input, 'now timestamp must be valid')
	}
	cal_sec := c.cal_ts.unix_seconds()
	cal_nsec := c.cal_ts.nanoseconds()
	now_sec := now.unix_seconds()
	now_nsec := now.nanoseconds()
	if now_sec < cal_sec || (now_sec == cal_sec && now_nsec < cal_nsec) {
		return false
	}
	if cal_sec > 0 && c.max_age_s > max_i64 - cal_sec {
		return true
	}
	end_sec := cal_sec + c.max_age_s
	return now_sec < end_sec || (now_sec == end_sec && now_nsec <= cal_nsec)
}

// clone creates an independent owned copy of c.
pub fn (c &Calibration) clone() !Calibration {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized calibration')
	}
	return Calibration{
		initialized: true
		prov_id:     c.prov_id.clone()
		cal_ts:      c.cal_ts
		max_age_s:   c.max_age_s
		t1:          c.t1
		t2:          c.t2
		err_1q:      c.err_1q
		err_2q:      c.err_2q
		err_ro:      c.err_ro
	}
}

// destroy releases owned calibration strings idempotently under -gc none.
pub fn (mut c Calibration) destroy() {
	if c.initialized {
		unsafe {
			c.prov_id.free()
		}
	}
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
	if !math.is_finite(cptp_tol) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'cptp_tol must be finite')
	}
	if cptp_tol <= 0.0 || cptp_tol > max_cptp_tolerance {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cptp_tol must be in (0, max_cptp_tolerance]')
	}
	return NoiseModel{
		initialized: true
		cptp_tol:    cptp_tol
	}
}

// is_valid reports whether m is initialized and not destroyed.
pub fn (m &NoiseModel) is_valid() bool {
	return m.initialized
}

// set_single_qubit_channel validates ch against m's CPTP tolerance and attaches it atomically.
pub fn (mut m NoiseModel) set_single_qubit_channel(ch Channel) ! {
	if !m.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized noise model')
	}
	_ = ch.verify_cptp(m.cptp_tol)!
	m.ch_1q = ch
	m.has_1q = true
}

// set_two_qubit_depolarizing sets the 2-qubit depolarizing error probability p in [0, 1].
pub fn (mut m NoiseModel) set_two_qubit_depolarizing(p f64) ! {
	if !m.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized noise model')
	}
	if !math.is_finite(p) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'two-qubit depolarizing probability must be finite')
	}
	if p < 0.0 || p > 1.0 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'two-qubit depolarizing probability must be in [0, 1]')
	}
	m.p_2q_depol = p
}

// set_readout_error sets the symmetric readout bit-flip probability p in [0, 0.5).
pub fn (mut m NoiseModel) set_readout_error(p f64) ! {
	if !m.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized noise model')
	}
	if !math.is_finite(p) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'readout error probability must be finite')
	}
	if p < 0.0 || p >= 0.5 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'readout error probability must be in [0, 0.5)')
	}
	m.p_readout = p
}

// set_calibration clones cal and attaches calibration provenance to m atomically.
pub fn (mut m NoiseModel) set_calibration(cal &Calibration) ! {
	if !m.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized noise model')
	}
	cloned := cal.clone()!
	if m.has_cal {
		m.cal.destroy()
	}
	m.cal = cloned
	m.has_cal = true
}

// has_single_qubit_channel reports whether a 1-qubit CPTP channel is configured.
pub fn (m &NoiseModel) has_single_qubit_channel() bool {
	return m.initialized && m.has_1q
}

// single_qubit_channel returns the configured 1-qubit CPTP channel or fails if unset.
pub fn (m &NoiseModel) single_qubit_channel() !Channel {
	if !m.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized noise model')
	}
	if !m.has_1q {
		return errors.new_literal(err_invalid_config, .invalid_input, 'single-qubit channel not configured')
	}
	return m.ch_1q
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
	if !m.is_valid() || !m.has_cal {
		return errors.new_literal(err_uninitialized, .invalid_input, 'noise model calibration not initialized')
	}
	return m.cal.is_fresh_at(now)
}

// validate re-verifies all attached channels, probabilities, and calibration metadata.
pub fn (m &NoiseModel) validate() ! {
	if !m.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized noise model')
	}
	if !math.is_finite(m.cptp_tol) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'cptp_tol must be finite')
	}
	if m.cptp_tol <= 0.0 || m.cptp_tol > max_cptp_tolerance {
		return errors.new_literal(err_invalid_config, .invalid_input, 'cptp_tol must be in (0, max_cptp_tolerance]')
	}
	if m.has_1q {
		_ = m.ch_1q.verify_cptp(m.cptp_tol)!
	}
	if !math.is_finite(m.p_2q_depol) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'two-qubit depolarizing probability must be finite')
	}
	if m.p_2q_depol < 0.0 || m.p_2q_depol > 1.0 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'two-qubit depolarizing probability must be in [0, 1]')
	}
	if !math.is_finite(m.p_readout) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'readout error probability must be finite')
	}
	if m.p_readout < 0.0 || m.p_readout >= 0.5 {
		return errors.new_literal(err_non_cptp_channel, .invalid_input, 'readout error probability must be in [0, 0.5)')
	}
	if m.has_cal {
		if !m.cal.is_valid() {
			return errors.new_literal(err_uninitialized, .invalid_input, 'attached calibration is uninitialized')
		}
		cfg := CalibrationConfig{
			provider_id:        m.cal.prov_id
			calibrated_at:      m.cal.cal_ts
			max_age_sec:        m.cal.max_age_s
			t1_ns:              m.cal.t1
			t2_ns:              m.cal.t2
			single_qubit_error: m.cal.err_1q
			two_qubit_error:    m.cal.err_2q
			readout_error:      m.cal.err_ro
		}
		cfg.validate()!
	}
}

// destroy releases owned calibration data idempotently under -gc none.
pub fn (mut m NoiseModel) destroy() {
	if m.has_cal {
		m.cal.destroy()
	}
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
		&& math.is_finite(ci.confidence_level) && math.is_finite(ci.estimate)
		&& math.is_finite(ci.lower) && math.is_finite(ci.upper) && ci.lower <= ci.estimate
		&& ci.estimate <= ci.upper
}

fn clamp_unit(v f64) f64 {
	if v < 0.0 {
		return 0.0
	}
	if v > 1.0 {
		return 1.0
	}
	return v
}

// Acklam's rational approximation for the inverse standard normal CDF (accurate to < 1.15e-9 on (0, 1)).
fn inv_norm_cdf(p f64) f64 {
	a1 := -3.969683028665376e+01
	a2 := 2.209460984245205e+02
	a3 := -2.759285104469687e+02
	a4 := 1.383577518672690e+02
	a5 := -3.066479806614716e+01
	a6 := 2.506628277459239e+00

	b1 := -5.447609879822406e+01
	b2 := 1.615858368580409e+02
	b3 := -1.556989798598866e+02
	b4 := 6.680131188771972e+01
	b5 := -1.328068155288572e+01

	c1 := -7.784894002430293e-03
	c2 := -3.223964580411365e-01
	c3 := -2.400758277161838e+00
	c4 := -2.549732539343734e+00
	c5 := 4.374664141464968e+00
	c6 := 2.938163982698783e+00

	d1 := 7.784695709041462e-03
	d2 := 3.224671290700398e-01
	d3 := 2.445134137142996e+00
	d4 := 3.754408661907416e+00

	p_low := 0.02425
	p_high := 1.0 - p_low

	if p < p_low {
		q := math.sqrt(-2.0 * math.log(p))
		return (((((c1 * q + c2) * q + c3) * q + c4) * q + c5) * q + c6) / ((((d1 * q + d2) * q + d3) * q + d4) * q + 1.0)
	}
	if p <= p_high {
		q := p - 0.5
		r := q * q
		return (((((a1 * r + a2) * r + a3) * r + a4) * r + a5) * r + a6) * q / (((((b1 * r + b2) * r + b3) * r + b4) * r + b5) * r + 1.0)
	}
	q := math.sqrt(-2.0 * math.log(1.0 - p))
	return -(((((c1 * q + c2) * q + c3) * q + c4) * q + c5) * q + c6) / ((((d1 * q + d2) * q + d3) * q + d4) * q + 1.0)
}

// proportion_ci computes a binomial confidence interval for successes out of trials.
pub fn proportion_ci(successes u64, trials u64, confidence_level f64, method CiMethod) !ConfidenceInterval {
	if method == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'confidence interval method must not be .unset')
	}
	if !math.is_finite(confidence_level) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'confidence_level must be finite')
	}
	if trials == 0 || successes > trials || confidence_level <= 0.0 || confidence_level >= 1.0 {
		return errors.new_literal(err_invalid_samples, .invalid_input, 'invalid binomial samples or confidence_level')
	}
	n := f64(trials)
	p_hat := f64(successes) / n
	alpha_half := (1.0 - confidence_level) * 0.5
	if alpha_half <= 0.0 || !math.is_finite(alpha_half) {
		return errors.new_literal(err_invalid_samples, .invalid_input, 'confidence_level too close to 1.0')
	}
	z := -inv_norm_cdf(alpha_half)
	if !math.is_finite(z) || z <= 0.0 {
		return errors.new_literal(err_invalid_samples, .invalid_input, 'invalid quantile for confidence_level')
	}
	mut lower := 0.0
	mut upper := 1.0
	match method {
		.wilson {
			z2 := z * z
			denom := 1.0 + z2 / n
			center := p_hat + z2 / (2.0 * n)
			half := z * math.sqrt((p_hat * (1.0 - p_hat) + z2 / (4.0 * n)) / n)
			lower = clamp_unit((center - half) / denom)
			upper = clamp_unit((center + half) / denom)
		}
		.normal_wald {
			half := z * math.sqrt(p_hat * (1.0 - p_hat) / n)
			lower = clamp_unit(p_hat - half)
			upper = clamp_unit(p_hat + half)
		}
		.clopper_pearson_approx {
			z2 := z * z
			denom := 2.0 * (n + z2)
			base := 2.0 * n * p_hat + z2
			if successes == 0 {
				lower = 0.0
			} else {
				rad_l := z2 - 1.0 / n + 4.0 * n * p_hat * (1.0 - p_hat) + (4.0 * p_hat - 2.0)
				lower = clamp_unit((base - (z * math.sqrt(if rad_l > 0.0 { rad_l } else { 0.0 }) + 1.0)) / denom)
			}
			if successes == trials {
				upper = 1.0
			} else {
				rad_u := z2 - 1.0 / n + 4.0 * n * p_hat * (1.0 - p_hat) - (4.0 * p_hat - 2.0)
				upper = clamp_unit((base + (z * math.sqrt(if rad_u > 0.0 { rad_u } else { 0.0 }) + 1.0)) / denom)
			}
		}
		.unset {
			return errors.new_literal(err_invalid_config, .invalid_input, 'confidence interval method must not be .unset')
		}
	}
	if lower > p_hat {
		lower = p_hat
	}
	if upper < p_hat {
		upper = p_hat
	}
	if !math.is_finite(p_hat) || !math.is_finite(lower) || !math.is_finite(upper) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'proportion_ci produced non-finite output')
	}
	return ConfidenceInterval{
		ready:            true
		method:           method
		confidence_level: confidence_level
		samples:          trials
		estimate:         p_hat
		lower:            lower
		upper:            upper
	}
}

// mean_ci computes a normal-approximation confidence interval from kernels.stats.Moments.
pub fn mean_ci(moments stats.Moments, confidence_level f64) !ConfidenceInterval {
	if !moments.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized moments')
	}
	if !math.is_finite(confidence_level) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'confidence_level must be finite')
	}
	n_u64 := moments.count()
	if n_u64 < 2 || confidence_level <= 0.0 || confidence_level >= 1.0 {
		return errors.new_literal(err_invalid_samples, .invalid_input, 'mean_ci requires at least 2 samples and confidence_level in (0, 1)')
	}
	mu := moments.mean()!
	sd := moments.std_dev(1)!
	if !math.is_finite(mu) || !math.is_finite(sd) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'moments mean and std_dev must be finite')
	}
	alpha_half := (1.0 - confidence_level) * 0.5
	if alpha_half <= 0.0 || !math.is_finite(alpha_half) {
		return errors.new_literal(err_invalid_samples, .invalid_input, 'confidence_level too close to 1.0')
	}
	z := -inv_norm_cdf(alpha_half)
	if !math.is_finite(z) || z <= 0.0 {
		return errors.new_literal(err_invalid_samples, .invalid_input, 'invalid quantile for confidence_level')
	}
	half := z * sd / math.sqrt(f64(n_u64))
	lower := mu - half
	upper := mu + half
	if !math.is_finite(mu) || !math.is_finite(lower) || !math.is_finite(upper) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'mean_ci produced non-finite output')
	}
	return ConfidenceInterval{
		ready:            true
		method:           .normal_wald
		confidence_level: confidence_level
		samples:          n_u64
		estimate:         mu
		lower:            lower
		upper:            upper
	}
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
	if !math.is_finite(observed_p1) || !math.is_finite(p01) || !math.is_finite(p10)
		|| !math.is_finite(raw_half_width) || !math.is_finite(min_det) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'readout mitigation parameters must be finite')
	}
	if observed_p1 < 0.0 || observed_p1 > 1.0 || p01 < 0.0 || p01 > 1.0 || p10 < 0.0
		|| p10 > 1.0 || raw_half_width < 0.0 || min_det <= 0.0 || min_det >= 1.0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'readout mitigation parameters out of valid range')
	}
	det := 1.0 - p01 - p10
	if det <= min_det {
		return errors.new_literal(err_singular_mitigation, .conflict, 'readout confusion matrix is singular or ill-conditioned')
	}
	mit := (observed_p1 - p01) / det
	cond := 1.0 / det
	hw := raw_half_width * cond
	if !math.is_finite(mit) || !math.is_finite(hw) || !math.is_finite(cond) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'mitigate_readout_1q produced non-finite output')
	}
	return MitigationResult{
		ready:                  true
		kind:                   .readout_confusion_2x2
		raw_estimate:           observed_p1
		mitigated_estimate:     mit
		uncertainty_half_width: hw
		condition_factor:       cond
	}
}

// extrapolate_zne_linear performs 2-point Richardson linear zero-noise extrapolation
// from noise scale factors (scale1, val1, err1) and (scale2, val2, err2) with 0 < scale1 < scale2.
pub fn extrapolate_zne_linear(scale1 f64, val1 f64, err1 f64, scale2 f64, val2 f64, err2 f64) !MitigationResult {
	if !math.is_finite(scale1) || !math.is_finite(val1) || !math.is_finite(err1)
		|| !math.is_finite(scale2) || !math.is_finite(val2) || !math.is_finite(err2) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'ZNE extrapolation parameters must be finite')
	}
	if err1 < 0.0 || err2 < 0.0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'ZNE uncertainties must be non-negative')
	}
	if scale1 <= 0.0 || scale2 <= scale1 {
		return errors.new_literal(err_singular_mitigation, .conflict, 'ZNE noise scales must satisfy 0 < scale1 < scale2')
	}
	denom := scale2 - scale1
	w1 := scale2 / denom
	w2 := -scale1 / denom
	mit := w1 * val1 + w2 * val2
	hw := math.hypot(w1 * err1, w2 * err2)
	cond := math.abs(w1) + math.abs(w2)
	if !math.is_finite(mit) || !math.is_finite(hw) || !math.is_finite(cond) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'extrapolate_zne_linear produced non-finite output')
	}
	return MitigationResult{
		ready:                  true
		kind:                   .zero_noise_linear
		raw_estimate:           val1
		mitigated_estimate:     mit
		uncertainty_half_width: hw
		condition_factor:       cond
	}
}
