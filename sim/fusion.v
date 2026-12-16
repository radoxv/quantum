// Local opt-in 1-qubit and 2-qubit gate fusion for noiseless StateVector sweeps.
module sim

import base.errors
import kernels.random
import memory
import quantum

// FusionMode selects opt-in local gate fusion for noiseless StateVector sweeps.
// Zero value .unset fails closed. SimulatorConfig defaults to .disabled for
// bit-exact unfused execution with zero ULP drift.
pub enum FusionMode {
	unset
	disabled
	local_1q
	local_2q
}

enum FusedBlockKind {
	dead
	raw_op
	fused_1q
	fused_2q
}

struct FusedBlock {
mut:
	kind       FusedBlockKind
	q0         int
	q1         int
	mat_offset int
	gate_count int
	op         quantum.Operation
}

// FusedPlan holds a dependency-preserving local gate fusion schedule for a validated Circuit.
// Single owner; call destroy() idempotently under -gc none.
pub struct FusedPlan {
	n_qubits      int
	n_cbits       int
	orig_op_count int
	fusion_mode   FusionMode
	initialized   bool
mut:
	blocks []FusedBlock
	mats   []quantum.Complex
}

// is_valid reports whether p is initialized and not destroyed.
pub fn (p &FusedPlan) is_valid() bool {
	return p.initialized && p.n_qubits > 0 && p.fusion_mode != .unset
}

// num_qubits returns the circuit qubit count n.
pub fn (p &FusedPlan) num_qubits() int {
	return p.n_qubits
}

// num_cbits returns the circuit classical bit count.
pub fn (p &FusedPlan) num_cbits() int {
	return p.n_cbits
}

// mode returns the FusionMode used to build p.
pub fn (p &FusedPlan) mode() FusionMode {
	return p.fusion_mode
}

// original_op_count returns the number of operations in the source Circuit.
pub fn (p &FusedPlan) original_op_count() int {
	return p.orig_op_count
}

// block_count returns the number of scheduled blocks in p.
pub fn (p &FusedPlan) block_count() int {
	if !p.is_valid() {
		return 0
	}
	return p.blocks.len
}

// unitary_sweep_count returns the number of unitary statevector sweeps scheduled in p.
pub fn (p &FusedPlan) unitary_sweep_count() int {
	if !p.is_valid() {
		return 0
	}
	mut sweeps := 0
	for i in 0 .. p.blocks.len {
		b := p.blocks[i]
		if b.kind == .fused_1q || b.kind == .fused_2q
			|| (b.kind == .raw_op && b.op.kind.is_unitary() && b.op.kind != .id) {
			sweeps++
		}
	}
	return sweeps
}

// destroy releases owned block and matrix storage idempotently under -gc none.
pub fn (mut p FusedPlan) destroy() {
	if p.initialized {
		unsafe {
			p.blocks.free()
			p.mats.free()
		}
	}
	p = FusedPlan{}
}

fn fuse_mul_2x2_left(mut mats []quantum.Complex, off int, b00 quantum.Complex, b01 quantum.Complex, b10 quantum.Complex, b11 quantum.Complex) {
	a00 := mats[off]
	a01 := mats[off + 1]
	a10 := mats[off + 2]
	a11 := mats[off + 3]
	mats[off] = b00.mul(a00).add(b01.mul(a10))
	mats[off + 1] = b00.mul(a01).add(b01.mul(a11))
	mats[off + 2] = b10.mul(a00).add(b11.mul(a10))
	mats[off + 3] = b10.mul(a01).add(b11.mul(a11))
}

fn fuse_mul_4x4_1q_lo(mut mats []quantum.Complex, off int, u00 quantum.Complex, u01 quantum.Complex, u10 quantum.Complex, u11 quantum.Complex) {
	for col in 0 .. 4 {
		r0 := mats[off + col]
		r1 := mats[off + 4 + col]
		mats[off + col] = u00.mul(r0).add(u01.mul(r1))
		mats[off + 4 + col] = u10.mul(r0).add(u11.mul(r1))
		r2 := mats[off + 8 + col]
		r3 := mats[off + 12 + col]
		mats[off + 8 + col] = u00.mul(r2).add(u01.mul(r3))
		mats[off + 12 + col] = u10.mul(r2).add(u11.mul(r3))
	}
}

