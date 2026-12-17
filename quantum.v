// Module quantum implements the root V6 `quantum` surface: portable gate-based
// quantum circuit IR, exact Complex value arithmetic, circuit-scoped QubitId
// and ClassicalBitId handles, register layout, and structural validation.
// Classical IR only; no physical qubit hardware is claimed.
module quantum

import base.errors
import math
import memory
import sync.stdatomic

// version is the current library release version matching v.mod.
pub const version = '0.2.1'

// Local stable error codes for root module quantum (210000..210099).
pub const err_invalid_config = 210001
pub const err_uninitialized = 210002
pub const err_out_of_bounds = 210003
pub const err_cross_circuit_handle = 210004
pub const err_duplicate_qubit = 210005
pub const err_invalid_gate = 210006
pub const err_non_finite_param = 210007
pub const err_limit_exceeded = 210008
pub const err_duplicate_register = 210009
pub const err_buffer_too_small = 210010

// max_register_name_bytes caps QASM-compatible register identifier lengths.
pub const max_register_name_bytes = 64

// has_physical_qubit_hardware reports whether quantum controls physical qubit
// hardware directly. Always false: classical IR and simulation library only.
pub fn has_physical_qubit_hardware() bool {
	return false
}

// Complex represents an IEEE-754 double-precision complex amplitude (re + i*im).
// Pure 16-byte value type with zero heap allocations.
pub struct Complex {
pub:
	re f64
	im f64
}

// new_complex validates finiteness of re and im and constructs a Complex value.
pub fn new_complex(re f64, im f64) !Complex {
	if !math.is_finite(re) || !math.is_finite(im) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'complex component must be finite')
	}
	return Complex{
		re: re
		im: im
	}
}

// complex_zero returns the additive identity 0 + 0i.
pub fn complex_zero() Complex {
	return Complex{
		re: 0.0
		im: 0.0
	}
}

// complex_one returns the multiplicative identity 1 + 0i.
pub fn complex_one() Complex {
	return Complex{
		re: 1.0
		im: 0.0
	}
}

// complex_i returns the imaginary unit 0 + 1i.
pub fn complex_i() Complex {
	return Complex{
		re: 0.0
		im: 1.0
	}
}

// add returns c + other.
pub fn (c Complex) add(other Complex) Complex {
	return Complex{
		re: c.re + other.re
		im: c.im + other.im
	}
}

// sub returns c - other.
pub fn (c Complex) sub(other Complex) Complex {
	return Complex{
		re: c.re - other.re
		im: c.im - other.im
	}
}

// mul returns the complex product c * other.
pub fn (c Complex) mul(other Complex) Complex {
	return Complex{
		re: c.re * other.re - c.im * other.im
		im: c.re * other.im + c.im * other.re
	}
}

// conj returns the complex conjugate re - i*im.
pub fn (c Complex) conj() Complex {
	return Complex{
		re: c.re
		im: -c.im
	}
}

// scale multiplies c by a real scalar factor.
pub fn (c Complex) scale(factor f64) Complex {
	return Complex{
		re: c.re * factor
		im: c.im * factor
	}
}

// norm_sq returns |c|^2 = re*re + im*im.
pub fn (c Complex) norm_sq() f64 {
	return c.re * c.re + c.im * c.im
}

// abs returns the Euclidean modulus |c|.
pub fn (c Complex) abs() f64 {
	return math.hypot(c.re, c.im)
}

// is_finite reports whether both re and im are finite IEEE-754 floats.
pub fn (c Complex) is_finite() bool {
	return math.is_finite(c.re) && math.is_finite(c.im)
}

// approx_eq reports whether |c - other| <= tol for non-negative finite tol.
pub fn (c Complex) approx_eq(other Complex, tol f64) bool {
	if !math.is_finite(tol) || tol < 0.0 || !c.is_finite() || !other.is_finite() {
		return false
	}
	return c.sub(other).abs() <= tol
}

// GateKind identifies a circuit operation. Zero value .unset fails closed.
pub enum GateKind {
	unset
	id
	x
	y
	z
	h
	s
	sdg
	t
	tdg
	sx
	rx
	ry
	rz
	phase
	u3
	cx
	cy
	cz
	swap
	ccx
	reset
	barrier
	measure
}

// arity returns the number of qubit operands required by g (0 for .unset).
pub fn (g GateKind) arity() int {
	return match g {
		.unset { 0 }
		.cx, .cy, .cz, .swap { 2 }
		.ccx { 3 }
		else { 1 }
	}
}

// param_count returns the number of real angle parameters required by g.
pub fn (g GateKind) param_count() int {
	return match g {
		.rx, .ry, .rz, .phase { 1 }
		.u3 { 3 }
		else { 0 }
	}
}

