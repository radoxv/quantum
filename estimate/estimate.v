// Module estimate implements the V6 `quantum.estimate` surface: conditional
// fault-tolerant resource estimation with explicit error budgets, below-threshold
// physical models, reproducible assumptions, and sensitivity intervals.
module estimate

import base.errors
import base.resources
import math
import quantum

// Local stable error codes for quantum.estimate (210500..210599).
pub const err_invalid_config = 210501
pub const err_uninitialized = 210502
pub const err_invalid_budget = 210503
pub const err_above_threshold = 210504
pub const err_non_finite_param = 210505
pub const err_limit_exceeded = 210506

// max_code_distance caps surface/Floquet code distance searches to prevent runaway estimates.
pub const max_code_distance = 1001

// is_hardware_forecast reports whether estimates are unconditional hardware predictions.
// Always false: estimates are conditional on explicit assumptions and physical models.
pub fn is_hardware_forecast() bool {
	return false
}

// QecScheme selects the fault-tolerant error-correction architecture model.
// Zero value .unset fails closed.
pub enum QecScheme {
	unset
	surface_code_planar
	floquet_honeycomb
}

// LogicalResources summarizes logical gate counts, qubit width, and circuit depths.
// Zero value fails validate() closed.
pub struct LogicalResources {
pub:
	logical_qubits    int
	t_count           u64
	clifford_count    u64
	rotation_count    u64
	measurement_count u64
	t_depth           u64
	total_depth       u64
}

fn checked_add_u64(a u64, b u64) !u64 {
	if a > max_u64 - b {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'u64 addition overflow')
	}
	return a + b
}

fn checked_mul_u64(a u64, b u64) !u64 {
	if a == 0 || b == 0 {
		return u64(0)
	}
	if a > max_u64 / b {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'u64 multiplication overflow')
	}
	return a * b
}

fn checked_f64_to_u64(x f64) !u64 {
	if math.is_nan(x) || math.is_inf(x, 0) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'non-finite resource value')
	}
	if x < 0.0 || x >= 18446744073709551616.0 {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'resource value exceeds u64 range')
	}
	return u64(x)
}

// validate ensures logical_qubits > 0 and total_depth >= t_depth.
pub fn (r LogicalResources) validate() ! {
	if r.logical_qubits <= 0 || r.total_depth < r.t_depth {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid logical resources')
	}
}

// extract_logical_resources counts logical qubits, T/Clifford/rotation/measurement ops,
// T-depth, and total depth from circuit c.
pub fn extract_logical_resources(c &quantum.Circuit) !LogicalResources {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	nq := c.num_qubits()
	if nq <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'circuit must have at least one qubit')
	}
	depth_i := c.depth()!
	if depth_i < 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'negative circuit depth')
	}
	mut total_depth := u64(depth_i)
	n_ops := c.op_count()
	mut t_count := u64(0)
	mut clifford_count := u64(0)
	mut rotation_count := u64(0)
	mut measurement_count := u64(0)
	mut t_layers := []u64{len: nq}
	defer {
		unsafe { t_layers.free() }
	}
	for i in 0 .. n_ops {
		op := c.op_at(i)!
		if op.kind == .t || op.kind == .tdg {
			t_count = checked_add_u64(t_count, 1)!
			if op.q0 >= 0 && op.q0 < nq {
				t_layers[op.q0] = checked_add_u64(t_layers[op.q0], 1)!
			}
		} else if op.kind == .ccx {
			// Standard 7-T, depth-4, 8-Clifford Toffoli decomposition.
			t_count = checked_add_u64(t_count, 7)!
			clifford_count = checked_add_u64(clifford_count, 8)!
			if op.q0 >= 0 && op.q0 < nq && op.q1 >= 0 && op.q1 < nq && op.q2 >= 0
				&& op.q2 < nq {
				m01 := if t_layers[op.q0] > t_layers[op.q1] {
					t_layers[op.q0]
				} else {
					t_layers[op.q1]
				}
				m := if m01 > t_layers[op.q2] { m01 } else { t_layers[op.q2] }
				next_td := checked_add_u64(m, 4)!
				t_layers[op.q0] = next_td
				t_layers[op.q1] = next_td
				t_layers[op.q2] = next_td
			}
		} else {
			if op.kind.is_clifford() {
				clifford_count = checked_add_u64(clifford_count, 1)!
			} else if op.kind == .rx || op.kind == .ry || op.kind == .rz
				|| op.kind == .phase || op.kind == .u3 {
				rotation_count = checked_add_u64(rotation_count, 1)!
			} else if op.kind == .measure {
				measurement_count = checked_add_u64(measurement_count, 1)!
			}
			if op.kind != .barrier {
				arity := op.kind.arity()
				if arity == 2 && op.q0 >= 0 && op.q0 < nq && op.q1 >= 0 && op.q1 < nq {
					m := if t_layers[op.q0] > t_layers[op.q1] {
						t_layers[op.q0]
					} else {
						t_layers[op.q1]
					}
					t_layers[op.q0] = m
					t_layers[op.q1] = m
				} else if arity == 3 && op.q0 >= 0 && op.q0 < nq && op.q1 >= 0
					&& op.q1 < nq && op.q2 >= 0 && op.q2 < nq {
					m01 := if t_layers[op.q0] > t_layers[op.q1] {
						t_layers[op.q0]
					} else {
						t_layers[op.q1]
					}
					m := if m01 > t_layers[op.q2] { m01 } else { t_layers[op.q2] }
					t_layers[op.q0] = m
					t_layers[op.q1] = m
					t_layers[op.q2] = m
				}
			}
		}
	}
	mut t_depth := u64(0)
	for td in t_layers {
		if td > t_depth {
			t_depth = td
		}
	}
	if t_depth > total_depth {
		total_depth = t_depth
	}
	return LogicalResources{
		logical_qubits:    nq
		t_count:           t_count
		clifford_count:    clifford_count
		rotation_count:    rotation_count
		measurement_count: measurement_count
		t_depth:           t_depth
		total_depth:       total_depth
	}
}

