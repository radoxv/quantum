// Opt-in versioned Walker-Vose O(1) alias sampler for terminal Born distributions.
module sim

import base.errors
import kernels.numeric
import kernels.random
import math
import memory
import quantum

// SampleMethod selects the terminal-Z Born sampling algorithm.
// Zero value .unset fails closed. SimulatorConfig defaults to .cdf_binary_v1
// to preserve bit-exact seeded shot sequences.
pub enum SampleMethod {
	unset
	cdf_binary_v1
	alias_vose_v1
}

// AliasTable stores an O(N) Walker-Vose alias table for O(1) discrete Born draws.
// Single owner; call destroy() idempotently under -gc none.
pub struct AliasTable {
	n_outcomes  int
	pow2_shift  u64
	is_pow2     bool
	initialized bool
mut:
	prob  []f64
	alias []u32
}

fn two_sum(a f64, b f64) (f64, f64) {
	s := a + b
	bb := s - a
	e := (a - (s - bb)) + (b - bb)
	return s, e
}

// new_alias_table validates non-negative finite weights with positive sum and builds
// an O(N) Walker-Vose alias table (SoA layout: prob []f64 + alias []u32) using
// compensated donor residual updates to keep reconstructed mass error within 1e-13
// even under adversarial repeated donor absorption.
pub fn new_alias_table(probs []f64) !AliasTable {
	n := probs.len
	if n <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'alias table requires at least one outcome')
	}
	if u64(n) > u64(max_u32) || !memory.check_array_metadata_cap(n, u64(sizeof(f64)))
		|| !memory.check_array_metadata_cap(n, u64(sizeof(u32))) {
		return errors.new_literal(err_overflow, .invalid_input, 'alias table length exceeds representable capacity')
	}
	for i in 0 .. n {
		p := probs[i]
		if !math.is_finite(p) || p < 0.0 {
			return errors.new_literal(err_invalid_config, .invalid_input, 'alias table probability must be finite and non-negative')
		}
	}
	total := numeric.sum_compensated(probs, .reject) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'non-finite probability sum in alias table')
	}
	if !math.is_finite(total) || total <= 0.0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'alias table probability sum must be strictly positive')
	}
	nf := f64(n)
	scale := nf / total
	use_scale := math.is_finite(scale) && scale > 0.0

	mut prob := []f64{len: n}
	prob.flags.set(.noslices)
	mut alias := []u32{len: n}
	alias.flags.set(.noslices)
	mut ok := false
	defer {
		if !ok {
			unsafe {
				prob.free()
				alias.free()
			}
		}
	}
	mut comp := []f64{len: n}
	comp.flags.set(.noslices)
	defer {
		unsafe {
			comp.free()
		}
	}
	mut work := []u32{len: n}
	work.flags.set(.noslices)
	defer {
		unsafe {
			work.free()
		}
	}

	// Single dual-stack worklist: small grows upward [0, s_top), large grows downward [l_top, n).
	mut s_top := 0
	mut l_top := n
	mut first_pos := -1
	for i in 0 .. n {
		if first_pos == -1 && probs[i] > 0.0 {
			first_pos = i
		}
		scaled := if use_scale { probs[i] * scale } else { (probs[i] / total) * nf }
		if !math.is_finite(scaled) || scaled < 0.0 {
			return errors.new_literal(err_invalid_config, .invalid_input, 'scaled alias probability overflowed')
		}
		prob[i] = scaled
		alias[i] = u32(i)
		if scaled < 1.0 {
			work[s_top] = u32(i)
			s_top++
		} else {
			l_top--
			work[l_top] = u32(i)
		}
	}
	if first_pos == -1 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'alias table probability sum must be strictly positive')
	}
	for s_top > 0 && l_top < n {
		s_top--
		s := int(work[s_top])
		l := int(work[l_top])
		l_top++
		mut ps := prob[s] + comp[s]
		if !math.is_finite(ps) {
			return errors.new_literal(err_invalid_config, .invalid_input, 'non-finite threshold during alias table construction')
		}
		if ps < 0.0 {
			ps = 0.0
		} else if ps > 1.0 {
			ps = 1.0
		}
		prob[s] = ps
		comp[s] = 0.0
		alias[s] = u32(l)
		// Error-free compensated update: (prob[l], comp[l]) += (ps - 1.0).
		s1, e1 := two_sum(prob[l], -1.0)
		s2, e2 := two_sum(s1, ps)
		c_acc := comp[l] + e1 + e2
		rem_hi, rem_lo := two_sum(s2, c_acc)
		if !math.is_finite(rem_hi) || !math.is_finite(rem_lo) {
			return errors.new_literal(err_invalid_config, .invalid_input, 'non-finite residual during alias table construction')
		}
		if rem_hi + rem_lo < 0.0 {
			prob[l] = 0.0
			comp[l] = 0.0
		} else {
			prob[l] = rem_hi
			comp[l] = rem_lo
		}
		if prob[l] + comp[l] < 1.0 {
			work[s_top] = u32(l)
			s_top++
		} else {
			l_top--
			work[l_top] = u32(l)
		}
	}
	for l_top < n {
		idx := int(work[l_top])
		l_top++
		prob[idx] = 1.0
		alias[idx] = u32(idx)
	}
	for s_top > 0 {
		s_top--
		idx := int(work[s_top])
		if probs[idx] == 0.0 {
			prob[idx] = 0.0
			alias[idx] = u32(first_pos)
		} else {
			prob[idx] = 1.0
			alias[idx] = u32(idx)
		}
	}
	for i in 0 .. n {
		if prob[i] < 0.0 {
			prob[i] = 0.0
		} else if prob[i] > 1.0 {
			prob[i] = 1.0
		}
	}

	is_pow2 := (n & (n - 1)) == 0
	mut bits := u64(0)
	if is_pow2 {
		mut tmp := n
		for tmp > 1 {
			tmp >>= 1
			bits++
		}
	}
	ok = true
	return AliasTable{
		n_outcomes:  n
		pow2_shift:  if is_pow2 && bits > 0 { 64 - bits } else { 0 }
		is_pow2:     is_pow2
		initialized: true
		prob:        prob
		alias:       alias
	}
}

