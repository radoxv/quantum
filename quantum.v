// Module quantum implements the root V6 `quantum` surface: portable gate-based
// quantum circuit IR, exact Complex value arithmetic, circuit-scoped QubitId
// and ClassicalBitId handles, register layout, and structural validation.
// Classical IR only; no physical qubit hardware is claimed.
module quantum

import base.errors

// version is the current library release version matching v.mod.
pub const version = '0.1.0'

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
	_ = re
	_ = im
	return errors.new_literal(err_invalid_gate, .unsupported, 'not implemented')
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
	_ = c
	return 0.0
}

// is_finite reports whether both re and im are finite IEEE-754 floats.
pub fn (c Complex) is_finite() bool {
	_ = c
	return false
}

// approx_eq reports whether |c - other| <= tol for non-negative finite tol.
pub fn (c Complex) approx_eq(other Complex, tol f64) bool {
	_ = c
	_ = other
	_ = tol
	return false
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
	_ = g
	return 0
}

// param_count returns the number of real angle parameters required by g.
pub fn (g GateKind) param_count() int {
	_ = g
	return 0
}

// is_clifford reports whether g is a Clifford unitary gate.
pub fn (g GateKind) is_clifford() bool {
	_ = g
	return false
}

// is_unitary reports whether g is a unitary quantum gate.
pub fn (g GateKind) is_unitary() bool {
	_ = g
	return false
}

// is_measurement reports whether g is a measurement operation.
pub fn (g GateKind) is_measurement() bool {
	return g == .measure
}

// name returns the canonical lowercase OpenQASM-aligned identifier for g.
pub fn (g GateKind) name() string {
	_ = g
	return ''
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
	_ = op
	_ = num_qubits
	_ = num_cbits
	return errors.new_literal(err_invalid_gate, .unsupported, 'not implemented')
}

