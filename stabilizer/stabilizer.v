// Module stabilizer implements the V6 `quantum.stabilizer` surface: bit-packed
// Aaronson-Gottesman CHP Clifford stabilizer Tableau simulator, O(n) PauliFrame
// propagation, space-time QEC Detectors, BitSet-backed Syndromes, and seeded ShotBatch.
module stabilizer

import base.errors
import collections.bitset
import kernels.bits
import kernels.random
import memory
import quantum

// Local stable error codes for quantum.stabilizer (210300..210399).
pub const err_invalid_config = 210301
pub const err_uninitialized = 210302
pub const err_non_clifford_gate = 210303
pub const err_out_of_bounds = 210304
pub const err_limit_exceeded = 210305
pub const err_duplicate_qubit = 210306
pub const err_invalid_detector = 210307
pub const err_overflow = 210308
pub const err_unsupported_basis = 210309

// max_detector_targets caps the number of classical bit indices per Detector.
pub const max_detector_targets = 4096

// max_syndrome_checks caps the universe size of a Syndrome BitSet.
pub const max_syndrome_checks = 65536

// PauliKind identifies a single-qubit Pauli operator. Zero value .unset fails closed.
pub enum PauliKind {
	unset
	i
	x
	y
	z
}

// TableauLimits configures explicit qubit and shot ceilings for Clifford simulation.
// Zero value fails validate() closed.
pub struct TableauLimits {
pub:
	max_qubits int
	max_shots  int
}

fn is_finite_f64(x f64) bool {
	return (x - x) == 0.0
}

fn checked_mul_int(a int, b int) !int {
	if a < 0 || b < 0 {
		return errors.new_literal(err_overflow, .invalid_input, 'negative size in multiplication')
	}
	prod := memory.checked_mul_u64(u64(a), u64(b)) or {
		errors.destroy_error(err)
		return errors.new_literal(err_overflow, .invalid_input, 'tableau size arithmetic overflow')
	}
	if prod > u64(max_int) {
		return errors.new_literal(err_overflow, .invalid_input, 'tableau size exceeds max_int')
	}
	return int(prod)
}

// validate verifies that max_qubits and max_shots are strictly positive.
pub fn (l TableauLimits) validate() ! {
	if l.max_qubits <= 0 || l.max_shots <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'tableau limits must be strictly positive')
	}
}

// Tableau is a bit-packed 2n-row Aaronson-Gottesman CHP Clifford stabilizer tableau.
// Single owner; call destroy() idempotently under -gc none.
pub struct Tableau {
	n_qubits    int
	word_count  int
	initialized bool
mut:
	x_words []u64
	z_words []u64
	phases  []u8
}

// new_tableau initializes an n-qubit stabilizer tableau in computational basis |0...0>.
pub fn new_tableau(num_qubits int, limits TableauLimits) !Tableau {
	limits.validate()!
	if num_qubits <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'num_qubits must be positive')
	}
	if num_qubits > limits.max_qubits {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'num_qubits exceeds TableauLimits.max_qubits')
	}
	if num_qubits > max_int - 63 {
		return errors.new_literal(err_overflow, .invalid_input, 'num_qubits overflow')
	}
	word_count := (num_qubits + 63) / 64
	logical_rows := checked_mul_int(2, num_qubits)!
	if logical_rows > max_int - 1 {
		return errors.new_literal(err_overflow, .invalid_input, 'tableau row count overflow')
	}
	// Allocate one extra scratch row at index 2*n for zero-alloc deterministic measure_z.
	total_rows := logical_rows + 1
	total_words := checked_mul_int(total_rows, word_count)!
	if !memory.check_array_metadata_cap(total_words, 8) {
		return errors.new_literal(err_overflow, .invalid_input, 'tableau allocation exceeds metadata cap')
	}
	mut x_words := []u64{len: total_words}
	unsafe {
		x_words.flags.set(.noslices)
	}
	mut z_words := []u64{len: total_words}
	unsafe {
		z_words.flags.set(.noslices)
	}
	mut phases := []u8{len: total_rows}
	unsafe {
		phases.flags.set(.noslices)
	}
	for i in 0 .. num_qubits {
		w := i >> 6
		mask := u64(1) << u64(i & 63)
		x_words[i * word_count + w] = mask
		z_words[(num_qubits + i) * word_count + w] = mask
	}
	return Tableau{
		n_qubits:    num_qubits
		word_count:  word_count
		initialized: true
		x_words:     x_words
		z_words:     z_words
		phases:      phases
	}
}

// is_valid reports whether t is initialized and not destroyed.
pub fn (t &Tableau) is_valid() bool {
	return t.initialized && t.n_qubits > 0
}

// num_qubits returns the number of qubits tracked by t.
pub fn (t &Tableau) num_qubits() int {
	return t.n_qubits
}