fn fuse_mul_4x4_1q_hi(mut mats []quantum.Complex, off int, u00 quantum.Complex, u01 quantum.Complex, u10 quantum.Complex, u11 quantum.Complex) {
	for col in 0 .. 4 {
		r0 := mats[off + col]
		r2 := mats[off + 8 + col]
		mats[off + col] = u00.mul(r0).add(u01.mul(r2))
		mats[off + 8 + col] = u10.mul(r0).add(u11.mul(r2))
		r1 := mats[off + 4 + col]
		r3 := mats[off + 12 + col]
		mats[off + 4 + col] = u00.mul(r1).add(u01.mul(r3))
		mats[off + 12 + col] = u10.mul(r1).add(u11.mul(r3))
	}
}

fn fuse_mul_4x4_2q_op(mut mats []quantum.Complex, off int, lo int, op quantum.Operation) ! {
	match op.kind {
		.cx {
			ra := if op.q0 == lo { 4 } else { 8 }
			for col in 0 .. 4 {
				tmp := mats[off + ra + col]
				mats[off + ra + col] = mats[off + 12 + col]
				mats[off + 12 + col] = tmp
			}
		}
		.cy {
			ra := if op.q0 == lo { 4 } else { 8 }
			for col in 0 .. 4 {
				a0 := mats[off + ra + col]
				a1 := mats[off + 12 + col]
				mats[off + ra + col] = quantum.Complex{
					re: a1.im
					im: -a1.re
				}
				mats[off + 12 + col] = quantum.Complex{
					re: -a0.im
					im: a0.re
				}
			}
		}
		.cz {
			for col in 0 .. 4 {
				a := mats[off + 12 + col]
				mats[off + 12 + col] = quantum.Complex{
					re: -a.re
					im: -a.im
				}
			}
		}
		.swap {
			for col in 0 .. 4 {
				tmp := mats[off + 4 + col]
				mats[off + 4 + col] = mats[off + 8 + col]
				mats[off + 8 + col] = tmp
			}
		}
		else {
			return errors.new_literal(err_invalid_config, .invalid_input, 'unsupported two-qubit gate for local fusion')
		}
	}
}

fn fuse_is_exact_identity_1q(mats []quantum.Complex, off int) bool {
	return mats[off].re == 1.0 && mats[off].im == 0.0 && mats[off + 1].re == 0.0
		&& mats[off + 1].im == 0.0 && mats[off + 2].re == 0.0 && mats[off + 2].im == 0.0
		&& mats[off + 3].re == 1.0 && mats[off + 3].im == 0.0
}

fn fuse_is_exact_identity_2q(mats []quantum.Complex, off int) bool {
	for r in 0 .. 4 {
		for c in 0 .. 4 {
			e := mats[off + r * 4 + c]
			want_re := if r == c { 1.0 } else { 0.0 }
			if e.re != want_re || e.im != 0.0 {
				return false
			}
		}
	}
	return true
}

fn fuse_push_identity_4x4(mut mats []quantum.Complex) int {
	off := mats.len
	z := quantum.complex_zero()
	one := quantum.complex_one()
	mats << one
	mats << z
	mats << z
	mats << z
	mats << z
	mats << one
	mats << z
	mats << z
	mats << z
	mats << z
	mats << one
	mats << z
	mats << z
	mats << z
	mats << z
	mats << one
	return off
}

// max_fused_qubits matches StateVector's hard 28-qubit ceiling.
const max_fused_qubits = 28

// max_fused_cbits bounds standalone FusedPlan classical output allocations (1 MiB).
const max_fused_cbits = 1 << 20