// ErrorBudget allocates total tolerable failure probability across logical, T-state,
// and rotation synthesis components. Zero value fails validate() closed.
pub struct ErrorBudget {
pub:
	total     f64
	logical   f64
	t_states  f64
	rotations f64
}

// validate checks finiteness, positivity, total < 1.0, and logical + t_states + rotations <= total.
pub fn (b ErrorBudget) validate() ! {
	if !math.is_finite(b.total) || !math.is_finite(b.logical) || !math.is_finite(b.t_states)
		|| !math.is_finite(b.rotations) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'error budget contains non-finite parameter')
	}
	if b.total <= 0.0 || b.total >= 1.0 || b.logical <= 0.0 || b.t_states <= 0.0
		|| b.rotations <= 0.0 {
		return errors.new_literal(err_invalid_budget, .invalid_input, 'error budget components must be positive with total < 1.0')
	}
	if b.logical + b.t_states + b.rotations > b.total {
		return errors.new_literal(err_invalid_budget, .invalid_input, 'error budget components exceed total budget')
	}
}

// PhysicalModel specifies QEC scheme, physical error rate p < p_th, cycle time,
// and magic-state factory overheads. Zero value fails validate() closed.
pub struct PhysicalModel {
pub:
	scheme                     QecScheme
	physical_error_rate        f64
	threshold_error_rate       f64
	cycle_time_ns              u64
	prefactor                  f64
	magic_state_factory_qubits u64
	magic_state_factory_cycles u64
}

// validate verifies below-threshold physics (0 < physical_error_rate < threshold_error_rate < 1)
// and positive finite model parameters.
pub fn (m PhysicalModel) validate() ! {
	if m.scheme == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'QEC scheme is unset')
	}
	if !math.is_finite(m.physical_error_rate) || !math.is_finite(m.threshold_error_rate)
		|| !math.is_finite(m.prefactor) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'physical model contains non-finite parameter')
	}
	if m.threshold_error_rate <= 0.0 || m.threshold_error_rate >= 1.0
		|| m.physical_error_rate <= 0.0 || m.physical_error_rate >= 1.0 || m.prefactor <= 0.0
		|| m.cycle_time_ns == 0 || m.magic_state_factory_qubits == 0
		|| m.magic_state_factory_cycles == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid physical model parameter')
	}
	if m.physical_error_rate >= m.threshold_error_rate {
		return errors.new_literal(err_above_threshold, .conflict, 'physical error rate is at or above QEC threshold')
	}
}