// is_clifford reports whether g is a Clifford unitary gate.
pub fn (g GateKind) is_clifford() bool {
	return match g {
		.id, .x, .y, .z, .h, .s, .sdg, .sx, .cx, .cy, .cz, .swap { true }
		else { false }
	}
}

// is_unitary reports whether g is a unitary quantum gate.
pub fn (g GateKind) is_unitary() bool {
	return match g {
		.unset, .reset, .barrier, .measure { false }
		else { true }
	}
}

// is_measurement reports whether g is a measurement operation.
pub fn (g GateKind) is_measurement() bool {
	return g == .measure
}

// name returns the canonical lowercase OpenQASM-aligned identifier for g.
pub fn (g GateKind) name() string {
	return match g {
		.unset { '' }
		.id { 'id' }
		.x { 'x' }
		.y { 'y' }
		.z { 'z' }
		.h { 'h' }
		.s { 's' }
		.sdg { 'sdg' }
		.t { 't' }
		.tdg { 'tdg' }
		.sx { 'sx' }
		.rx { 'rx' }
		.ry { 'ry' }
		.rz { 'rz' }
		.phase { 'p' }
		.u3 { 'u3' }
		.cx { 'cx' }
		.cy { 'cy' }
		.cz { 'cz' }
		.swap { 'swap' }
		.ccx { 'ccx' }
		.reset { 'reset' }
		.barrier { 'barrier' }
		.measure { 'measure' }
	}
}

// Basis selects the single-qubit projective measurement basis. Zero value .unset fails closed.
pub enum Basis {
	unset
	z
	x
	y
}

// RegisterKind distinguishes quantum and classical register slices. Zero value .unset fails closed.
pub enum RegisterKind {
	unset
	quantum
	classical
}

// QubitId is an opaque circuit-scoped qubit handle that cannot cross circuits.
// Zero value QubitId{} is invalid (is_valid() == false). Pure value type.
pub struct QubitId {
	cid u64
	idx int
}

// is_valid reports whether q has a non-zero circuit ID and non-negative index.
// Liveness and circuit ownership are checked when q is passed to a Circuit method.
pub fn (q QubitId) is_valid() bool {
	return q.cid != 0 && q.idx >= 0
}

// index returns the zero-based qubit index within its owning circuit.
pub fn (q QubitId) index() int {
	return q.idx
}

// circuit_id returns the unique identifier of the owning circuit.
pub fn (q QubitId) circuit_id() u64 {
	return q.cid
}

// ClassicalBitId is an opaque circuit-scoped classical bit handle.
// Zero value ClassicalBitId{} is invalid (is_valid() == false). Pure value type.
pub struct ClassicalBitId {
	cid u64
	idx int
}

// is_valid reports whether c refers to a live handle constructed by a Circuit.
pub fn (c ClassicalBitId) is_valid() bool {
	return c.cid != 0 && c.idx >= 0
}

// index returns the zero-based classical bit index within its owning circuit.
pub fn (c ClassicalBitId) index() int {
	return c.idx
}

// circuit_id returns the unique identifier of the owning circuit.
pub fn (c ClassicalBitId) circuit_id() u64 {
	return c.cid
}

// RegisterRange describes a contiguous slice of qubits or classical bits inside a Circuit.
// Pure value type with zero heap allocations.
pub struct RegisterRange {
	cid       u64
	reg_kind  RegisterKind
	reg_start int
	reg_size  int
}

// is_valid reports whether r was created by a Circuit with positive size.
pub fn (r RegisterRange) is_valid() bool {
	return r.cid != 0 && r.reg_kind != .unset && r.reg_start >= 0 && r.reg_size > 0
}

// kind returns the RegisterKind (.quantum or .classical) of r.
pub fn (r RegisterRange) kind() RegisterKind {
	return r.reg_kind
}

// start returns the starting index of r in its circuit.
pub fn (r RegisterRange) start() int {
	return r.reg_start
}

// size returns the number of elements in r.
pub fn (r RegisterRange) size() int {
	return r.reg_size
}

// circuit_id returns the owning circuit identifier.
pub fn (r RegisterRange) circuit_id() u64 {
	return r.cid
}

// Operation represents one validated gate, reset, barrier, or measurement instruction.
// Pure value type with zero heap allocations.
pub struct Operation {
pub:
	kind  GateKind
	q0    int
	q1    int = -1
	q2    int = -1
	cbit  int = -1
	basis Basis
	theta f64
	phi   f64
	lam   f64
}