// reset restores t to the |0...0> computational basis state without reallocating.
pub fn (mut t Tableau) reset() ! {
	if !t.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'tableau is uninitialized')
	}
	for i in 0 .. t.x_words.len {
		t.x_words[i] = 0
		t.z_words[i] = 0
	}
	for i in 0 .. t.phases.len {
		t.phases[i] = 0
	}
	for i in 0 .. t.n_qubits {
		w := i >> 6
		mask := u64(1) << u64(i & 63)
		t.x_words[i * t.word_count + w] = mask
		t.z_words[(t.n_qubits + i) * t.word_count + w] = mask
	}
}

@[inline]
fn (t &Tableau) get_x(row int, qubit int) bool {
	return (t.x_words[row * t.word_count + (qubit >> 6)] & (u64(1) << u64(qubit & 63))) != 0
}

@[inline]
fn (t &Tableau) get_z(row int, qubit int) bool {
	return (t.z_words[row * t.word_count + (qubit >> 6)] & (u64(1) << u64(qubit & 63))) != 0
}

fn (mut t Tableau) rowmult(h int, i int) {
	wc := t.word_count
	h_off := h * wc
	i_off := i * wc
	mut g_sum := i64(0)
	for w in 0 .. wc {
		x1 := t.x_words[i_off + w]
		z1 := t.z_words[i_off + w]
		x2 := t.x_words[h_off + w]
		z2 := t.z_words[h_off + w]
		pos := (x1 & z1 & ~x2 & z2) | (x1 & ~z1 & x2 & z2) | (~x1 & z1 & x2 & ~z2)
		neg := (x1 & z1 & x2 & ~z2) | (x1 & ~z1 & ~x2 & z2) | (~x1 & z1 & x2 & z2)
		g_sum += i64(bits.popcount_u64(pos)) - i64(bits.popcount_u64(neg))
		t.x_words[h_off + w] = x2 ^ x1
		t.z_words[h_off + w] = z2 ^ z1
	}
	phase_sum := i64(2) * i64(t.phases[h]) + i64(2) * i64(t.phases[i]) + g_sum
	rem := ((phase_sum % 4) + 4) % 4
	t.phases[h] = u8(rem >> 1)
}

fn (mut t Tableau) apply_h(a int) {
	wc := t.word_count
	w := a >> 6
	mask := u64(1) << u64(a & 63)
	rows := 2 * t.n_qubits
	for r in 0 .. rows {
		idx := r * wc + w
		xa := (t.x_words[idx] & mask) != 0
		za := (t.z_words[idx] & mask) != 0
		if xa && za {
			t.phases[r] ^= 1
		}
		if xa != za {
			t.x_words[idx] ^= mask
			t.z_words[idx] ^= mask
		}
	}
}

fn (mut t Tableau) apply_s(a int) {
	wc := t.word_count
	w := a >> 6
	mask := u64(1) << u64(a & 63)
	rows := 2 * t.n_qubits
	for r in 0 .. rows {
		idx := r * wc + w
		xa := (t.x_words[idx] & mask) != 0
		za := (t.z_words[idx] & mask) != 0
		if xa && za {
			t.phases[r] ^= 1
		}
		if xa {
			t.z_words[idx] ^= mask
		}
	}
}

fn (mut t Tableau) apply_sdg(a int) {
	wc := t.word_count
	w := a >> 6
	mask := u64(1) << u64(a & 63)
	rows := 2 * t.n_qubits
	for r in 0 .. rows {
		idx := r * wc + w
		xa := (t.x_words[idx] & mask) != 0
		za := (t.z_words[idx] & mask) != 0
		if xa && !za {
			t.phases[r] ^= 1
		}
		if xa {
			t.z_words[idx] ^= mask
		}
	}
}

fn (mut t Tableau) apply_x(a int) {
	wc := t.word_count
	w := a >> 6
	mask := u64(1) << u64(a & 63)
	rows := 2 * t.n_qubits
	for r in 0 .. rows {
		if (t.z_words[r * wc + w] & mask) != 0 {
			t.phases[r] ^= 1
		}
	}
}

fn (mut t Tableau) apply_z(a int) {
	wc := t.word_count
	w := a >> 6
	mask := u64(1) << u64(a & 63)
	rows := 2 * t.n_qubits
	for r in 0 .. rows {
		if (t.x_words[r * wc + w] & mask) != 0 {
			t.phases[r] ^= 1
		}
	}
}

fn (mut t Tableau) apply_y(a int) {
	wc := t.word_count
	w := a >> 6
	mask := u64(1) << u64(a & 63)
	rows := 2 * t.n_qubits
	for r in 0 .. rows {
		idx := r * wc + w
		xa := (t.x_words[idx] & mask) != 0
		za := (t.z_words[idx] & mask) != 0
		if xa != za {
			t.phases[r] ^= 1
		}
	}
}

fn (mut t Tableau) apply_sx(a int) {
	wc := t.word_count
	w := a >> 6
	mask := u64(1) << u64(a & 63)
	rows := 2 * t.n_qubits
	for r in 0 .. rows {
		idx := r * wc + w
		xa := (t.x_words[idx] & mask) != 0
		za := (t.z_words[idx] & mask) != 0
		if za && !xa {
			t.phases[r] ^= 1
		}
		if za {
			t.x_words[idx] ^= mask
		}
	}
}