// fuse_local_gates builds a dependency-preserving local gate fusion schedule for c.
// Commuting 1-qubit and (under .local_2q) 2-qubit gates are fused into 2x2 / 4x4
// unitaries while respecting strict fences at barriers, resets, and measurements.
// Fails closed on uninitialized/invalid circuits, qubit/cbit ceiling breaches, or FusionMode.unset.
pub fn fuse_local_gates(c &quantum.Circuit, mode FusionMode) !FusedPlan {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized circuit')
	}
	if mode == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'fusion mode is unset')
	}
	c.validate() or { return map_quantum_error(err) }
	nq := c.num_qubits()
	nc := c.num_cbits()
	if nq < 1 {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'circuit qubit count must be >= 1')
	}
	if nq >= 60 || !memory.check_array_metadata_cap(nq, u64(sizeof(int))) {
		return errors.new_literal(err_overflow, .invalid_input, 'circuit qubit count exceeds representable fusion capacity')
	}
	if nq > max_fused_qubits {
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'circuit qubit count exceeds StateVector fusion ceiling (28)')
	}
	if nc < 0 || nc > max_fused_cbits
		|| (nc > 0 && !memory.check_array_metadata_cap(nc, u64(sizeof(u8)))) {
		return errors.new_literal(err_overflow, .invalid_input, 'circuit classical bit count exceeds representable fusion capacity')
	}
	n_ops := c.op_count()
	mut n_1q := u64(0)
	mut n_2q := u64(0)
	for i in 0 .. n_ops {
		op := c.op_at(i) or { return map_quantum_error(err) }
		op.validate_for(nq, nc) or { return map_quantum_error(err) }
		if mode != .disabled && op.kind.is_unitary() && op.kind != .id {
			arity := op.kind.arity()
			if arity == 1 {
				n_1q++
			} else if arity == 2 && mode == .local_2q {
				n_2q++
			}
		}
	}
	if n_ops > 0 && !memory.check_array_metadata_cap(n_ops, u64(sizeof(FusedBlock))) {
		return errors.new_literal(err_overflow, .invalid_input, 'fused block count exceeds array capacity')
	}
	if mode == .disabled {
		mut raw_blocks := []FusedBlock{cap: n_ops}
		raw_blocks.flags.set(.noslices)
		mut raw_mats := []quantum.Complex{}
		raw_mats.flags.set(.noslices)
		mut ok := false
		defer {
			if !ok {
				unsafe {
					raw_blocks.free()
					raw_mats.free()
				}
			}
		}
		for i in 0 .. n_ops {
			op := c.op_at(i) or { return map_quantum_error(err) }
			raw_blocks << FusedBlock{
				kind:       .raw_op
				q0:         op.q0
				q1:         op.q1
				mat_offset: -1
				gate_count: 1
				op:         op
			}
		}
		ok = true
		return FusedPlan{
			n_qubits:      nq
			n_cbits:       nc
			orig_op_count: n_ops
			fusion_mode:   mode
			initialized:   true
			blocks:        raw_blocks
			mats:          raw_mats
		}
	}
	slots_1q := memory.checked_mul_u64(n_1q, 4) or {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'fused matrix capacity overflow')
	}
	slots_2q := memory.checked_mul_u64(n_2q, 16) or {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'fused matrix capacity overflow')
	}
	total_mat_slots_u64 := memory.checked_add_u64(slots_1q, slots_2q) or {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'fused matrix capacity overflow')
	}
	if total_mat_slots_u64 > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'fused matrix capacity exceeds max_int')
	}
	total_mat_slots := int(total_mat_slots_u64)
	if total_mat_slots > 0
		&& !memory.check_array_metadata_cap(total_mat_slots, u64(sizeof(quantum.Complex))) {
		return errors.new_literal(err_overflow, .invalid_input, 'fused matrix pool exceeds array capacity')
	}
	mut scratch_blocks := []FusedBlock{cap: n_ops}
	scratch_blocks.flags.set(.noslices)
	defer {
		unsafe {
			scratch_blocks.free()
		}
	}
	mut scratch_mats := []quantum.Complex{cap: total_mat_slots}
	scratch_mats.flags.set(.noslices)
	defer {
		unsafe {
			scratch_mats.free()
		}
	}
	mut pending := []int{len: nq, init: -1}
	pending.flags.set(.noslices)
	defer {
		unsafe {
			pending.free()
		}
	}
	allow_2q := mode == .local_2q
	for i in 0 .. n_ops {
		op := c.op_at(i) or { return map_quantum_error(err) }
		if op.kind == .id {
			continue
		}
		if op.kind.is_unitary() {
			arity := op.kind.arity()
			if arity == 1 {
				u00, u01, u10, u11 := quantum.single_qubit_matrix(op) or {
					return map_quantum_error(err)
				}
				q := op.q0
				bidx := pending[q]
				if bidx == -1 {
					off := scratch_mats.len
					scratch_mats << u00
					scratch_mats << u01
					scratch_mats << u10
					scratch_mats << u11
					idx := scratch_blocks.len
					scratch_blocks << FusedBlock{
						kind:       .fused_1q
						q0:         q
						q1:         -1
						mat_offset: off
						gate_count: 1
						op:         op
					}
					pending[q] = idx
				} else if scratch_blocks[bidx].kind == .fused_1q {
					fuse_mul_2x2_left(mut scratch_mats, scratch_blocks[bidx].mat_offset,
						u00, u01, u10, u11)
					scratch_blocks[bidx].gate_count++
				} else if scratch_blocks[bidx].kind == .fused_2q {
					if q == scratch_blocks[bidx].q0 {
						fuse_mul_4x4_1q_lo(mut scratch_mats, scratch_blocks[bidx].mat_offset,
							u00, u01, u10, u11)
					} else {
						fuse_mul_4x4_1q_hi(mut scratch_mats, scratch_blocks[bidx].mat_offset,
							u00, u01, u10, u11)
					}
					scratch_blocks[bidx].gate_count++
				}
			} else if arity == 2 {
				if !allow_2q {
					pending[op.q0] = -1
					pending[op.q1] = -1
					scratch_blocks << FusedBlock{
						kind:       .raw_op
						q0:         op.q0
						q1:         op.q1
						mat_offset: -1
						gate_count: 1
						op:         op
					}
				} else {
					lo := if op.q0 < op.q1 { op.q0 } else { op.q1 }
					hi := if op.q0 < op.q1 { op.q1 } else { op.q0 }
					ba := pending[lo]
					bb := pending[hi]
					if ba != -1 && ba == bb && scratch_blocks[ba].kind == .fused_2q {
						fuse_mul_4x4_2q_op(mut scratch_mats, scratch_blocks[ba].mat_offset,
							lo, op)!
						scratch_blocks[ba].gate_count++
					} else {
						off := fuse_push_identity_4x4(mut scratch_mats)
						mut cnt := 0
						if ba != -1 && scratch_blocks[ba].kind == .fused_1q {
							mo := scratch_blocks[ba].mat_offset
							fuse_mul_4x4_1q_lo(mut scratch_mats, off, scratch_mats[mo],
								scratch_mats[mo + 1], scratch_mats[mo + 2], scratch_mats[mo + 3])
							cnt += scratch_blocks[ba].gate_count
							scratch_blocks[ba].kind = .dead
						}
						if bb != -1 && scratch_blocks[bb].kind == .fused_1q {
							mo := scratch_blocks[bb].mat_offset
							fuse_mul_4x4_1q_hi(mut scratch_mats, off, scratch_mats[mo],
								scratch_mats[mo + 1], scratch_mats[mo + 2], scratch_mats[mo + 3])
							cnt += scratch_blocks[bb].gate_count
							scratch_blocks[bb].kind = .dead
						}
						fuse_mul_4x4_2q_op(mut scratch_mats, off, lo, op)!
						cnt++
						idx := scratch_blocks.len
						scratch_blocks << FusedBlock{
							kind:       .fused_2q
							q0:         lo
							q1:         hi
							mat_offset: off
							gate_count: cnt
							op:         op
						}
						pending[lo] = idx
						pending[hi] = idx
					}
				}
			} else {
				// 3-qubit gates (ccx) fence their three qubits and execute via specialized kernel.
				pending[op.q0] = -1
				pending[op.q1] = -1
				pending[op.q2] = -1
				scratch_blocks << FusedBlock{
					kind:       .raw_op
					q0:         op.q0
					q1:         op.q1
					mat_offset: -1
					gate_count: 1
					op:         op
				}
			}
		} else {
			// Strict fence across all qubits at barrier, reset, and measurement ops.
			for q in 0 .. nq {
				pending[q] = -1
			}
			scratch_blocks << FusedBlock{
				kind:       .raw_op
				q0:         op.q0
				q1:         -1
				mat_offset: -1
				gate_count: 1
				op:         op
			}
		}
	}
	// Count exact compacted block and live matrix sizes.
	mut live_blocks := 0
	mut live_mats := 0
	for i in 0 .. scratch_blocks.len {
		mut b := scratch_blocks[i]
		if b.kind == .dead {
			continue
		}
		if b.kind == .fused_1q && b.gate_count > 1
			&& fuse_is_exact_identity_1q(scratch_mats, b.mat_offset) {
			scratch_blocks[i].kind = .dead
			continue
		}
		if b.kind == .fused_2q && b.gate_count > 1
			&& fuse_is_exact_identity_2q(scratch_mats, b.mat_offset) {
			scratch_blocks[i].kind = .dead
			continue
		}
		live_blocks++
		if b.kind == .fused_1q && b.gate_count > 1 {
			live_mats += 4
		} else if b.kind == .fused_2q && b.gate_count > 1 {
			live_mats += 16
		}
	}
	mut final_blocks := []FusedBlock{cap: live_blocks}
	final_blocks.flags.set(.noslices)
	mut final_mats := []quantum.Complex{cap: live_mats}
	final_mats.flags.set(.noslices)
	mut ok := false
	defer {
		if !ok {
			unsafe {
				final_blocks.free()
				final_mats.free()
			}
		}
	}
	for i in 0 .. scratch_blocks.len {
		b := scratch_blocks[i]
		if b.kind == .dead {
			continue
		}
		if (b.kind == .fused_1q || b.kind == .fused_2q) && b.gate_count == 1 {
			// Single unfused gate keeps its specialized diagonal/permutation kernel.
			final_blocks << FusedBlock{
				kind:       .raw_op
				q0:         b.q0
				q1:         b.q1
				mat_offset: -1
				gate_count: 1
				op:         b.op
			}
		} else if b.kind == .fused_1q {
			new_off := final_mats.len
			mo := b.mat_offset
			for k in 0 .. 4 {
				final_mats << scratch_mats[mo + k]
			}
			final_blocks << FusedBlock{
				kind:       .fused_1q
				q0:         b.q0
				q1:         -1
				mat_offset: new_off
				gate_count: b.gate_count
				op:         b.op
			}
		} else if b.kind == .fused_2q {
			new_off := final_mats.len
			mo := b.mat_offset
			for k in 0 .. 16 {
				final_mats << scratch_mats[mo + k]
			}
			final_blocks << FusedBlock{
				kind:       .fused_2q
				q0:         b.q0
				q1:         b.q1
				mat_offset: new_off
				gate_count: b.gate_count
				op:         b.op
			}
		} else {
			final_blocks << b
		}
	}
	ok = true
	return FusedPlan{
		n_qubits:      nq
		n_cbits:       nc
		orig_op_count: n_ops
		fusion_mode:   mode
		initialized:   true
		blocks:        final_blocks
		mats:          final_mats
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_1q_matrix_strided(q0 int, mats []quantum.Complex, off int) ! {
	if sv.n_qubits < 1 || sv.n_qubits > 28 || q0 < 0 || q0 >= sv.n_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid statevector qubit index')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	if off < 0 || off > mats.len || mats.len - off < 4 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'fused 1q matrix offset out of bounds')
	}
	u00 := mats[off]
	u01 := mats[off + 1]
	u10 := mats[off + 2]
	u11 := mats[off + 3]
	step := 1 << u64(q0)
	if step == 1 {
		for i0 := 0; i0 < dim; i0 += 2 {
			a0 := sv.amps[i0]
			a1 := sv.amps[i0 + 1]
			sv.amps[i0] = quantum.Complex{
				re: (u00.re * a0.re - u00.im * a0.im) + (u01.re * a1.re - u01.im * a1.im)
				im: (u00.re * a0.im + u00.im * a0.re) + (u01.re * a1.im + u01.im * a1.re)
			}
			sv.amps[i0 + 1] = quantum.Complex{
				re: (u10.re * a0.re - u10.im * a0.im) + (u11.re * a1.re - u11.im * a1.im)
				im: (u10.re * a0.im + u10.im * a0.re) + (u11.re * a1.im + u11.im * a1.re)
			}
		}
		return
	}
	period := step << 1
	for base := 0; base < dim; base += period {
		end := base + step
		for i0 := base; i0 < end; i0++ {
			i1 := i0 + step
			a0 := sv.amps[i0]
			a1 := sv.amps[i1]
			sv.amps[i0] = quantum.Complex{
				re: (u00.re * a0.re - u00.im * a0.im) + (u01.re * a1.re - u01.im * a1.im)
				im: (u00.re * a0.im + u00.im * a0.re) + (u01.re * a1.im + u01.im * a1.re)
			}
			sv.amps[i1] = quantum.Complex{
				re: (u10.re * a0.re - u10.im * a0.im) + (u11.re * a1.re - u11.im * a1.im)
				im: (u10.re * a0.im + u10.im * a0.re) + (u11.re * a1.im + u11.im * a1.re)
			}
		}
	}
}