// single_qubit_matrix evaluates the 2x2 unitary matrix (u00, u01, u10, u11) of
// a single-qubit unitary Operation. Fails closed on non-unitary or multi-qubit ops.
pub fn single_qubit_matrix(op Operation) !(Complex, Complex, Complex, Complex) {
	_ = op
	return errors.new_literal(err_invalid_gate, .unsupported, 'not implemented')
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
	_ = l
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// preset_circuit_limits constructs explicit CircuitLimits from (max_qubits, max_ops)
// with max_cbits == max_qubits and max_registers == max_qubits * 2.
pub fn preset_circuit_limits(max_qubits int, max_ops int) !CircuitLimits {
	_ = max_qubits
	_ = max_ops
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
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
	_ = num_qubits
	_ = num_cbits
	_ = limits
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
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
	_ = c
	_ = index
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// cbit returns a circuit-scoped ClassicalBitId handle for 0 <= index < num_cbits().
pub fn (c &Circuit) cbit(index int) !ClassicalBitId {
	_ = c
	_ = index
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// register_quantum allocates a named contiguous quantum register slice within c.
pub fn (mut c Circuit) register_quantum(name string, size int) !RegisterRange {
	_ = c
	_ = name
	_ = size
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// register_classical allocates a named contiguous classical register slice within c.
pub fn (mut c Circuit) register_classical(name string, size int) !RegisterRange {
	_ = c
	_ = name
	_ = size
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// register_count returns the number of declared quantum and classical registers.
pub fn (c &Circuit) register_count() int {
	return c.regs.len
}

// register_at returns the RegisterRange at 0 <= index < register_count().
pub fn (c &Circuit) register_at(index int) !RegisterRange {
	_ = c
	_ = index
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// copy_register_name_into copies the ASCII register name at index into dst atomically.
// Leaves dst untouched when index is out of bounds or dst.len is too small.
pub fn (c &Circuit) copy_register_name_into(index int, mut dst []u8) !int {
	_ = c
	_ = index
	_ = dst
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// add_op validates op against c's dimensions and limits and appends it atomically.
pub fn (mut c Circuit) add_op(op Operation) ! {
	_ = c
	_ = op
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// id_gate appends an identity gate on qubit q.
pub fn (mut c Circuit) id_gate(q QubitId) ! {
	_ = c
	_ = q
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// x appends a Pauli-X gate on qubit q.
pub fn (mut c Circuit) x(q QubitId) ! {
	_ = c
	_ = q
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// y appends a Pauli-Y gate on qubit q.
pub fn (mut c Circuit) y(q QubitId) ! {
	_ = c
	_ = q
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// z appends a Pauli-Z gate on qubit q.
pub fn (mut c Circuit) z(q QubitId) ! {
	_ = c
	_ = q
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// h appends a Hadamard gate on qubit q.
pub fn (mut c Circuit) h(q QubitId) ! {
	_ = c
	_ = q
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// s appends a Clifford phase (S = sqrt(Z)) gate on qubit q.
pub fn (mut c Circuit) s(q QubitId) ! {
	_ = c
	_ = q
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// sdg appends an inverse Clifford phase (S-dagger) gate on qubit q.
pub fn (mut c Circuit) sdg(q QubitId) ! {
	_ = c
	_ = q
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// t appends a non-Clifford T (pi/8) gate on qubit q.
pub fn (mut c Circuit) t(q QubitId) ! {
	_ = c
	_ = q
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// tdg appends an inverse T-dagger gate on qubit q.
pub fn (mut c Circuit) tdg(q QubitId) ! {
	_ = c
	_ = q
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// sx appends a sqrt(X) Clifford gate on qubit q.
pub fn (mut c Circuit) sx(q QubitId) ! {
	_ = c
	_ = q
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// rx appends an X-axis rotation RX(theta) on qubit q.
pub fn (mut c Circuit) rx(q QubitId, theta f64) ! {
	_ = c
	_ = q
	_ = theta
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// ry appends a Y-axis rotation RY(theta) on qubit q.
pub fn (mut c Circuit) ry(q QubitId, theta f64) ! {
	_ = c
	_ = q
	_ = theta
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// rz appends a Z-axis rotation RZ(theta) on qubit q.
pub fn (mut c Circuit) rz(q QubitId, theta f64) ! {
	_ = c
	_ = q
	_ = theta
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// phase appends a phase gate P(lam) = diag(1, exp(i*lam)) on qubit q.
pub fn (mut c Circuit) phase(q QubitId, lam f64) ! {
	_ = c
	_ = q
	_ = lam
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// u3 appends a universal 1-qubit gate U3(theta, phi, lam) on qubit q.
pub fn (mut c Circuit) u3(q QubitId, theta f64, phi f64, lam f64) ! {
	_ = c
	_ = q
	_ = theta
	_ = phi
	_ = lam
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// cx appends a controlled-NOT (CNOT) gate from control to distinct target.
pub fn (mut c Circuit) cx(control QubitId, target QubitId) ! {
	_ = c
	_ = control
	_ = target
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// cy appends a controlled-Y gate from control to distinct target.
pub fn (mut c Circuit) cy(control QubitId, target QubitId) ! {
	_ = c
	_ = control
	_ = target
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// cz appends a controlled-Z gate between control and distinct target.
pub fn (mut c Circuit) cz(control QubitId, target QubitId) ! {
	_ = c
	_ = control
	_ = target
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// swap appends a SWAP gate between two distinct qubits a and b.
pub fn (mut c Circuit) swap(a QubitId, b QubitId) ! {
	_ = c
	_ = a
	_ = b
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// ccx appends a Toffoli (CCX) gate across three pairwise-distinct qubits.
pub fn (mut c Circuit) ccx(c0 QubitId, c1 QubitId, target QubitId) ! {
	_ = c
	_ = c0
	_ = c1
	_ = target
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// reset appends a projective reset-to-|0> instruction on qubit q.
pub fn (mut c Circuit) reset(q QubitId) ! {
	_ = c
	_ = q
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// barrier appends an optimization-fence barrier on qubit q.
pub fn (mut c Circuit) barrier(q QubitId) ! {
	_ = c
	_ = q
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// measure appends a Z-basis projective measurement from qubit q into classical bit cb.
pub fn (mut c Circuit) measure(q QubitId, cb ClassicalBitId) ! {
	_ = c
	_ = q
	_ = cb
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// measure_in_basis appends a projective measurement in an explicit Basis (z, x, or y).
pub fn (mut c Circuit) measure_in_basis(q QubitId, cb ClassicalBitId, basis Basis) ! {
	_ = c
	_ = q
	_ = cb
	_ = basis
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// op_count returns the number of appended operations in c.
pub fn (c &Circuit) op_count() int {
	return c.ops.len
}

// op_at returns the Operation at 0 <= index < op_count().
pub fn (c &Circuit) op_at(index int) !Operation {
	_ = c
	_ = index
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// copy_ops_into copies all operations into caller-supplied dst atomically.
// Leaves dst untouched when dst.len < op_count().
pub fn (c &Circuit) copy_ops_into(mut dst []Operation) !int {
	_ = c
	_ = dst
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// depth computes the critical-path circuit depth across all qubits.
pub fn (c &Circuit) depth() !int {
	_ = c
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// gate_count counts how many operations in c have the given GateKind.
pub fn (c &Circuit) gate_count(kind GateKind) int {
	_ = c
	_ = kind
	return 0
}

// is_clifford_only reports whether every unitary gate in c is Clifford.
pub fn (c &Circuit) is_clifford_only() bool {
	_ = c
	return false
}

// has_measurements reports whether c contains at least one measurement operation.
pub fn (c &Circuit) has_measurements() bool {
	_ = c
	return false
}

// validate verifies structural integrity of c, its limits, registers, and all operations.
pub fn (c &Circuit) validate() ! {
	_ = c
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// clone returns an independent deep copy of c with a fresh unique circuit_id.
pub fn (c &Circuit) clone() !Circuit {
	_ = c
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy releases all heap storage owned by c idempotently under -gc none.
pub fn (mut c Circuit) destroy() {
	c = Circuit{}
}