fn (mut t Tableau) apply_cx(c int, tgt int) {
	wc := t.word_count
	wc_idx := c >> 6
	wt_idx := tgt >> 6
	mask_c := u64(1) << u64(c & 63)
	mask_t := u64(1) << u64(tgt & 63)
	rows := 2 * t.n_qubits
	for r in 0 .. rows {
		base := r * wc
		xc := (t.x_words[base + wc_idx] & mask_c) != 0
		zc := (t.z_words[base + wc_idx] & mask_c) != 0
		xt := (t.x_words[base + wt_idx] & mask_t) != 0
		zt := (t.z_words[base + wt_idx] & mask_t) != 0
		if xc && zt && (xt == zc) {
			t.phases[r] ^= 1
		}
		if xc {
			t.x_words[base + wt_idx] ^= mask_t
		}
		if zt {
			t.z_words[base + wc_idx] ^= mask_c
		}
	}
}

fn (mut t Tableau) apply_swap(a int, b int) {
	wc := t.word_count
	wa := a >> 6
	wb := b >> 6
	mask_a := u64(1) << u64(a & 63)
	mask_b := u64(1) << u64(b & 63)
	rows := 2 * t.n_qubits
	for r in 0 .. rows {
		base := r * wc
		xa := (t.x_words[base + wa] & mask_a) != 0
		xb := (t.x_words[base + wb] & mask_b) != 0
		if xa != xb {
			t.x_words[base + wa] ^= mask_a
			t.x_words[base + wb] ^= mask_b
		}
		za := (t.z_words[base + wa] & mask_a) != 0
		zb := (t.z_words[base + wb] & mask_b) != 0
		if za != zb {
			t.z_words[base + wa] ^= mask_a
			t.z_words[base + wb] ^= mask_b
		}
	}
}

fn (mut t Tableau) apply_clifford_unchecked(op quantum.Operation) {
	match op.kind {
		.id {}
		.x {
			t.apply_x(op.q0)
		}
		.y {
			t.apply_y(op.q0)
		}
		.z {
			t.apply_z(op.q0)
		}
		.h {
			t.apply_h(op.q0)
		}
		.s {
			t.apply_s(op.q0)
		}
		.sdg {
			t.apply_sdg(op.q0)
		}
		.sx {
			t.apply_sx(op.q0)
		}
		.cx {
			t.apply_cx(op.q0, op.q1)
		}
		.cz {
			t.apply_h(op.q1)
			t.apply_cx(op.q0, op.q1)
			t.apply_h(op.q1)
		}
		.cy {
			t.apply_sdg(op.q1)
			t.apply_cx(op.q0, op.q1)
			t.apply_s(op.q1)
		}
		.swap {
			t.apply_swap(op.q0, op.q1)
		}
		else {}
	}
}

fn validate_clifford_gate_op(op quantum.Operation, n_qubits int) ! {
	if op.kind == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'operation gate kind is unset')
	}
	if !op.kind.is_clifford() {
		return errors.new_literal(err_non_clifford_gate, .unsupported, 'non-Clifford operation rejected')
	}
	if op.q0 < 0 || op.q0 >= n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit index out of bounds')
	}
	if op.kind.arity() == 2 {
		if op.q1 < 0 || op.q1 >= n_qubits {
			return errors.new_literal(err_out_of_bounds, .invalid_input, 'target qubit index out of bounds')
		}
		if op.q0 == op.q1 {
			return errors.new_literal(err_duplicate_qubit, .invalid_input, 'duplicate qubit in two-qubit gate')
		}
	}
}

fn validate_circuit_for_tableau(c &quantum.Circuit, n_qubits int) ! {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if c.num_qubits() != n_qubits {
		return errors.new_literal(err_invalid_config, .invalid_input, 'circuit qubit count mismatch')
	}
	op_count := c.op_count()
	for i in 0 .. op_count {
		op := c.op_at(i)!
		if op.kind == .unset {
			return errors.new_literal(err_invalid_config, .invalid_input, 'operation gate kind is unset')
		}
		if op.kind.is_clifford() {
			validate_clifford_gate_op(op, n_qubits)!
		} else if op.kind == .reset || op.kind == .barrier {
			if op.q0 < 0 || op.q0 >= n_qubits {
				return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit index out of bounds')
			}
		} else if op.kind == .measure {
			if op.basis != .z {
				return errors.new_literal(err_unsupported_basis, .unsupported, 'stabilizer tableau only supports Z-basis measurement')
			}
			if op.q0 < 0 || op.q0 >= n_qubits {
				return errors.new_literal(err_out_of_bounds, .invalid_input, 'measured qubit out of bounds')
			}
			if op.cbit < 0 || op.cbit >= c.num_cbits() {
				return errors.new_literal(err_out_of_bounds, .invalid_input, 'classical bit index out of bounds')
			}
		} else {
			return errors.new_literal(err_non_clifford_gate, .unsupported, 'non-Clifford operation rejected')
		}
	}
}