// AssumptionsConfig supplies versioned reproducible modeling factors and sensitivity delta.
// Zero value fails validate() closed.
pub struct AssumptionsConfig {
pub:
	version                   string
	rotation_synthesis_factor f64
	routing_overhead_factor   f64
	sensitivity_delta_rel     f64
}

// validate verifies non-empty version, positive synthesis/routing factors, and delta in (0, 0.5).
pub fn (c AssumptionsConfig) validate() ! {
	if !math.is_finite(c.rotation_synthesis_factor) || !math.is_finite(c.routing_overhead_factor)
		|| !math.is_finite(c.sensitivity_delta_rel) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'assumptions config contains non-finite parameter')
	}
	if c.version == '' || c.rotation_synthesis_factor <= 0.0
		|| c.routing_overhead_factor < 1.0 || c.sensitivity_delta_rel <= 0.0
		|| c.sensitivity_delta_rel >= 0.5 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid assumptions configuration')
	}
}

// Assumptions holds owned versioned modeling assumptions for reproducible resource estimation.
// Single owner; call destroy() idempotently under -gc none.
pub struct Assumptions {
	initialized bool
mut:
	ver        string
	rot_factor f64
	route_mult f64
	sens_delta f64
}

// new_assumptions validates cfg and clones its version label into an owned Assumptions value.
pub fn new_assumptions(cfg AssumptionsConfig) !Assumptions {
	cfg.validate()!
	return Assumptions{
		initialized: true
		ver:         cfg.version.clone()
		rot_factor:  cfg.rotation_synthesis_factor
		route_mult:  cfg.routing_overhead_factor
		sens_delta:  cfg.sensitivity_delta_rel
	}
}

// is_valid reports whether a is initialized and not destroyed.
pub fn (a &Assumptions) is_valid() bool {
	return a.initialized
}

// version returns a borrowed view of the assumptions schema/model version label.
pub fn (a &Assumptions) version() string {
	return a.ver
}

// rotation_synthesis_factor returns the T-gate multiplier per arbitrary rotation synthesis.
pub fn (a &Assumptions) rotation_synthesis_factor() f64 {
	return a.rot_factor
}

// routing_overhead_factor returns the lattice-surgery/routing qubit multiplier (>= 1.0).
pub fn (a &Assumptions) routing_overhead_factor() f64 {
	return a.route_mult
}

// sensitivity_delta_rel returns the relative error-rate perturbation used for interval bounds.
pub fn (a &Assumptions) sensitivity_delta_rel() f64 {
	return a.sens_delta
}

// validate checks that a is initialized and all parameters remain valid.
pub fn (a &Assumptions) validate() ! {
	if !a.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'assumptions are uninitialized')
	}
	if !math.is_finite(a.rot_factor) || !math.is_finite(a.route_mult)
		|| !math.is_finite(a.sens_delta) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'assumptions contain non-finite parameter')
	}
	if a.ver == '' || a.rot_factor <= 0.0 || a.route_mult < 1.0 || a.sens_delta <= 0.0
		|| a.sens_delta >= 0.5 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid assumptions state')
	}
}

// destroy releases owned assumption strings idempotently under -gc none.
pub fn (mut a Assumptions) destroy() {
	if a.ver != '' {
		unsafe { a.ver.free() }
	}
	a = Assumptions{}
}

// ResourceInterval reports an ordered conditional estimate interval (low <= nominal <= high).
// Pure value type with zero heap allocations.
pub struct ResourceInterval {
	ready bool
pub:
	low     f64
	nominal f64
	high    f64
}

// is_valid reports whether ri is initialized with finite low <= nominal <= high.
pub fn (ri ResourceInterval) is_valid() bool {
	return ri.ready && math.is_finite(ri.low) && math.is_finite(ri.nominal)
		&& math.is_finite(ri.high) && ri.low <= ri.nominal && ri.nominal <= ri.high
}

// Estimate owns the conditional fault-tolerant physical resource report and sensitivity.
// Single owner; call destroy() idempotently under -gc none.
pub struct Estimate {
	initialized bool
pub:
	code_distance               int
	logical_qubits              int
	physical_qubits_per_logical u64
	total_t_states              u64
	physical_qubits             ResourceInterval
	runtime_ns                  ResourceInterval
	physical_qubit_cost         resources.Cost
	sensitivity_d_qubits_dp     f64
mut:
	assump_ver string
}