@[direct_array_access]
fn (mut sv StateVector) apply_2q_matrix_strided(lo int, hi int, mats []quantum.Complex, off int) ! {
	if sv.n_qubits < 2 || sv.n_qubits > 28 || lo < 0 || hi <= lo || hi >= sv.n_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid two-qubit fused gate indices')
	}
	dim := sv.state_dim
	if dim != (1 << u64(sv.n_qubits)) || dim > sv.amps.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'inconsistent statevector dimensions')
	}
	if off < 0 || off > mats.len || mats.len - off < 16 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'fused 2q matrix offset out of bounds')
	}
	m00 := mats[off]
	m01 := mats[off + 1]
	m02 := mats[off + 2]
	m03 := mats[off + 3]
	m10 := mats[off + 4]
	m11 := mats[off + 5]
	m12 := mats[off + 6]
	m13 := mats[off + 7]
	m20 := mats[off + 8]
	m21 := mats[off + 9]
	m22 := mats[off + 10]
	m23 := mats[off + 11]
	m30 := mats[off + 12]
	m31 := mats[off + 13]
	m32 := mats[off + 14]
	m33 := mats[off + 15]
	lo_step := 1 << u64(lo)
	lo_period := lo_step << 1
	hi_step := 1 << u64(hi)
	hi_period := hi_step << 1
	if lo_step == 1 {
		for b_hi := 0; b_hi < dim; b_hi += hi_period {
			b_hi_end := b_hi + hi_step
			for i00 := b_hi; i00 < b_hi_end; i00 += 2 {
				i01 := i00 + 1
				i10 := i00 + hi_step
				i11 := i10 + 1
				a0 := sv.amps[i00]
				a1 := sv.amps[i01]
				a2 := sv.amps[i10]
				a3 := sv.amps[i11]
				sv.amps[i00] = quantum.Complex{
					re: (m00.re * a0.re - m00.im * a0.im) + (m01.re * a1.re - m01.im * a1.im) +
						(m02.re * a2.re - m02.im * a2.im) + (m03.re * a3.re - m03.im * a3.im)
					im: (m00.re * a0.im + m00.im * a0.re) + (m01.re * a1.im + m01.im * a1.re) +
						(m02.re * a2.im + m02.im * a2.re) + (m03.re * a3.im + m03.im * a3.re)
				}
				sv.amps[i01] = quantum.Complex{
					re: (m10.re * a0.re - m10.im * a0.im) + (m11.re * a1.re - m11.im * a1.im) +
						(m12.re * a2.re - m12.im * a2.im) + (m13.re * a3.re - m13.im * a3.im)
					im: (m10.re * a0.im + m10.im * a0.re) + (m11.re * a1.im + m11.im * a1.re) +
						(m12.re * a2.im + m12.im * a2.re) + (m13.re * a3.im + m13.im * a3.re)
				}
				sv.amps[i10] = quantum.Complex{
					re: (m20.re * a0.re - m20.im * a0.im) + (m21.re * a1.re - m21.im * a1.im) +
						(m22.re * a2.re - m22.im * a2.im) + (m23.re * a3.re - m23.im * a3.im)
					im: (m20.re * a0.im + m20.im * a0.re) + (m21.re * a1.im + m21.im * a1.re) +
						(m22.re * a2.im + m22.im * a2.re) + (m23.re * a3.im + m23.im * a3.re)
				}
				sv.amps[i11] = quantum.Complex{
					re: (m30.re * a0.re - m30.im * a0.im) + (m31.re * a1.re - m31.im * a1.im) +
						(m32.re * a2.re - m32.im * a2.im) + (m33.re * a3.re - m33.im * a3.im)
					im: (m30.re * a0.im + m30.im * a0.re) + (m31.re * a1.im + m31.im * a1.re) +
						(m32.re * a2.im + m32.im * a2.re) + (m33.re * a3.im + m33.im * a3.re)
				}
			}
		}
		return
	}
	for b_hi := 0; b_hi < dim; b_hi += hi_period {
		b_hi_end := b_hi + hi_step
		for b_lo := b_hi; b_lo < b_hi_end; b_lo += lo_period {
			end := b_lo + lo_step
			for i00 := b_lo; i00 < end; i00++ {
				i01 := i00 + lo_step
				i10 := i00 + hi_step
				i11 := i10 + lo_step
				a0 := sv.amps[i00]
				a1 := sv.amps[i01]
				a2 := sv.amps[i10]
				a3 := sv.amps[i11]
				sv.amps[i00] = quantum.Complex{
					re: (m00.re * a0.re - m00.im * a0.im) + (m01.re * a1.re - m01.im * a1.im) +
						(m02.re * a2.re - m02.im * a2.im) + (m03.re * a3.re - m03.im * a3.im)
					im: (m00.re * a0.im + m00.im * a0.re) + (m01.re * a1.im + m01.im * a1.re) +
						(m02.re * a2.im + m02.im * a2.re) + (m03.re * a3.im + m03.im * a3.re)
				}
				sv.amps[i01] = quantum.Complex{
					re: (m10.re * a0.re - m10.im * a0.im) + (m11.re * a1.re - m11.im * a1.im) +
						(m12.re * a2.re - m12.im * a2.im) + (m13.re * a3.re - m13.im * a3.im)
					im: (m10.re * a0.im + m10.im * a0.re) + (m11.re * a1.im + m11.im * a1.re) +
						(m12.re * a2.im + m12.im * a2.re) + (m13.re * a3.im + m13.im * a3.re)
				}
				sv.amps[i10] = quantum.Complex{
					re: (m20.re * a0.re - m20.im * a0.im) + (m21.re * a1.re - m21.im * a1.im) +
						(m22.re * a2.re - m22.im * a2.im) + (m23.re * a3.re - m23.im * a3.im)
					im: (m20.re * a0.im + m20.im * a0.re) + (m21.re * a1.im + m21.im * a1.re) +
						(m22.re * a2.im + m22.im * a2.re) + (m23.re * a3.im + m23.im * a3.re)
				}
				sv.amps[i11] = quantum.Complex{
					re: (m30.re * a0.re - m30.im * a0.im) + (m31.re * a1.re - m31.im * a1.im) +
						(m32.re * a2.re - m32.im * a2.im) + (m33.re * a3.re - m33.im * a3.im)
					im: (m30.re * a0.im + m30.im * a0.re) + (m31.re * a1.im + m31.im * a1.re) +
						(m32.re * a2.im + m32.im * a2.re) + (m33.re * a3.im + m33.im * a3.re)
				}
			}
		}
	}
}