// apply_gate applies a single Clifford gate Operation to t; fails closed on non-Clifford ops.
pub fn (mut t Tableau) apply_gate(op quantum.Operation) ! {
	if !t.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'tableau is uninitialized')
	}
	validate_clifford_gate_op(op, t.n_qubits)!
	t.apply_clifford_unchecked(op)
}

fn (mut t Tableau) measure_z_int(qubit int, mut rng random.Rng) !int {
	if !t.is_valid() || !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'tableau or rng is uninitialized')
	}
	if qubit < 0 || qubit >= t.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit index out of bounds')
	}
	n := t.n_qubits
	wc := t.word_count
	rows := 2 * n
	mut p := -1
	for row in n .. rows {
		if t.get_x(row, qubit) {
			p = row
			break
		}
	}
	if p >= 0 {
		for i in 0 .. rows {
			if i != p && t.get_x(i, qubit) {
				t.rowmult(i, p)
			}
		}
		destab_row := p - n
		for w in 0 .. wc {
			t.x_words[destab_row * wc + w] = t.x_words[p * wc + w]
			t.z_words[destab_row * wc + w] = t.z_words[p * wc + w]
			t.x_words[p * wc + w] = 0
			t.z_words[p * wc + w] = 0
		}
		t.phases[destab_row] = t.phases[p]
		t.z_words[p * wc + (qubit >> 6)] = u64(1) << u64(qubit & 63)
		rand_word := rng.next_u64()!
		outcome := u8(rand_word & 1)
		t.phases[p] = outcome
		return int(outcome)
	}
	scratch := rows
	for w in 0 .. wc {
		t.x_words[scratch * wc + w] = 0
		t.z_words[scratch * wc + w] = 0
	}
	t.phases[scratch] = 0
	for i in 0 .. n {
		if t.get_x(i, qubit) {
			t.rowmult(scratch, i + n)
		}
	}
	return int(t.phases[scratch])
}

// measure_z performs a projective Z-basis measurement on qubit using seeded rng.
pub fn (mut t Tableau) measure_z(qubit int, mut rng random.Rng) !u8 {
	out := t.measure_z_int(qubit, mut rng)!
	return u8(out)
}

// apply_circuit validates that every operation in c is Clifford/reset/barrier/Z-measure
// before mutating t, then executes c and returns classical bit outcomes (0 or 1).
pub fn (mut t Tableau) apply_circuit(c &quantum.Circuit, mut rng random.Rng) ![]u8 {
	if !t.is_valid() || !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'tableau or rng is uninitialized')
	}
	validate_circuit_for_tableau(c, t.n_qubits)!
	mut cbits := []u8{len: c.num_cbits()}
	unsafe {
		cbits.flags.set(.noslices)
	}
	op_count := c.op_count()
	for i in 0 .. op_count {
		op := c.op_at(i) or {
			unsafe {
				cbits.free()
			}
			return err
		}
		if op.kind.is_clifford() {
			t.apply_clifford_unchecked(op)
		} else if op.kind == .barrier {
			continue
		} else if op.kind == .reset {
			outcome := t.measure_z_int(op.q0, mut rng) or {
				unsafe {
					cbits.free()
				}
				return err
			}
			if outcome == 1 {
				t.apply_x(op.q0)
			}
		} else if op.kind == .measure {
			outcome := t.measure_z_int(op.q0, mut rng) or {
				unsafe {
					cbits.free()
				}
				return err
			}
			cbits[op.cbit] = u8(outcome)
		}
	}
	return cbits
}

fn (t &Tableau) symplectic_anticommutes(r1 int, r2 int) bool {
	wc := t.word_count
	off1 := r1 * wc
	off2 := r2 * wc
	mut acc := 0
	for w in 0 .. wc {
		cross := (t.x_words[off1 + w] & t.z_words[off2 + w]) ^ (t.z_words[off1 + w] & t.x_words[off2 + w])
		acc += bits.popcount_u64(cross)
	}
	return (acc & 1) == 1
}

// check_commutation verifies the symplectic invariant: all stabilizers commute
// pairwise and destabilizer i anticommutes solely with stabilizer i.
pub fn (t &Tableau) check_commutation() bool {
	if !t.is_valid() {
		return false
	}
	n := t.n_qubits
	rows := 2 * n
	for i in n .. rows {
		for j in i + 1 .. rows {
			if t.symplectic_anticommutes(i, j) {
				return false
			}
		}
	}
	for i in 0 .. n {
		for j in n .. rows {
			expected := j == i + n
			if t.symplectic_anticommutes(i, j) != expected {
				return false
			}
		}
	}
	return true
}

// destroy releases owned bit-packed tableau storage idempotently under -gc none.
pub fn (mut t Tableau) destroy() {
	if !t.initialized {
		t = Tableau{}
		return
	}
	unsafe {
		t.x_words.free()
		t.z_words.free()
		t.phases.free()
	}
	t = Tableau{}
}

// PauliFrame tracks O(n) bit-packed X/Z Pauli error propagation through Clifford circuits.
// Single owner; call destroy() idempotently under -gc none.
pub struct PauliFrame {
	n_qubits    int
	word_count  int
	initialized bool
mut:
	x_words []u64
	z_words []u64
}