// is_valid reports whether e is initialized and not destroyed.
pub fn (e &Estimate) is_valid() bool {
	return e.initialized && e.code_distance >= 3
}

// assumptions_version returns a borrowed view of the Assumptions version used to compute e.
pub fn (e &Estimate) assumptions_version() string {
	return e.assump_ver
}

// destroy releases owned estimate metadata idempotently under -gc none.
pub fn (mut e Estimate) destroy() {
	if e.assump_ver != '' {
		unsafe { e.assump_ver.free() }
	}
	e = Estimate{}
}

// Double-double scaled positive number (hi + lo) * 2^exp with hi in [0.5, 1.0)
// for overflow-free, underflow-free 106-bit arithmetic across full binary64/u64 ranges.
struct ScaledDd {
	hi  f64
	lo  f64
	exp i64
}

fn est_two_sum(a f64, b f64) (f64, f64) {
	s := a + b
	bb := s - a
	e := (a - (s - bb)) + (b - bb)
	return s, e
}

fn est_quick_two_sum(a f64, b f64) (f64, f64) {
	s := a + b
	e := b - (s - a)
	return s, e
}

fn est_two_prod(a f64, b f64) (f64, f64) {
	p := a * b
	splitter := 134217729.0
	ca := splitter * a
	ah := ca - (ca - a)
	al := a - ah
	cb := splitter * b
	bh := cb - (cb - b)
	bl := b - bh
	err := ((ah * bh - p) + ah * bl + al * bh) + al * bl
	return p, err
}

fn est_dd_add(ah f64, al f64, bh f64, bl f64) (f64, f64) {
	s1, s2 := est_two_sum(ah, bh)
	t1, t2 := est_two_sum(al, bl)
	c := s2 + t1
	vh, vl := est_quick_two_sum(s1, c)
	w := vl + t2
	return est_quick_two_sum(vh, w)
}

fn est_dd_mul(ah f64, al f64, bh f64, bl f64) (f64, f64) {
	p1, p2 := est_two_prod(ah, bh)
	q := p2 + (ah * bl + al * bh)
	return est_quick_two_sum(p1, q)
}

fn est_dd_div(ah f64, al f64, bh f64, bl f64) (f64, f64) {
	q1 := ah / bh
	ph, pl := est_dd_mul(q1, 0.0, bh, bl)
	rh, rl := est_dd_add(ah, al, -ph, -pl)
	q2 := (rh + rl) / bh
	s1, s2 := est_quick_two_sum(q1, q2)
	ph2, pl2 := est_dd_mul(s1, s2, bh, bl)
	rh2, rl2 := est_dd_add(ah, al, -ph2, -pl2)
	q3 := (rh2 + rl2) / bh
	return est_dd_add(s1, s2, q3, 0.0)
}

fn scaled_dd_norm(hi f64, lo f64, exp i64) ScaledDd {
	nh, nl := est_quick_two_sum(hi, lo)
	fh, e := math.frexp(nh)
	fl := math.ldexp(nl, -e)
	return ScaledDd{
		hi:  fh
		lo:  fl
		exp: exp + i64(e)
	}
}

fn scaled_dd_from_f64(x f64) ScaledDd {
	f, e := math.frexp(x)
	return ScaledDd{
		hi:  f
		lo:  0.0
		exp: i64(e)
	}
}

fn scaled_dd_from_u64(n u64) ScaledDd {
	// Exact lossless 64-bit representation via 32-bit high/low split.
	hi_u := f64(n >> 32) * 4294967296.0
	lo_u := f64(n & u64(0xffffffff))
	h, l := est_two_sum(hi_u, lo_u)
	return scaled_dd_norm(h, l, 0)
}

fn (a ScaledDd) mul(b ScaledDd) ScaledDd {
	mh, ml := est_dd_mul(a.hi, a.lo, b.hi, b.lo)
	return scaled_dd_norm(mh, ml, a.exp + b.exp)
}