// validate_for checks op arity, distinct qubit indices, classical bit index,
// measurement basis, and parameter finiteness against (num_qubits, num_cbits).
pub fn (op Operation) validate_for(num_qubits int, num_cbits int) ! {
	if num_qubits < 1 || num_cbits < 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid circuit dimensions')
	}
	if op.kind == .unset {
		return errors.new_literal(err_invalid_gate, .invalid_input, 'operation gate kind is unset')
	}
	if !math.is_finite(op.theta) || !math.is_finite(op.phi) || !math.is_finite(op.lam) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'non-finite gate parameter')
	}
	match op.kind.arity() {
		1 {
			if op.q0 < 0 || op.q0 >= num_qubits {
				return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit index out of bounds')
			}
			if op.kind == .measure {
				if op.basis == .unset {
					return errors.new_literal(err_invalid_gate, .invalid_input, 'measurement basis is unset')
				}
				if op.cbit < 0 || op.cbit >= num_cbits {
					return errors.new_literal(err_out_of_bounds, .invalid_input, 'classical bit index out of bounds')
				}
			}
		}
		2 {
			if op.q0 < 0 || op.q0 >= num_qubits || op.q1 < 0 || op.q1 >= num_qubits {
				return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit index out of bounds')
			}
			if op.q0 == op.q1 {
				return errors.new_literal(err_duplicate_qubit, .invalid_input, 'duplicate qubit index in two-qubit gate')
			}
		}
		3 {
			if op.q0 < 0 || op.q0 >= num_qubits || op.q1 < 0 || op.q1 >= num_qubits
				|| op.q2 < 0 || op.q2 >= num_qubits {
				return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit index out of bounds')
			}
			if op.q0 == op.q1 || op.q0 == op.q2 || op.q1 == op.q2 {
				return errors.new_literal(err_duplicate_qubit, .invalid_input, 'duplicate qubit index in three-qubit gate')
			}
		}
		else {
			return errors.new_literal(err_invalid_gate, .invalid_input, 'invalid gate arity')
		}
	}
}

// single_qubit_matrix evaluates the 2x2 unitary matrix (u00, u01, u10, u11) of
// a single-qubit unitary Operation. Fails closed on non-unitary or multi-qubit ops.
pub fn single_qubit_matrix(op Operation) !(Complex, Complex, Complex, Complex) {
	if !op.kind.is_unitary() || op.kind.arity() != 1 {
		return errors.new_literal(err_invalid_gate, .invalid_input, 'operation is not a single-qubit unitary gate')
	}
	if !math.is_finite(op.theta) || !math.is_finite(op.phi) || !math.is_finite(op.lam) {
		return errors.new_literal(err_non_finite_param, .invalid_input, 'non-finite gate parameter')
	}
	match op.kind {
		.id {
			return complex_one(), complex_zero(), complex_zero(), complex_one()
		}
		.x {
			return complex_zero(), complex_one(), complex_one(), complex_zero()
		}
		.y {
			return complex_zero(), Complex{
				re: 0.0
				im: -1.0
			}, complex_i(), complex_zero()
		}
		.z {
			return complex_one(), complex_zero(), complex_zero(), Complex{
				re: -1.0
				im: 0.0
			}
		}
		.h {
			inv_sq2 := 1.0 / math.sqrt2
			p := Complex{
				re: inv_sq2
				im: 0.0
			}
			m := Complex{
				re: -inv_sq2
				im: 0.0
			}
			return p, p, p, m
		}
		.s {
			return complex_one(), complex_zero(), complex_zero(), complex_i()
		}
		.sdg {
			return complex_one(), complex_zero(), complex_zero(), Complex{
				re: 0.0
				im: -1.0
			}
		}
		.t {
			ang := math.pi / 4.0
			return complex_one(), complex_zero(), complex_zero(), Complex{
				re: math.cos(ang)
				im: math.sin(ang)
			}
		}
		.tdg {
			ang := -math.pi / 4.0
			return complex_one(), complex_zero(), complex_zero(), Complex{
				re: math.cos(ang)
				im: math.sin(ang)
			}
		}
		.sx {
			pp := Complex{
				re: 0.5
				im: 0.5
			}
			pm := Complex{
				re: 0.5
				im: -0.5
			}
			return pp, pm, pm, pp
		}
		.rx {
			half := op.theta * 0.5
			c := Complex{
				re: math.cos(half)
				im: 0.0
			}
			ms := Complex{
				re: 0.0
				im: -math.sin(half)
			}
			return c, ms, ms, c
		}
		.ry {
			half := op.theta * 0.5
			c := Complex{
				re: math.cos(half)
				im: 0.0
			}
			s := math.sin(half)
			return c, Complex{
				re: -s
				im: 0.0
			}, Complex{
				re: s
				im: 0.0
			}, c
		}
		.rz {
			half := op.theta * 0.5
			c := math.cos(half)
			s := math.sin(half)
			return Complex{
				re: c
				im: -s
			}, complex_zero(), complex_zero(), Complex{
				re: c
				im: s
			}
		}
		.phase {
			return complex_one(), complex_zero(), complex_zero(), Complex{
				re: math.cos(op.lam)
				im: math.sin(op.lam)
			}
		}
		.u3 {
			half := op.theta * 0.5
			c := math.cos(half)
			s := math.sin(half)
			cis_phi := Complex{
				re: math.cos(op.phi)
				im: math.sin(op.phi)
			}
			cis_lam := Complex{
				re: math.cos(op.lam)
				im: math.sin(op.lam)
			}
			cis_pl := cis_phi.mul(cis_lam)
			u00 := Complex{
				re: c
				im: 0.0
			}
			u01 := Complex{
				re: -cis_lam.re * s
				im: -cis_lam.im * s
			}
			u10 := Complex{
				re: cis_phi.re * s
				im: cis_phi.im * s
			}
			u11 := cis_pl.scale(c)
			return u00, u01, u10, u11
		}
		else {
			return errors.new_literal(err_invalid_gate, .invalid_input, 'operation is not a single-qubit unitary gate')
		}
	}
}