// new_pauli_frame allocates a zeroed n-qubit PauliFrame within limits.
pub fn new_pauli_frame(num_qubits int, limits TableauLimits) !PauliFrame {
	limits.validate()!
	if num_qubits <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'num_qubits must be positive')
	}
	if num_qubits > limits.max_qubits {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'num_qubits exceeds TableauLimits.max_qubits')
	}
	if num_qubits > max_int - 63 {
		return errors.new_literal(err_overflow, .invalid_input, 'num_qubits overflow')
	}
	word_count := (num_qubits + 63) / 64
	if !memory.check_array_metadata_cap(word_count, 8) {
		return errors.new_literal(err_overflow, .invalid_input, 'pauli frame allocation exceeds metadata cap')
	}
	mut x_words := []u64{len: word_count}
	unsafe {
		x_words.flags.set(.noslices)
	}
	mut z_words := []u64{len: word_count}
	unsafe {
		z_words.flags.set(.noslices)
	}
	return PauliFrame{
		n_qubits:    num_qubits
		word_count:  word_count
		initialized: true
		x_words:     x_words
		z_words:     z_words
	}
}

// is_valid reports whether f is initialized and not destroyed.
pub fn (f &PauliFrame) is_valid() bool {
	return f.initialized && f.n_qubits > 0
}

// num_qubits returns the number of qubits tracked by f.
pub fn (f &PauliFrame) num_qubits() int {
	return f.n_qubits
}

// inject_error XOR-applies a single-qubit Pauli error (i, x, y, or z) on qubit.
pub fn (mut f PauliFrame) inject_error(qubit int, pauli PauliKind) ! {
	if !f.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'pauli frame is uninitialized')
	}
	if pauli == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'pauli kind is unset')
	}
	if qubit < 0 || qubit >= f.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit index out of bounds')
	}
	w := qubit >> 6
	mask := u64(1) << u64(qubit & 63)
	match pauli {
		.i {}
		.x {
			f.x_words[w] ^= mask
		}
		.z {
			f.z_words[w] ^= mask
		}
		.y {
			f.x_words[w] ^= mask
			f.z_words[w] ^= mask
		}
		.unset {}
	}
}

fn (mut f PauliFrame) apply_clifford_unchecked(op quantum.Operation) {
	match op.kind {
		.id, .x, .y, .z {}
		.h {
			w := op.q0 >> 6
			mask := u64(1) << u64(op.q0 & 63)
			xa := (f.x_words[w] & mask) != 0
			za := (f.z_words[w] & mask) != 0
			if xa != za {
				f.x_words[w] ^= mask
				f.z_words[w] ^= mask
			}
		}
		.s, .sdg {
			w := op.q0 >> 6
			mask := u64(1) << u64(op.q0 & 63)
			if (f.x_words[w] & mask) != 0 {
				f.z_words[w] ^= mask
			}
		}
		.sx {
			w := op.q0 >> 6
			mask := u64(1) << u64(op.q0 & 63)
			if (f.z_words[w] & mask) != 0 {
				f.x_words[w] ^= mask
			}
		}
		.cx {
			wc := op.q0 >> 6
			wt := op.q1 >> 6
			mc := u64(1) << u64(op.q0 & 63)
			mt := u64(1) << u64(op.q1 & 63)
			if (f.x_words[wc] & mc) != 0 {
				f.x_words[wt] ^= mt
			}
			if (f.z_words[wt] & mt) != 0 {
				f.z_words[wc] ^= mc
			}
		}
		.cz {
			wa := op.q0 >> 6
			wb := op.q1 >> 6
			ma := u64(1) << u64(op.q0 & 63)
			mb := u64(1) << u64(op.q1 & 63)
			xa := (f.x_words[wa] & ma) != 0
			xb := (f.x_words[wb] & mb) != 0
			if xb {
				f.z_words[wa] ^= ma
			}
			if xa {
				f.z_words[wb] ^= mb
			}
		}
		.cy {
			wc := op.q0 >> 6
			wt := op.q1 >> 6
			mc := u64(1) << u64(op.q0 & 63)
			mt := u64(1) << u64(op.q1 & 63)
			if (f.x_words[wt] & mt) != 0 {
				f.z_words[wt] ^= mt
			}
			if (f.x_words[wc] & mc) != 0 {
				f.x_words[wt] ^= mt
			}
			if (f.z_words[wt] & mt) != 0 {
				f.z_words[wc] ^= mc
			}
			if (f.x_words[wt] & mt) != 0 {
				f.z_words[wt] ^= mt
			}
		}
		.swap {
			wa := op.q0 >> 6
			wb := op.q1 >> 6
			ma := u64(1) << u64(op.q0 & 63)
			mb := u64(1) << u64(op.q1 & 63)
			xa := (f.x_words[wa] & ma) != 0
			xb := (f.x_words[wb] & mb) != 0
			if xa != xb {
				f.x_words[wa] ^= ma
				f.x_words[wb] ^= mb
			}
			za := (f.z_words[wa] & ma) != 0
			zb := (f.z_words[wb] & mb) != 0
			if za != zb {
				f.z_words[wa] ^= ma
				f.z_words[wb] ^= mb
			}
		}
		else {}
	}
}