fn (a ScaledDd) div(b ScaledDd) ScaledDd {
	qh, ql := est_dd_div(a.hi, a.lo, b.hi, b.lo)
	return scaled_dd_norm(qh, ql, a.exp - b.exp)
}

fn (a ScaledDd) le(b ScaledDd) bool {
	if a.exp != b.exp {
		return a.exp < b.exp
	}
	if a.hi != b.hi {
		return a.hi < b.hi
	}
	return a.lo <= b.lo
}

// 106-bit log2(x) for positive ScaledDd x using atanh series on [sqrt(0.5), sqrt(2)].
fn (x ScaledDd) log2_dd() (f64, f64) {
	// ln(2) to 106 bits.
	ln2_hi := 6.93147180559945309417e-01
	ln2_lo := 2.31904681384629955842e-17
	mut mh := x.hi
	mut ml := x.lo
	mut e := x.exp
	if mh < 0.7071067811865475 {
		mh *= 2.0
		ml *= 2.0
		e--
	}
	// u = (m - 1) / (m + 1), |u| <= 3 - 2*sqrt(2) ~= 0.1716
	num_h, num_l := est_dd_add(mh, ml, -1.0, 0.0)
	den_h, den_l := est_dd_add(mh, ml, 1.0, 0.0)
	uh, ul := est_dd_div(num_h, num_l, den_h, den_l)
	u2h, u2l := est_dd_mul(uh, ul, uh, ul)
	mut term_h := uh
	mut term_l := ul
	mut sum_h := uh
	mut sum_l := ul
	for k := 1; k <= 20; k++ {
		term_h, term_l = est_dd_mul(term_h, term_l, u2h, u2l)
		div_h, div_l := est_dd_div(term_h, term_l, f64(2 * k + 1), 0.0)
		sum_h, sum_l = est_dd_add(sum_h, sum_l, div_h, div_l)
	}
	// ln(m) = 2 * sum; log2(m) = ln(m) / ln(2)
	l2m_h, l2m_l := est_dd_div(2.0 * sum_h, 2.0 * sum_l, ln2_hi, ln2_lo)
	return est_dd_add(f64(e), 0.0, l2m_h, l2m_l)
}

fn dd_ceil_to_u64(sh f64, sl f64) !u64 {
	if !math.is_finite(sh) || !math.is_finite(sl) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'non-finite resource value')
	}
	if sh < 0.0 || (sh == 0.0 && sl <= 0.0) {
		return u64(0)
	}
	if sh > 18446744073709551616.0 {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'resource value exceeds u64 range')
	}
	if sh == 18446744073709551616.0 {
		c_lo := i64(math.ceil(sl))
		if c_lo >= 0 {
			return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'resource value exceeds u64 range')
		}
		return max_u64 - u64(-c_lo - 1)
	}
	hi_int := math.floor(sh)
	base := checked_f64_to_u64(hi_int)!
	if sh > hi_int {
		return checked_add_u64(base, 1)
	}
	c_lo := i64(math.ceil(sl))
	if c_lo >= 0 {
		return checked_add_u64(base, u64(c_lo))
	}
	sub := u64(-c_lo)
	if sub > base {
		return u64(0)
	}
	return base - sub
}

fn exact_per_rot_t_states(rot_count u64, budget f64, rot_factor f64) !u64 {
	c_sd := scaled_dd_from_u64(rot_count)
	b_sd := scaled_dd_from_f64(budget)
	ratio := c_sd.div(b_sd)
	two := scaled_dd_from_f64(2.0)
	mut l2h := 1.0
	mut l2l := 0.0
	if !ratio.le(two) {
		l2h, l2l = ratio.log2_dd()
	}
	rf_sd := scaled_dd_from_f64(rot_factor)
	ph, pl := est_dd_mul(rf_sd.hi, rf_sd.lo, l2h, l2l)
	scaled_h := math.ldexp(ph, int(rf_sd.exp))
	scaled_l := math.ldexp(pl, int(rf_sd.exp))
	if !math.is_finite(scaled_h) || !math.is_finite(scaled_l) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'rotation synthesis count overflow')
	}
	sh, sl := est_quick_two_sum(scaled_h, scaled_l)
	return dd_ceil_to_u64(sh, sl)
}