// CircuitLimits sets explicit capacity ceilings for Circuit construction and growth.
// Zero value fails validate() closed.
pub struct CircuitLimits {
pub:
	max_qubits    int
	max_cbits     int
	max_ops       int
	max_registers int
}

// validate checks that all CircuitLimits fields are strictly positive.
pub fn (l CircuitLimits) validate() ! {
	if l.max_qubits <= 0 || l.max_cbits <= 0 || l.max_ops <= 0 || l.max_registers <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'circuit limits must be strictly positive')
	}
}

// preset_circuit_limits constructs explicit CircuitLimits from (max_qubits, max_ops)
// with max_cbits == max_qubits and max_registers == max_qubits * 2.
pub fn preset_circuit_limits(max_qubits int, max_ops int) !CircuitLimits {
	if max_qubits <= 0 || max_ops <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_qubits and max_ops must be strictly positive')
	}
	mr := memory.checked_mul_u64(u64(max_qubits), 2) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_qubits overflow')
	}
	if mr > u64(max_int) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_registers exceeds max_int')
	}
	return CircuitLimits{
		max_qubits:    max_qubits
		max_cbits:     max_qubits
		max_ops:       max_ops
		max_registers: int(mr)
	}
}

struct CircuitIdCounter {
mut:
	next u64 = 1
}

const circuit_id_counter = CircuitIdCounter{}

fn next_circuit_id() !u64 {
	ptr := unsafe { &u64(&circuit_id_counter.next) }
	for {
		cur := stdatomic.load_u64(ptr)
		if cur == 0 || cur == max_u64 {
			return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'circuit id overflow')
		}
		if stdatomic.compare_and_swap_u64(ptr, cur, cur + 1) {
			return cur
		}
	}
	return 0
}

fn is_valid_register_name(name string) bool {
	if name == '' || name.len > max_register_name_bytes {
		return false
	}
	b0 := name[0]
	if b0 < `a` || b0 > `z` {
		return false
	}
	for i := 1; i < name.len; i++ {
		b := name[i]
		is_lower := b >= `a` && b <= `z`
		is_upper := b >= `A` && b <= `Z`
		is_digit := b >= `0` && b <= `9`
		if !is_lower && !is_upper && !is_digit && b != `_` {
			return false
		}
	}
	return true
}

fn append_op_bounded(mut ops []Operation, op Operation, max_ops int) ! {
	if ops.len >= max_ops {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'operation limit exceeded')
	}
	if ops.len < ops.cap {
		ops << op
		return
	}
	mut new_cap := if ops.cap == 0 { 8 } else { ops.cap * 2 }
	if new_cap > max_ops || new_cap < ops.cap {
		new_cap = max_ops
	}
	mut next_ops := []Operation{cap: new_cap}
	unsafe {
		next_ops.flags.set(.noslices)
	}
	for i in 0 .. ops.len {
		next_ops << ops[i]
	}
	next_ops << op
	unsafe {
		ops.free()
		ops = next_ops
	}
}

fn append_reg_bounded(mut regs []RegisterEntry, reg RegisterEntry, max_regs int) ! {
	if regs.len >= max_regs {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'register limit exceeded')
	}
	if regs.len < regs.cap {
		regs << reg
		return
	}
	mut new_cap := if regs.cap == 0 { 4 } else { regs.cap * 2 }
	if new_cap > max_regs || new_cap < regs.cap {
		new_cap = max_regs
	}
	mut next_regs := []RegisterEntry{cap: new_cap}
	unsafe {
		next_regs.flags.set(.noslices)
	}
	for i in 0 .. regs.len {
		next_regs << regs[i]
	}
	next_regs << reg
	unsafe {
		regs.free()
		regs = next_regs
	}
}