fn (mut sv StateVector) apply_fused_unitaries(plan &FusedPlan) ! {
	for i in 0 .. plan.blocks.len {
		b := plan.blocks[i]
		match b.kind {
			.fused_1q {
				sv.apply_1q_matrix_strided(b.q0, plan.mats, b.mat_offset)!
			}
			.fused_2q {
				sv.apply_2q_matrix_strided(b.q0, b.q1, plan.mats, b.mat_offset)!
			}
			.raw_op {
				if b.op.kind.is_unitary() {
					sv.apply_unitary_unchecked(b.op)!
				}
			}
			.dead {}
		}
	}
}

fn (mut sv StateVector) apply_fused_blocks(plan_qubits int, plan_cbits int, blocks []FusedBlock, mats []quantum.Complex, mut rng random.Rng) ![]u8 {
	if plan_qubits != sv.n_qubits {
		return errors.new_literal(err_dimension_mismatch, .invalid_input, 'fused plan qubit count does not match statevector')
	}
	if plan_cbits < 0 || plan_cbits > max_fused_cbits
		|| (plan_cbits > 0 && !memory.check_array_metadata_cap(plan_cbits, u64(sizeof(u8)))) {
		return errors.new_literal(err_overflow, .invalid_input, 'fused plan classical bit count exceeds representable capacity')
	}
	mut cbits := []u8{len: plan_cbits}
	cbits.flags.set(.noslices)
	mut ok := false
	defer {
		if !ok {
			unsafe {
				cbits.free()
			}
		}
	}
	for i in 0 .. blocks.len {
		b := blocks[i]
		match b.kind {
			.fused_1q {
				sv.apply_1q_matrix_strided(b.q0, mats, b.mat_offset)!
			}
			.fused_2q {
				sv.apply_2q_matrix_strided(b.q0, b.q1, mats, b.mat_offset)!
			}
			.raw_op {
				op := b.op
				if op.kind.is_unitary() {
					sv.apply_unitary_unchecked(op)!
				} else if op.kind == .barrier {
					continue
				} else if op.kind == .reset {
					bit := sv.measure_z(op.q0, mut rng)!
					if bit == 1 {
						sv.apply_unitary_unchecked(quantum.Operation{
							kind: .x
							q0:   op.q0
						})!
					}
				} else if op.kind == .measure {
					match op.basis {
						.z {
							cbits[op.cbit] = u8(sv.measure_z(op.q0, mut rng)!)
						}
						.x {
							sv.apply_unitary_unchecked(quantum.Operation{
								kind: .h
								q0:   op.q0
							})!
							cbits[op.cbit] = u8(sv.measure_z(op.q0, mut rng)!)
							sv.apply_unitary_unchecked(quantum.Operation{
								kind: .h
								q0:   op.q0
							})!
						}
						.y {
							sv.apply_unitary_unchecked(quantum.Operation{
								kind: .sdg
								q0:   op.q0
							})!
							sv.apply_unitary_unchecked(quantum.Operation{
								kind: .h
								q0:   op.q0
							})!
							cbits[op.cbit] = u8(sv.measure_z(op.q0, mut rng)!)
							sv.apply_unitary_unchecked(quantum.Operation{
								kind: .h
								q0:   op.q0
							})!
							sv.apply_unitary_unchecked(quantum.Operation{
								kind: .s
								q0:   op.q0
							})!
						}
						.unset {
							return errors.new_literal(err_invalid_config, .invalid_input, 'measurement basis is unset')
						}
					}
				}
			}
			.dead {}
		}
	}
	ok = true
	return cbits
}