fn f64_to_dyadic(x f64) (u64, i64) {
	f, e := math.frexp(x)
	return u64(math.ldexp(f, 53)), i64(e) - 53
}

fn big_from_u64(v u64) []u32 {
	mut out := []u32{cap: 2}
	unsafe { out.flags.set(.noslices) }
	if v == 0 {
		return out
	}
	out << u32(v & u64(0xffffffff))
	hi := u32(v >> 32)
	if hi != 0 {
		out << hi
	}
	return out
}

fn big_mul(a []u32, b []u32) []u32 {
	if a.len == 0 || b.len == 0 {
		mut z := []u32{}
		unsafe { z.flags.set(.noslices) }
		return z
	}
	mut out := []u32{len: a.len + b.len}
	unsafe { out.flags.set(.noslices) }
	for i in 0 .. a.len {
		mut carry := u64(0)
		ai := u64(a[i])
		for j in 0 .. b.len {
			prod := ai * u64(b[j]) + u64(out[i + j]) + carry
			out[i + j] = u32(prod & u64(0xffffffff))
			carry = prod >> 32
		}
		out[i + b.len] = u32(carry)
	}
	mut trimmed := out.len
	for trimmed > 0 && out[trimmed - 1] == 0 {
		trimmed--
	}
	out.trim(trimmed)
	return out
}

fn big_pow_u64(base_v u64, exp_in int) []u32 {
	mut base := big_from_u64(base_v)
	mut res := big_from_u64(1)
	mut e := exp_in
	for e > 0 {
		if (e & 1) == 1 {
			next_res := big_mul(res, base)
			unsafe {
				res.free()
				res = next_res
			}
		}
		e >>= 1
		if e > 0 {
			next_base := big_mul(base, base)
			unsafe {
				base.free()
				base = next_base
			}
		}
	}
	unsafe { base.free() }
	return res
}

fn big_bit_len(a []u32) i64 {
	mut i := a.len - 1
	for i >= 0 && a[i] == 0 {
		i--
	}
	if i < 0 {
		return 0
	}
	mut top := a[i]
	mut bits := i64(i) * 32
	for top > 0 {
		bits++
		top >>= 1
	}
	return bits
}

fn big_get_bit(a []u32, pos i64) u32 {
	if pos < 0 {
		return 0
	}
	limb := int(pos / 32)
	if limb >= a.len {
		return 0
	}
	return (a[limb] >> u32(pos % 32)) & 1
}

// Exact comparison of a * 2^ea <= b * 2^eb with zero rounding error.
fn big_le_shifted(a []u32, ea i64, b []u32, eb i64) bool {
	la := big_bit_len(a)
	lb := big_bit_len(b)
	if la == 0 {
		return true
	}
	if lb == 0 {
		return false
	}
	top_a := la + ea
	top_b := lb + eb
	if top_a != top_b {
		return top_a < top_b
	}
	min_pos := if ea < eb { ea } else { eb }
	mut pos := top_a - 1
	for pos >= min_pos {
		ba := big_get_bit(a, pos - ea)
		bb := big_get_bit(b, pos - eb)
		if ba != bb {
			return ba < bb
		}
		pos--
	}
	return true
}

fn eval_at_p_exact_le(logical_qubits u64, total_cycles u64, d u64, prefactor f64, p f64, p_th f64, budget_logical f64, exp int) bool {
	pm, pe := f64_to_dyadic(p)
	tm, te := f64_to_dyadic(p_th)
	fm, fe := f64_to_dyadic(prefactor)
	bm, be := f64_to_dyadic(budget_logical)

	mut lhs := big_from_u64(logical_qubits)
	defer {
		unsafe { lhs.free() }
	}
	mut c_b := big_from_u64(total_cycles)
	mut t1 := big_mul(lhs, c_b)
	unsafe {
		c_b.free()
		lhs.free()
		lhs = t1
	}
	mut d_b := big_from_u64(d)
	t1 = big_mul(lhs, d_b)
	unsafe {
		d_b.free()
		lhs.free()
		lhs = t1
	}
	mut f_b := big_from_u64(fm)
	t1 = big_mul(lhs, f_b)
	unsafe {
		f_b.free()
		lhs.free()
		lhs = t1
	}
	mut p_pow := big_pow_u64(pm, exp)
	t1 = big_mul(lhs, p_pow)
	unsafe {
		p_pow.free()
		lhs.free()
		lhs = t1
	}

	mut bm_b := big_from_u64(bm)
	mut th_pow := big_pow_u64(tm, exp)
	mut rhs := big_mul(bm_b, th_pow)
	unsafe {
		bm_b.free()
		th_pow.free()
	}
	defer {
		unsafe { rhs.free() }
	}
	return big_le_shifted(lhs, fe + pe * i64(exp), rhs, be + te * i64(exp))
}