fn (c &Circuit) check_qubit(q QubitId) !int {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if !q.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'qubit handle is uninitialized')
	}
	if q.cid != c.cid {
		return errors.new_literal(err_cross_circuit_handle, .conflict, 'qubit handle belongs to a different circuit')
	}
	if q.idx < 0 || q.idx >= c.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit index out of bounds')
	}
	return q.idx
}

fn (c &Circuit) check_cbit(cb ClassicalBitId) !int {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if !cb.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'classical bit handle is uninitialized')
	}
	if cb.cid != c.cid {
		return errors.new_literal(err_cross_circuit_handle, .conflict, 'classical bit handle belongs to a different circuit')
	}
	if cb.idx < 0 || cb.idx >= c.n_cbits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'classical bit index out of bounds')
	}
	return cb.idx
}

struct RegisterEntry {
	name  string
	range RegisterRange
}

// Circuit is a single-owner, bounded gate-based quantum circuit IR container.
// Call destroy() idempotently under -gc none; do not shallow-copy after construction.
pub struct Circuit {
	cid         u64
	n_qubits    int
	n_cbits     int
	lim         CircuitLimits
	initialized bool
mut:
	ops           []Operation
	regs          []RegisterEntry
	next_qreg_off int
	next_creg_off int
}

// new_circuit constructs an empty Circuit with num_qubits >= 1, num_cbits >= 0,
// and validated CircuitLimits.
pub fn new_circuit(num_qubits int, num_cbits int, limits CircuitLimits) !Circuit {
	limits.validate()!
	if num_qubits < 1 || num_cbits < 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid circuit qubit or cbit count')
	}
	if num_qubits > limits.max_qubits || num_cbits > limits.max_cbits {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'circuit dimensions exceed configured limits')
	}
	cid := next_circuit_id()!
	return Circuit{
		cid:         cid
		n_qubits:    num_qubits
		n_cbits:     num_cbits
		lim:         limits
		initialized: true
	}
}

// is_valid reports whether c is initialized and has not been destroyed.
pub fn (c &Circuit) is_valid() bool {
	return c.initialized && c.cid != 0 && c.n_qubits > 0
}

// id returns the unique circuit identifier (0 if uninitialized).
pub fn (c &Circuit) id() u64 {
	return c.cid
}

// num_qubits returns the number of qubits in c.
pub fn (c &Circuit) num_qubits() int {
	return c.n_qubits
}

// num_cbits returns the number of classical bits in c.
pub fn (c &Circuit) num_cbits() int {
	return c.n_cbits
}

// limits returns the explicit CircuitLimits configured for c.
pub fn (c &Circuit) limits() CircuitLimits {
	return c.lim
}

// qubit returns a circuit-scoped QubitId handle for 0 <= index < num_qubits().
pub fn (c &Circuit) qubit(index int) !QubitId {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if index < 0 || index >= c.n_qubits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'qubit index out of bounds')
	}
	return QubitId{
		cid: c.cid
		idx: index
	}
}

// cbit returns a circuit-scoped ClassicalBitId handle for 0 <= index < num_cbits().
pub fn (c &Circuit) cbit(index int) !ClassicalBitId {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if index < 0 || index >= c.n_cbits {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'classical bit index out of bounds')
	}
	return ClassicalBitId{
		cid: c.cid
		idx: index
	}
}

// register_quantum allocates a named contiguous quantum register slice within c.
pub fn (mut c Circuit) register_quantum(name string, size int) !RegisterRange {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if !is_valid_register_name(name) || size <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid quantum register name or size')
	}
	for entry in c.regs {
		if entry.name == name {
			return errors.new_literal(err_duplicate_register, .conflict, 'duplicate register name')
		}
	}
	if c.regs.len >= c.lim.max_registers {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'register limit exceeded')
	}
	if size > c.n_qubits - c.next_qreg_off {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'quantum register exceeds circuit qubits')
	}
	range := RegisterRange{
		cid:       c.cid
		reg_kind:  .quantum
		reg_start: c.next_qreg_off
		reg_size:  size
	}
	mut owned_name := name.clone()
	mut ok := false
	defer {
		if !ok {
			unsafe { owned_name.free() }
		}
	}
	append_reg_bounded(mut c.regs, RegisterEntry{
		name:  owned_name
		range: range
	}, c.lim.max_registers)!
	ok = true
	c.next_qreg_off += size
	return range
}