// apply_fused_plan executes all fused unitary, reset, barrier, and projective measurement
// blocks in plan on sv using seeded rng, returning classical bit outcomes (0 or 1).
pub fn (mut sv StateVector) apply_fused_plan(plan &FusedPlan, mut rng random.Rng) ![]u8 {
	if !sv.is_valid() || !plan.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized statevector or fused plan')
	}
	if !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rng')
	}
	return sv.apply_fused_blocks(plan.n_qubits, plan.n_cbits, plan.blocks, plan.mats, mut rng)
}

// apply_circuit_fused executes circuit c on sv under explicit opt-in FusionMode.
// Under FusionMode.disabled, delegates directly to apply_circuit with zero ULP drift.
pub fn (mut sv StateVector) apply_circuit_fused(c &quantum.Circuit, mode FusionMode, mut rng random.Rng) ![]u8 {
	if !sv.is_valid() || !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized statevector or circuit')
	}
	if !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rng')
	}
	if mode == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'fusion mode is unset')
	}
	if mode == .disabled {
		return sv.apply_circuit(c, mut rng)
	}
	c.validate() or { return map_quantum_error(err) }
	if c.num_qubits() != sv.n_qubits {
		return errors.new_literal(err_dimension_mismatch, .invalid_input, 'circuit qubit count does not match statevector')
	}
	mut plan := fuse_local_gates(c, mode)!
	res := sv.apply_fused_blocks(plan.n_qubits, plan.n_cbits, plan.blocks, plan.mats, mut rng) or {
		plan.destroy()
		return err
	}
	plan.destroy()
	return res
}