fn scaled_dd_near_equal(a ScaledDd, b ScaledDd) bool {
	if a.exp != b.exp {
		if a.exp + 1 == b.exp {
			return math.abs(a.hi * 0.5 - b.hi) <= 1e-12
		}
		if b.exp + 1 == a.exp {
			return math.abs(a.hi - b.hi * 0.5) <= 1e-12
		}
		return false
	}
	return math.abs(a.hi - b.hi) <= 1e-12
}

fn exact_factory_rounds(count u64, budget f64) !u64 {
	c_sd := scaled_dd_from_u64(count)
	b_sd := scaled_dd_from_f64(budget)
	ratio := c_sd.div(b_sd)
	exp_diff := c_sd.exp - b_sd.exp
	l2h, _ := ratio.log2_dd()
	if !math.is_finite(l2h) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'non-finite factory rounds')
	}
	mut k := i64(math.max(1.0, math.ceil(l2h / 4.0)))
	for k > 1 {
		bound_prev := ScaledDd{
			hi:  b_sd.hi
			lo:  b_sd.lo
			exp: b_sd.exp + 4 * (k - 1)
		}
		if c_sd.le(bound_prev) {
			k--
		} else {
			break
		}
	}
	for {
		bound := ScaledDd{
			hi:  b_sd.hi
			lo:  b_sd.lo
			exp: b_sd.exp + 4 * k
		}
		if c_sd.le(bound) {
			break
		}
		k++
		if k > exp_diff + 1024 && k > 4096 {
			return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'factory rounds overflow')
		}
	}
	return u64(k)
}

fn eval_at_p(p f64, logical LogicalResources, budget ErrorBudget, model PhysicalModel, assumptions &Assumptions, total_cycles u64, sub_rounds u64, factory_qubits u64) !(int, u64, f64, f64) {
	mut chosen_d := 0
	if p == 0.0 {
		chosen_d = 3
	} else {
		base_sd := scaled_dd_from_u64(u64(logical.logical_qubits)).mul(scaled_dd_from_u64(total_cycles)).mul(scaled_dd_from_f64(model.prefactor))
		p_sd := scaled_dd_from_f64(p)
		th_sd := scaled_dd_from_f64(model.threshold_error_rate)
		budget_sd := scaled_dd_from_f64(budget.logical)
		mut p_pow := p_sd.mul(p_sd)
		mut th_pow := th_sd.mul(th_sd)
		for d := 3; d <= max_code_distance; d += 2 {
			exp := (d + 1) / 2
			lhs_sd := base_sd.mul(scaled_dd_from_u64(u64(d))).mul(p_pow)
			rhs_sd := budget_sd.mul(th_pow)
			if !math.is_finite(lhs_sd.hi) || !math.is_finite(lhs_sd.lo)
				|| !math.is_finite(rhs_sd.hi) || !math.is_finite(rhs_sd.lo) {
				return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'logical error estimate overflow')
			}
			accepted := if scaled_dd_near_equal(lhs_sd, rhs_sd) {
				eval_at_p_exact_le(u64(logical.logical_qubits), total_cycles, u64(d),
					model.prefactor, p, model.threshold_error_rate, budget.logical, exp)
			} else {
				lhs_sd.le(rhs_sd)
			}
			if accepted {
				chosen_d = d
				break
			}
			p_pow = p_pow.mul(p_sd)
			th_pow = th_pow.mul(th_sd)
		}
	}
	if chosen_d == 0 {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'required code distance exceeds max_code_distance')
	}
	d_u := u64(chosen_d)
	phys_per_logical := if model.scheme == .floquet_honeycomb {
		u64(4) * d_u * d_u
	} else {
		u64(2) * d_u * d_u
	}
	total_phys := math.ceil(f64(logical.logical_qubits) * f64(phys_per_logical) * assumptions.route_mult) + f64(factory_qubits)
	runtime_ns := f64(total_cycles) * f64(d_u) * f64(sub_rounds) * f64(model.cycle_time_ns)
	if !math.is_finite(total_phys) || !math.is_finite(runtime_ns) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'resource estimate overflow')
	}
	return chosen_d, phys_per_logical, total_phys, runtime_ns
}