// register_classical allocates a named contiguous classical register slice within c.
pub fn (mut c Circuit) register_classical(name string, size int) !RegisterRange {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if !is_valid_register_name(name) || size <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid classical register name or size')
	}
	for entry in c.regs {
		if entry.name == name {
			return errors.new_literal(err_duplicate_register, .conflict, 'duplicate register name')
		}
	}
	if c.regs.len >= c.lim.max_registers {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'register limit exceeded')
	}
	if size > c.n_cbits - c.next_creg_off {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'classical register exceeds circuit classical bits')
	}
	range := RegisterRange{
		cid:       c.cid
		reg_kind:  .classical
		reg_start: c.next_creg_off
		reg_size:  size
	}
	mut owned_name := name.clone()
	mut ok := false
	defer {
		if !ok {
			unsafe { owned_name.free() }
		}
	}
	append_reg_bounded(mut c.regs, RegisterEntry{
		name:  owned_name
		range: range
	}, c.lim.max_registers)!
	ok = true
	c.next_creg_off += size
	return range
}

// register_count returns the number of declared quantum and classical registers.
pub fn (c &Circuit) register_count() int {
	return c.regs.len
}

// register_at returns the RegisterRange at 0 <= index < register_count().
pub fn (c &Circuit) register_at(index int) !RegisterRange {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if index < 0 || index >= c.regs.len {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'register index out of bounds')
	}
	return c.regs[index].range
}

// copy_register_name_into copies the ASCII register name at index into dst atomically.
// Leaves dst untouched when index is out of bounds or dst.len is too small.
pub fn (c &Circuit) copy_register_name_into(index int, mut dst []u8) !int {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if index < 0 || index >= c.regs.len {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'register index out of bounds')
	}
	nm := c.regs[index].name
	if dst.len < nm.len {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small')
	}
	for i in 0 .. nm.len {
		dst[i] = nm[i]
	}
	return nm.len
}

// add_op validates op against c's dimensions and limits and appends it atomically.
pub fn (mut c Circuit) add_op(op Operation) ! {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	op.validate_for(c.n_qubits, c.n_cbits)!
	append_op_bounded(mut c.ops, op, c.lim.max_ops)!
}

// id_gate appends an identity gate on qubit q.
pub fn (mut c Circuit) id_gate(q QubitId) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .id
		q0:   qi
	})!
}

// x appends a Pauli-X gate on qubit q.
pub fn (mut c Circuit) x(q QubitId) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .x
		q0:   qi
	})!
}

// y appends a Pauli-Y gate on qubit q.
pub fn (mut c Circuit) y(q QubitId) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .y
		q0:   qi
	})!
}

// z appends a Pauli-Z gate on qubit q.
pub fn (mut c Circuit) z(q QubitId) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .z
		q0:   qi
	})!
}

// h appends a Hadamard gate on qubit q.
pub fn (mut c Circuit) h(q QubitId) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .h
		q0:   qi
	})!
}

// s appends a Clifford phase (S = sqrt(Z)) gate on qubit q.
pub fn (mut c Circuit) s(q QubitId) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .s
		q0:   qi
	})!
}

// sdg appends an inverse Clifford phase (S-dagger) gate on qubit q.
pub fn (mut c Circuit) sdg(q QubitId) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .sdg
		q0:   qi
	})!
}

// t appends a non-Clifford T (pi/8) gate on qubit q.
pub fn (mut c Circuit) t(q QubitId) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .t
		q0:   qi
	})!
}

// tdg appends an inverse T-dagger gate on qubit q.
pub fn (mut c Circuit) tdg(q QubitId) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .tdg
		q0:   qi
	})!
}

// sx appends a sqrt(X) Clifford gate on qubit q.
pub fn (mut c Circuit) sx(q QubitId) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .sx
		q0:   qi
	})!
}

// rx appends an X-axis rotation RX(theta) on qubit q.
pub fn (mut c Circuit) rx(q QubitId, theta f64) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind:  .rx
		q0:    qi
		theta: theta
	})!
}

// ry appends a Y-axis rotation RY(theta) on qubit q.
pub fn (mut c Circuit) ry(q QubitId, theta f64) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind:  .ry
		q0:    qi
		theta: theta
	})!
}

// rz appends a Z-axis rotation RZ(theta) on qubit q.
pub fn (mut c Circuit) rz(q QubitId, theta f64) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind:  .rz
		q0:    qi
		theta: theta
	})!
}

// phase appends a phase gate P(lam) = diag(1, exp(i*lam)) on qubit q.
pub fn (mut c Circuit) phase(q QubitId, lam f64) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .phase
		q0:   qi
		lam:  lam
	})!
}