// apply_gate conjugates the PauliFrame by a single Clifford gate Operation.
pub fn (mut f PauliFrame) apply_gate(op quantum.Operation) ! {
	if !f.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'pauli frame is uninitialized')
	}
	validate_clifford_gate_op(op, f.n_qubits)!
	f.apply_clifford_unchecked(op)
}

// apply_circuit validates and propagates f through all Clifford operations in c.
pub fn (mut f PauliFrame) apply_circuit(c &quantum.Circuit) ! {
	if !f.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'pauli frame is uninitialized')
	}
	validate_circuit_for_tableau(c, f.n_qubits)!
	op_count := c.op_count()
	for i in 0 .. op_count {
		op := c.op_at(i)!
		if op.kind.is_clifford() {
			f.apply_clifford_unchecked(op)
		} else if op.kind == .reset {
			w := op.q0 >> 6
			mask := u64(1) << u64(op.q0 & 63)
			f.x_words[w] &= ~mask
			f.z_words[w] &= ~mask
		}
	}
}

// measure_z_flip reports whether the accumulated X-frame flips a Z-basis measurement on qubit.
pub fn (f &PauliFrame) measure_z_flip(qubit int) !bool {
	if !f.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'pauli frame is uninitialized')
	}
	if qubit < 0 || qubit >= f.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit index out of bounds')
	}
	return (f.x_words[qubit >> 6] & (u64(1) << u64(qubit & 63))) != 0
}

// x_weight returns the Hamming weight of the X error bitvector.
pub fn (f &PauliFrame) x_weight() int {
	if !f.is_valid() {
		return 0
	}
	return int(bits.popcount_u64_slice(f.x_words))
}

// z_weight returns the Hamming weight of the Z error bitvector.
pub fn (f &PauliFrame) z_weight() int {
	if !f.is_valid() {
		return 0
	}
	return int(bits.popcount_u64_slice(f.z_words))
}

// clear zeroes all X and Z error bits without releasing backing storage.
pub fn (mut f PauliFrame) clear() {
	if !f.is_valid() {
		return
	}
	for i in 0 .. f.word_count {
		f.x_words[i] = 0
		f.z_words[i] = 0
	}
}

// destroy releases owned frame storage idempotently under -gc none.
pub fn (mut f PauliFrame) destroy() {
	if !f.initialized {
		f = PauliFrame{}
		return
	}
	unsafe {
		f.x_words.free()
		f.z_words.free()
	}
	f = PauliFrame{}
}

// Detector defines a QEC parity check over measurement indices with 3D space-time coordinates.
// Single owner; call destroy() idempotently under -gc none.
pub struct Detector {
	cx          f64
	cy          f64
	ct          f64
	initialized bool
mut:
	targets []int
}

// new_detector constructs a Detector from non-empty measurement indices and finite (x, y, t).
pub fn new_detector(targets []int, x f64, y f64, t f64) !Detector {
	if targets.len == 0 {
		return errors.new_literal(err_invalid_detector, .invalid_input, 'detector targets must be non-empty')
	}
	if targets.len > max_detector_targets {
		return errors.new_literal(err_invalid_detector, .invalid_input, 'detector targets exceed max_detector_targets')
	}
	if !is_finite_f64(x) || !is_finite_f64(y) || !is_finite_f64(t) {
		return errors.new_literal(err_invalid_detector, .invalid_input, 'detector coordinates must be finite')
	}
	for i in 0 .. targets.len {
		if targets[i] < 0 {
			return errors.new_literal(err_invalid_detector, .invalid_input, 'detector target index must be non-negative')
		}
		for j in i + 1 .. targets.len {
			if targets[i] == targets[j] {
				return errors.new_literal(err_invalid_detector, .invalid_input, 'duplicate detector target index')
			}
		}
	}
	mut owned := []int{len: targets.len}
	unsafe {
		owned.flags.set(.noslices)
	}
	for i in 0 .. targets.len {
		owned[i] = targets[i]
	}
	return Detector{
		cx:          x
		cy:          y
		ct:          t
		initialized: true
		targets:     owned
	}
}

// is_valid reports whether d is initialized and not destroyed.
pub fn (d &Detector) is_valid() bool {
	return d.initialized && d.targets.len > 0
}

// coord_x returns the detector spatial x-coordinate.
pub fn (d &Detector) coord_x() f64 {
	return d.cx
}

// coord_y returns the detector spatial y-coordinate.
pub fn (d &Detector) coord_y() f64 {
	return d.cy
}

// coord_t returns the detector time-round coordinate.
pub fn (d &Detector) coord_t() f64 {
	return d.ct
}

// target_count returns the number of measurement indices XORed by d.
pub fn (d &Detector) target_count() int {
	return d.targets.len
}