// is_valid reports whether t is initialized and not destroyed.
pub fn (t &AliasTable) is_valid() bool {
	return t.initialized && t.n_outcomes > 0
		&& t.prob.len == t.n_outcomes && t.alias.len == t.n_outcomes
}

// len returns the number of discrete outcomes N in t.
pub fn (t &AliasTable) len() int {
	return t.n_outcomes
}

// bucket_prob returns the primary threshold prob[index] in [0.0, 1.0].
pub fn (t &AliasTable) bucket_prob(index int) !f64 {
	if !t.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized alias table')
	}
	if index < 0 || index >= t.n_outcomes {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'alias table index out of bounds')
	}
	return t.prob[index]
}

// bucket_alias returns the fallback outcome index alias[index] in 0..len()-1.
pub fn (t &AliasTable) bucket_alias(index int) !int {
	if !t.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized alias table')
	}
	if index < 0 || index >= t.n_outcomes {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'alias table index out of bounds')
	}
	return int(t.alias[index])
}

@[direct_array_access]
fn (t &AliasTable) sample_index_unchecked(mut rng random.Rng) !int {
	if t.n_outcomes <= 0 || t.prob.len < t.n_outcomes || t.alias.len < t.n_outcomes {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized alias table')
	}
	if t.n_outcomes == 1 {
		_ = rng.next_u64() or {
			errors.destroy_error(err)
			return errors.new_literal(err_invalid_config, .invalid_input, 'rng failure during alias sampling')
		}
		return 0
	}
	mut col := 0
	if t.is_pow2 && t.pow2_shift > 0 && t.pow2_shift < 64 {
		r := rng.next_u64() or {
			errors.destroy_error(err)
			return errors.new_literal(err_invalid_config, .invalid_input, 'rng failure during alias sampling')
		}
		col = int(r >> t.pow2_shift)
	} else {
		c_u64 := rng.next_u64_bounded(u64(t.n_outcomes)) or {
			errors.destroy_error(err)
			return errors.new_literal(err_invalid_config, .invalid_input, 'rng failure during alias sampling')
		}
		col = int(c_u64)
	}
	if col < 0 || col >= t.n_outcomes {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'alias column index out of bounds')
	}
	u := rng.next_f64_unit() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'rng failure during alias sampling')
	}
	return if u < t.prob[col] { col } else { int(t.alias[col]) }
}