// u3 appends a universal 1-qubit gate U3(theta, phi, lam) on qubit q.
pub fn (mut c Circuit) u3(q QubitId, theta f64, phi f64, lam f64) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind:  .u3
		q0:    qi
		theta: theta
		phi:   phi
		lam:   lam
	})!
}

// cx appends a controlled-NOT (CNOT) gate from control to distinct target.
pub fn (mut c Circuit) cx(control QubitId, target QubitId) ! {
	q0 := c.check_qubit(control)!
	q1 := c.check_qubit(target)!
	c.add_op(Operation{
		kind: .cx
		q0:   q0
		q1:   q1
	})!
}

// cy appends a controlled-Y gate from control to distinct target.
pub fn (mut c Circuit) cy(control QubitId, target QubitId) ! {
	q0 := c.check_qubit(control)!
	q1 := c.check_qubit(target)!
	c.add_op(Operation{
		kind: .cy
		q0:   q0
		q1:   q1
	})!
}

// cz appends a controlled-Z gate between control and distinct target.
pub fn (mut c Circuit) cz(control QubitId, target QubitId) ! {
	q0 := c.check_qubit(control)!
	q1 := c.check_qubit(target)!
	c.add_op(Operation{
		kind: .cz
		q0:   q0
		q1:   q1
	})!
}

// swap appends a SWAP gate between two distinct qubits a and b.
pub fn (mut c Circuit) swap(a QubitId, b QubitId) ! {
	q0 := c.check_qubit(a)!
	q1 := c.check_qubit(b)!
	c.add_op(Operation{
		kind: .swap
		q0:   q0
		q1:   q1
	})!
}

// ccx appends a Toffoli (CCX) gate across three pairwise-distinct qubits.
pub fn (mut c Circuit) ccx(c0 QubitId, c1 QubitId, target QubitId) ! {
	q0 := c.check_qubit(c0)!
	q1 := c.check_qubit(c1)!
	q2 := c.check_qubit(target)!
	c.add_op(Operation{
		kind: .ccx
		q0:   q0
		q1:   q1
		q2:   q2
	})!
}

// reset appends a projective reset-to-|0> instruction on qubit q.
pub fn (mut c Circuit) reset(q QubitId) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .reset
		q0:   qi
	})!
}

// barrier appends an optimization-fence barrier on qubit q.
pub fn (mut c Circuit) barrier(q QubitId) ! {
	qi := c.check_qubit(q)!
	c.add_op(Operation{
		kind: .barrier
		q0:   qi
	})!
}

// measure appends a Z-basis projective measurement from qubit q into classical bit cb.
pub fn (mut c Circuit) measure(q QubitId, cb ClassicalBitId) ! {
	c.measure_in_basis(q, cb, .z)!
}

// measure_in_basis appends a projective measurement in an explicit Basis (z, x, or y).
pub fn (mut c Circuit) measure_in_basis(q QubitId, cb ClassicalBitId, basis Basis) ! {
	qi := c.check_qubit(q)!
	ci := c.check_cbit(cb)!
	c.add_op(Operation{
		kind:  .measure
		q0:    qi
		cbit:  ci
		basis: basis
	})!
}

// op_count returns the number of appended operations in c.
pub fn (c &Circuit) op_count() int {
	return c.ops.len
}

// op_at returns the Operation at 0 <= index < op_count().
pub fn (c &Circuit) op_at(index int) !Operation {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if index < 0 || index >= c.ops.len {
		return errors.new_literal(err_out_of_bounds, .invalid_input, 'operation index out of bounds')
	}
	return c.ops[index]
}

// copy_ops_into copies all operations into caller-supplied dst atomically.
// Leaves dst untouched when dst.len < op_count().
pub fn (c &Circuit) copy_ops_into(mut dst []Operation) !int {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if dst.len < c.ops.len {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination operation slice too small')
	}
	for i in 0 .. c.ops.len {
		dst[i] = c.ops[i]
	}
	return c.ops.len
}

// depth computes the critical-path circuit depth across all qubits.
pub fn (c &Circuit) depth() !int {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	if c.ops.len == 0 {
		return 0
	}
	mut q_depth := []int{len: c.n_qubits}
	defer {
		unsafe { q_depth.free() }
	}
	for op in c.ops {
		if op.kind == .barrier {
			continue
		}
		match op.kind.arity() {
			1 {
				if op.q0 >= 0 && op.q0 < c.n_qubits {
					q_depth[op.q0]++
				}
			}
			2 {
				if op.q0 >= 0 && op.q0 < c.n_qubits && op.q1 >= 0 && op.q1 < c.n_qubits {
					d := if q_depth[op.q0] > q_depth[op.q1] {
						q_depth[op.q0]
					} else {
						q_depth[op.q1]
					} + 1
					q_depth[op.q0] = d
					q_depth[op.q1] = d
				}
			}
			3 {
				if op.q0 >= 0 && op.q0 < c.n_qubits && op.q1 >= 0 && op.q1 < c.n_qubits
					&& op.q2 >= 0 && op.q2 < c.n_qubits {
					m01 := if q_depth[op.q0] > q_depth[op.q1] {
						q_depth[op.q0]
					} else {
						q_depth[op.q1]
					}
					d := (if m01 > q_depth[op.q2] { m01 } else { q_depth[op.q2] }) + 1
					q_depth[op.q0] = d
					q_depth[op.q1] = d
					q_depth[op.q2] = d
				}
			}
			else {}
		}
	}
	mut max_d := 0
	for d in q_depth {
		if d > max_d {
			max_d = d
		}
	}
	return max_d
}