fn (d &Detector) evaluate_int(measurements []u8) !int {
	if !d.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'detector is uninitialized')
	}
	for idx in d.targets {
		if idx < 0 || idx >= measurements.len {
			return errors.new_literal(err_out_of_bounds, .invalid_input, 'detector target out of bounds')
		}
		if measurements[idx] > 1 {
			return errors.new_literal(err_invalid_config, .invalid_input, 'measurement value must be 0 or 1')
		}
	}
	mut parity := 0
	for idx in d.targets {
		parity ^= int(measurements[idx])
	}
	return parity
}

// evaluate computes the XOR parity of measurement outcomes referenced by d.
pub fn (d &Detector) evaluate(measurements []u8) !bool {
	p := d.evaluate_int(measurements)!
	return p == 1
}

// destroy releases owned detector targets idempotently under -gc none.
pub fn (mut d Detector) destroy() {
	if !d.initialized {
		d = Detector{}
		return
	}
	unsafe {
		d.targets.free()
	}
	d = Detector{}
}

// Syndrome wraps a collections.bitset.BitSet of triggered detector or parity check indices.
// Single owner; call destroy() idempotently under -gc none.
pub struct Syndrome {
	initialized bool
mut:
	bits bitset.BitSet
}

// new_syndrome allocates an all-zero Syndrome of length num_checks >= 1.
pub fn new_syndrome(num_checks int) !Syndrome {
	if num_checks <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'num_checks must be positive')
	}
	if num_checks > max_syndrome_checks {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'num_checks exceeds max_syndrome_checks')
	}
	bs := bitset.new_bit_set(num_checks)!
	return Syndrome{
		initialized: true
		bits:        bs
	}
}

// from_bitset clones bits into a new owned Syndrome.
pub fn from_bitset(src &bitset.BitSet) !Syndrome {
	if !src.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'bitset is uninitialized')
	}
	u := src.universe()
	if u <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'bitset universe must be positive')
	}
	if u > max_syndrome_checks {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'bitset universe exceeds max_syndrome_checks')
	}
	mut s := new_syndrome(u)!
	src.intersection_into(src, mut s.bits) or {
		s.destroy()
		return err
	}
	return s
}

// is_valid reports whether s is initialized and not destroyed.
pub fn (s &Syndrome) is_valid() bool {
	return s.initialized && s.bits.is_valid()
}

// len returns the number of detector/check positions in s.
pub fn (s &Syndrome) len() int {
	return if s.initialized { s.bits.universe() } else { 0 }
}

// weight returns the number of triggered (set) bits in s.
pub fn (s &Syndrome) weight() int {
	return if s.initialized { s.bits.count() } else { 0 }
}

// is_triggered reports whether check index is set in s.
pub fn (s &Syndrome) is_triggered(index int) !bool {
	if !s.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'syndrome is uninitialized')
	}
	if index < 0 || index >= s.bits.universe() {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'syndrome index out of bounds')
	}
	return s.bits.test(index)!
}

// set_triggered sets or clears check index in s.
pub fn (mut s Syndrome) set_triggered(index int, triggered bool) ! {
	if !s.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'syndrome is uninitialized')
	}
	if index < 0 || index >= s.bits.universe() {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'syndrome index out of bounds')
	}
	if triggered {
		s.bits.set(index)!
	} else {
		s.bits.clear_bit(index)!
	}
}

// copy_bits_into copies s's bit pattern into an equal-universe caller dst BitSet atomically.
pub fn (s &Syndrome) copy_bits_into(mut dst bitset.BitSet) ! {
	if !s.is_valid() || !dst.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'syndrome or destination bitset is uninitialized')
	}
	if s.bits.universe() != dst.universe() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'syndrome bitset universe mismatch')
	}
	s.bits.intersection_into(&s.bits, mut dst)!
}

// clone creates an independent owned copy of s.
pub fn (s &Syndrome) clone() !Syndrome {
	if !s.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'syndrome is uninitialized')
	}
	return from_bitset(&s.bits)
}

// destroy releases the owned BitSet idempotently under -gc none.
pub fn (mut s Syndrome) destroy() {
	if !s.initialized {
		s = Syndrome{}
		return
	}
	s.bits.destroy()
	s = Syndrome{}
}

// ShotBatch stores bit-packed measurement and detector outcomes across seeded Clifford shots.
// Single owner; call destroy() idempotently under -gc none.
pub struct ShotBatch {
	n_shots     int
	n_cbits     int
	n_detectors int
	rng_seed    u64
	initialized bool
mut:
	meas_bits []u8
	det_bits  []u8
}

// is_valid reports whether b is initialized and not destroyed.
pub fn (b &ShotBatch) is_valid() bool {
	return b.initialized && b.n_shots > 0
}

// shots returns the number of sampled shots in b.
pub fn (b &ShotBatch) shots() int {
	return b.n_shots
}

// num_cbits returns the classical bit width per shot.
pub fn (b &ShotBatch) num_cbits() int {
	return b.n_cbits
}

// num_detectors returns the number of evaluated detectors per shot.
pub fn (b &ShotBatch) num_detectors() int {
	return b.n_detectors
}