// sample_index draws one outcome index in 0..len()-1 in O(1) time using rng.
pub fn (t &AliasTable) sample_index(mut rng random.Rng) !int {
	if !t.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized alias table')
	}
	if !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rng')
	}
	return t.sample_index_unchecked(mut rng)
}

// sample_into validates t, rng, and non-empty dst before writing, then draws dst.len
// outcome indices into caller dst in O(dst.len) time.
pub fn (t &AliasTable) sample_into(mut dst []int, mut rng random.Rng) !int {
	if !t.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized alias table')
	}
	if !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rng')
	}
	if dst.len == 0 {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer must be non-empty')
	}
	for i in 0 .. dst.len {
		dst[i] = t.sample_index_unchecked(mut rng)!
	}
	return dst.len
}

// destroy releases owned probability and alias arrays idempotently under -gc none.
pub fn (mut t AliasTable) destroy() {
	if t.initialized {
		unsafe {
			t.prob.free()
			t.alias.free()
		}
	}
	t = AliasTable{}
}

struct TerminalMeasurePair {
	q0   int
	cbit int
}

struct TerminalMeasurePlan {
	is_identity bool
mut:
	pairs []TerminalMeasurePair
}

fn (mut mp TerminalMeasurePlan) destroy() {
	unsafe {
		mp.pairs.free()
	}
	mp = TerminalMeasurePlan{}
}

fn extract_terminal_measures(c &quantum.Circuit) !TerminalMeasurePlan {
	n_ops := c.op_count()
	mut count := 0
	for i in 0 .. n_ops {
		op := c.op_at(i) or { return map_quantum_error(err) }
		if op.kind == .measure {
			count++
		}
	}
	mut pairs := []TerminalMeasurePair{cap: count}
	pairs.flags.set(.noslices)
	mut ok := false
	defer {
		if !ok {
			unsafe {
				pairs.free()
			}
		}
	}
	for i in 0 .. n_ops {
		op := c.op_at(i) or { return map_quantum_error(err) }
		if op.kind == .measure {
			pairs << TerminalMeasurePair{
				q0:   op.q0
				cbit: op.cbit
			}
		}
	}
	nq := c.num_qubits()
	nc := c.num_cbits()
	mut is_identity := pairs.len == nq && nc == nq
	if is_identity {
		for k in 0 .. nq {
			if pairs[k].q0 != k || pairs[k].cbit != k {
				is_identity = false
				break
			}
		}
	}
	ok = true
	return TerminalMeasurePlan{
		is_identity: is_identity
		pairs:       pairs
	}
}

fn project_terminal_bitstring(idx int, pairs []TerminalMeasurePair, is_identity bool) u64 {
	if is_identity {
		return u64(idx)
	}
	mut bs := u64(0)
	uidx := u64(idx)
	for i in 0 .. pairs.len {
		p := pairs[i]
		bit := (uidx >> u64(p.q0)) & 1
		if bit == 1 {
			bs |= (u64(1) << u64(p.cbit))
		} else {
			bs &= ~(u64(1) << u64(p.cbit))
		}
	}
	return bs
}

fn build_measurement_summary_from_hist(n_cbits int, shots int, seed u64, hist []u64) MeasurementSummary {
	mut uniq := 0
	for i in 0 .. hist.len {
		if hist[i] > 0 {
			uniq++
		}
	}
	mut outcomes := []OutcomeCount{cap: uniq}
	outcomes.flags.set(.noslices)
	for i in 0 .. hist.len {
		cnt := hist[i]
		if cnt > 0 {
			outcomes << OutcomeCount{
				bitstring: u64(i)
				count:     cnt
			}
		}
	}
	return MeasurementSummary{
		n_cbits:     n_cbits
		n_shots:     u64(shots)
		rng_seed:    seed
		initialized: true
		outcomes:    outcomes
	}
}