// gate_count counts how many operations in c have the given GateKind.
pub fn (c &Circuit) gate_count(kind GateKind) int {
	if !c.is_valid() {
		return 0
	}
	mut count := 0
	for op in c.ops {
		if op.kind == kind {
			count++
		}
	}
	return count
}

// is_clifford_only reports whether every unitary gate in c is Clifford.
pub fn (c &Circuit) is_clifford_only() bool {
	if !c.is_valid() {
		return false
	}
	for op in c.ops {
		if op.kind.is_unitary() && !op.kind.is_clifford() {
			return false
		}
	}
	return true
}

// has_measurements reports whether c contains at least one measurement operation.
pub fn (c &Circuit) has_measurements() bool {
	if !c.is_valid() {
		return false
	}
	for op in c.ops {
		if op.kind.is_measurement() {
			return true
		}
	}
	return false
}

// validate verifies structural integrity of c, its limits, registers, and all operations.
pub fn (c &Circuit) validate() ! {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	c.lim.validate()!
	if c.n_qubits < 1 || c.n_cbits < 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid circuit dimensions')
	}
	if c.n_qubits > c.lim.max_qubits || c.n_cbits > c.lim.max_cbits
		|| c.ops.len > c.lim.max_ops || c.regs.len > c.lim.max_registers {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'circuit exceeds configured limits')
	}
	for entry in c.regs {
		if !is_valid_register_name(entry.name) || !entry.range.is_valid()
			|| entry.range.cid != c.cid {
			return errors.new_literal(err_invalid_config, .invalid_input, 'invalid register entry')
		}
		if entry.range.reg_kind == .quantum {
			if entry.range.reg_size > c.n_qubits - entry.range.reg_start {
				return errors.new_literal(err_out_of_bounds, .invalid_input, 'quantum register out of bounds')
			}
		} else {
			if entry.range.reg_size > c.n_cbits - entry.range.reg_start {
				return errors.new_literal(err_out_of_bounds, .invalid_input, 'classical register out of bounds')
			}
		}
	}
	for op in c.ops {
		op.validate_for(c.n_qubits, c.n_cbits)!
	}
}

// clone returns an independent deep copy of c with a fresh unique circuit_id.
pub fn (c &Circuit) clone() !Circuit {
	if !c.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	cid := next_circuit_id()!
	mut cloned := Circuit{
		cid:           cid
		n_qubits:      c.n_qubits
		n_cbits:       c.n_cbits
		lim:           c.lim
		initialized:   true
		next_qreg_off: c.next_qreg_off
		next_creg_off: c.next_creg_off
	}
	mut ok := false
	defer {
		if !ok {
			cloned.destroy()
		}
	}
	if c.ops.len > 0 {
		mut ops_copy := []Operation{cap: c.ops.len}
		unsafe {
			ops_copy.flags.set(.noslices)
		}
		for op in c.ops {
			ops_copy << op
		}
		cloned.ops = ops_copy
	}
	if c.regs.len > 0 {
		mut regs_copy := []RegisterEntry{cap: c.regs.len}
		unsafe {
			regs_copy.flags.set(.noslices)
		}
		for entry in c.regs {
			cloned_name := if entry.name != '' { entry.name.clone() } else { '' }
			regs_copy << RegisterEntry{
				name:  cloned_name
				range: RegisterRange{
					cid:       cid
					reg_kind:  entry.range.reg_kind
					reg_start: entry.range.reg_start
					reg_size:  entry.range.reg_size
				}
			}
		}
		cloned.regs = regs_copy
	}
	ok = true
	return cloned
}

// destroy releases all heap storage owned by c idempotently under -gc none.
pub fn (mut c Circuit) destroy() {
	for i in 0 .. c.regs.len {
		unsafe {
			mut nm := c.regs[i].name
			nm.free()
		}
	}
	unsafe {
		c.regs.free()
		c.ops.free()
	}
	c = Circuit{}
}