// seed returns the caller-provided deterministic PRNG seed recorded for b.
pub fn (b &ShotBatch) seed() u64 {
	return b.rng_seed
}

// measurement_at returns the classical bit value (0 or 1) at (shot, cbit).
pub fn (b &ShotBatch) measurement_at(shot int, cbit int) !u8 {
	if !b.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'shot batch is uninitialized')
	}
	if shot < 0 || shot >= b.n_shots || cbit < 0 || cbit >= b.n_cbits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'shot or cbit index out of bounds')
	}
	return b.meas_bits[shot * b.n_cbits + cbit]
}

// detector_at returns whether detector det triggered on shot.
pub fn (b &ShotBatch) detector_at(shot int, det int) !bool {
	if !b.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'shot batch is uninitialized')
	}
	if shot < 0 || shot >= b.n_shots || det < 0 || det >= b.n_detectors {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'shot or detector index out of bounds')
	}
	return b.det_bits[shot * b.n_detectors + det] != 0
}

// syndrome_at materializes the detector Syndrome for a given shot.
pub fn (b &ShotBatch) syndrome_at(shot int) !Syndrome {
	if !b.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'shot batch is uninitialized')
	}
	if shot < 0 || shot >= b.n_shots {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'shot index out of bounds')
	}
	if b.n_detectors <= 0 {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'shot batch has no detectors')
	}
	mut syn := new_syndrome(b.n_detectors)!
	base := shot * b.n_detectors
	for d in 0 .. b.n_detectors {
		if b.det_bits[base + d] != 0 {
			syn.set_triggered(d, true) or {
				syn.destroy()
				return err
			}
		}
	}
	return syn
}

// destroy releases owned shot buffers idempotently under -gc none.
pub fn (mut b ShotBatch) destroy() {
	if !b.initialized {
		b = ShotBatch{}
		return
	}
	unsafe {
		b.meas_bits.free()
		b.det_bits.free()
	}
	b = ShotBatch{}
}

// sample_circuit executes Clifford circuit c for shots independent trials using
// kernels.random seeded with (seed, algo), evaluating all detectors per shot.
pub fn sample_circuit(c &quantum.Circuit, detectors []Detector, shots int, seed u64, algo random.Algorithm, limits TableauLimits) !ShotBatch {
	limits.validate()!
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if algo == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'rng algorithm is unset')
	}
	if shots <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'shots must be positive')
	}
	if shots > limits.max_shots {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'shots exceeds TableauLimits.max_shots')
	}
	n_qubits := c.num_qubits()
	if n_qubits <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'circuit qubit count must be positive')
	}
	if n_qubits > limits.max_qubits {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'circuit qubits exceed TableauLimits.max_qubits')
	}
	n_cbits := c.num_cbits()
	n_detectors := detectors.len
	for d in detectors {
		if !d.is_valid() {
			return errors.new_literal(err_invalid_detector, .invalid_input, 'detector is uninitialized')
		}
		for idx in d.targets {
			if idx < 0 || idx >= n_cbits {
				return errors.new_literal(err_invalid_detector, .invalid_input, 'detector target exceeds circuit cbits')
			}
		}
	}
	validate_circuit_for_tableau(c, n_qubits)!

	total_meas := checked_mul_int(shots, n_cbits)!
	total_dets := checked_mul_int(shots, n_detectors)!
	if total_meas > 0 && !memory.check_array_metadata_cap(total_meas, 1) {
		return errors.new_literal(err_overflow, .invalid_input, 'measurement batch exceeds metadata cap')
	}
	if total_dets > 0 && !memory.check_array_metadata_cap(total_dets, 1) {
		return errors.new_literal(err_overflow, .invalid_input, 'detector batch exceeds metadata cap')
	}

	mut tab := new_tableau(n_qubits, limits)!
	defer {
		tab.destroy()
	}
	mut rng := random.seeded(random.seed_from_u64(seed), algo)!
	mut meas_bits := []u8{len: total_meas}
	unsafe {
		meas_bits.flags.set(.noslices)
	}
	mut det_bits := []u8{len: total_dets}
	unsafe {
		det_bits.flags.set(.noslices)
	}
	mut ok := false
	defer {
		if !ok {
			unsafe {
				meas_bits.free()
				det_bits.free()
			}
		}
	}

	for s in 0 .. shots {
		tab.reset()!
		mut outcome := tab.apply_circuit(c, mut rng)!
		meas_base := s * n_cbits
		for cb in 0 .. n_cbits {
			meas_bits[meas_base + cb] = outcome[cb]
		}
		det_base := s * n_detectors
		for d_idx in 0 .. n_detectors {
			triggered := detectors[d_idx].evaluate_int(outcome) or {
				unsafe {
					outcome.free()
				}
				return err
			}
			det_bits[det_base + d_idx] = u8(triggered)
		}
		unsafe {
			outcome.free()
		}
	}
	ok = true
	return ShotBatch{
		n_shots:     shots
		n_cbits:     n_cbits
		n_detectors: n_detectors
		rng_seed:    seed
		initialized: true
		meas_bits:   meas_bits
		det_bits:    det_bits
	}
}