// estimate_resources computes a conditional fault-tolerant Estimate from logical resources,
// error budget, below-threshold physical model, and versioned assumptions.
pub fn estimate_resources(logical LogicalResources, budget ErrorBudget, model PhysicalModel, assumptions &Assumptions) !Estimate {
	logical.validate()!
	budget.validate()!
	model.validate()!
	assumptions.validate()!

	mut rot_t_states := u64(0)
	if logical.rotation_count > 0 {
		per_rot := exact_per_rot_t_states(logical.rotation_count, budget.rotations,
			assumptions.rot_factor)!
		rot_t_states = checked_mul_u64(logical.rotation_count, per_rot)!
	}
	total_t_states := checked_add_u64(logical.t_count, rot_t_states)!

	mut factory_qubits := u64(0)
	mut factory_cycles := u64(0)
	if total_t_states > 0 {
		factory_rounds := exact_factory_rounds(total_t_states, budget.t_states)!
		factory_qubits = checked_mul_u64(model.magic_state_factory_qubits, factory_rounds)!
		factory_cycles = checked_mul_u64(model.magic_state_factory_cycles, factory_rounds)!
	}

	base_cycles := if logical.total_depth > 0 { logical.total_depth } else { u64(1) }
	total_cycles := checked_add_u64(base_cycles, factory_cycles)!
	sub_rounds := if model.scheme == .floquet_honeycomb { u64(3) } else { u64(1) }

	p := model.physical_error_rate
	p_th := model.threshold_error_rate
	delta := assumptions.sens_delta
	p_low := p * (1.0 - delta)
	p_high := if p * (1.0 + delta) < p_th {
		p * (1.0 + delta)
	} else {
		p + 0.5 * (p_th - p)
	}

	_, _, q_low, rt_low := eval_at_p(p_low, logical, budget, model, assumptions, total_cycles,
		sub_rounds, factory_qubits)!
	d_nom, ppl_nom, q_nom, rt_nom := eval_at_p(p, logical, budget, model, assumptions,
		total_cycles, sub_rounds, factory_qubits)!
	_, _, q_high, rt_high := eval_at_p(p_high, logical, budget, model, assumptions, total_cycles,
		sub_rounds, factory_qubits)!

	phys_low := math.min(q_low, q_nom)
	phys_high := math.max(q_high, q_nom)
	rt_l := math.min(rt_low, rt_nom)
	rt_h := math.max(rt_high, rt_nom)
	dp := p_high - p_low
	sens := if dp > 0.0 { (phys_high - phys_low) / dp } else { 0.0 }
	if !math.is_finite(sens) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'non-finite sensitivity')
	}
	cost_u64 := checked_f64_to_u64(q_nom)!
	physical_qubit_cost := resources.estimated_cost(cost_u64)

	return Estimate{
		initialized:                 true
		code_distance:               d_nom
		logical_qubits:              logical.logical_qubits
		physical_qubits_per_logical: ppl_nom
		total_t_states:              total_t_states
		physical_qubits:             ResourceInterval{
			ready:   true
			low:     phys_low
			nominal: q_nom
			high:    phys_high
		}
		runtime_ns:                  ResourceInterval{
			ready:   true
			low:     rt_l
			nominal: rt_nom
			high:    rt_h
		}
		physical_qubit_cost:         physical_qubit_cost
		sensitivity_d_qubits_dp:     sens
		assump_ver:                  assumptions.ver.clone()
	}
}

// estimate_circuit extracts LogicalResources from c and runs estimate_resources.
pub fn estimate_circuit(c &quantum.Circuit, budget ErrorBudget, model PhysicalModel, assumptions &Assumptions) !Estimate {
	logical := extract_logical_resources(c)!
	return estimate_resources(logical, budget, model, assumptions)
}
