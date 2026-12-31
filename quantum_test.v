module quantum

import base.errors
import math
import sync.stdatomic
import time

struct CircuitStart {
mut:
	ready u64
}

fn build_test_circuit(reverse bool) !u64 {
	mut c := new_circuit(2, 0, preset_circuit_limits(2, 4)!)!
	defer {
		c.destroy()
	}
	q0 := c.qubit(if reverse { 1 } else { 0 })!
	q1 := c.qubit(if reverse { 0 } else { 1 })!
	c.h(q0)!
	c.cx(q0, q1)!
	op := c.op_at(1)!
	if c.depth()! != 2 || op.kind != .cx || op.q0 != if reverse { 1 } else { 0 } {
		return 0
	}
	return c.id()
}

fn concurrent_circuits(start &CircuitStart, reverse bool) u64 {
	stdatomic.add_u64(&start.ready, 1)
	for stdatomic.load_u64(&start.ready) != 2 {
		time.sleep(time.microsecond)
	}
	mut last := u64(0)
	for _ in 0 .. 64 {
		id := build_test_circuit(reverse) or {
			errors.destroy_error(err)
			return 0
		}
		if id <= last {
			return 0
		}
		last = id
	}
	return last
}

fn test_concurrent_circuit_builds_use_independent_storage() {
	start := &CircuitStart{}
	a := spawn concurrent_circuits(start, false)
	b := spawn concurrent_circuits(start, true)
	id_a := a.wait()
	id_b := b.wait()
	unsafe { free(start) }
	assert id_a > 0 && id_b > 0 && id_a != id_b
}

fn expect_err_code(err IError, expected_code int) {
	code := errors.code_of(err)
	errors.destroy_error(err)
	assert code == expected_code
}

fn test_metadata_and_complex_ops() {
	assert !has_physical_qubit_hardware()
	assert version == '0.2.1'
	assert max_register_name_bytes == 64

	z := complex_zero()
	one := complex_one()
	im := complex_i()
	assert z.is_finite() && one.is_finite() && im.is_finite()
	assert z.norm_sq() == 0.0
	assert one.abs() == 1.0
	assert im.mul(im).approx_eq(Complex{ re: -1.0, im: 0.0 }, 1e-12)

	a := new_complex(3.0, 4.0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	b := new_complex(1.0, -2.0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert a.abs() == 5.0
	assert a.norm_sq() == 25.0
	assert a.add(b).approx_eq(Complex{ re: 4.0, im: 2.0 }, 1e-12)
	assert a.sub(b).approx_eq(Complex{ re: 2.0, im: 6.0 }, 1e-12)
	assert a.conj().approx_eq(Complex{ re: 3.0, im: -4.0 }, 1e-12)
	assert a.scale(2.0).approx_eq(Complex{ re: 6.0, im: 8.0 }, 1e-12)

	if _ := new_complex(math.nan(), 0.0) {
		assert false
	} else {
		expect_err_code(err, err_non_finite_param)
	}
	if _ := new_complex(0.0, math.inf(1)) {
		assert false
	} else {
		expect_err_code(err, err_non_finite_param)
	}
	if _ := new_complex(math.inf(-1), 0.0) {
		assert false
	} else {
		expect_err_code(err, err_non_finite_param)
	}

	assert !a.approx_eq(a, -1e-9)
	assert !a.approx_eq(a, math.nan())
	assert !a.approx_eq(a, math.inf(1))
	nan_c := Complex{
		re: math.nan()
		im: 0.0
	}
	assert !nan_c.is_finite()
	assert !nan_c.approx_eq(a, 1.0)
	assert !a.approx_eq(nan_c, 1.0)
}

fn test_gate_kind_properties() {
	assert GateKind.unset.arity() == 0
	assert GateKind.unset.param_count() == 0
	assert !GateKind.unset.is_clifford()
	assert !GateKind.unset.is_unitary()
	assert !GateKind.unset.is_measurement()
	assert GateKind.unset.name() == ''

	one_q_unitary := [GateKind.id, .x, .y, .z, .h, .s, .sdg, .t, .tdg, .sx, .rx, .ry, .rz, .phase,
		.u3]
	defer {
		unsafe { one_q_unitary.free() }
	}
	for g in one_q_unitary {
		assert g.arity() == 1
		assert g.is_unitary()
		assert !g.is_measurement()
	}

	two_q := [GateKind.cx, .cy, .cz, .swap]
	defer {
		unsafe { two_q.free() }
	}
	for g in two_q {
		assert g.arity() == 2
		assert g.param_count() == 0
		assert g.is_clifford()
		assert g.is_unitary()
	}

	assert GateKind.ccx.arity() == 3
	assert GateKind.ccx.param_count() == 0
	assert !GateKind.ccx.is_clifford()
	assert GateKind.ccx.is_unitary()

	assert GateKind.rx.param_count() == 1
	assert GateKind.ry.param_count() == 1
	assert GateKind.rz.param_count() == 1
	assert GateKind.phase.param_count() == 1
	assert GateKind.u3.param_count() == 3

	assert GateKind.id.is_clifford() && GateKind.h.is_clifford() && GateKind.s.is_clifford()
	assert GateKind.sdg.is_clifford() && GateKind.sx.is_clifford()
	assert !GateKind.t.is_clifford() && !GateKind.tdg.is_clifford()
	assert !GateKind.rx.is_clifford() && !GateKind.u3.is_clifford()

	assert GateKind.reset.arity() == 1 && !GateKind.reset.is_unitary()
	assert GateKind.barrier.arity() == 1 && !GateKind.barrier.is_unitary()
	assert GateKind.measure.arity() == 1 && !GateKind.measure.is_unitary()
		&& GateKind.measure.is_measurement()

	assert GateKind.phase.name() == 'p'
	assert GateKind.u3.name() == 'u3'
	assert GateKind.ccx.name() == 'ccx'
	assert GateKind.measure.name() == 'measure'
}

fn test_operation_validation_and_matrix_errors() {
	if _ := (Operation{
		kind: .unset
		q0:   0
	}).validate_for(2, 2) {
		assert false
	} else {
		expect_err_code(err, err_invalid_gate)
	}

	if _ := (Operation{
		kind: .h
		q0:   0
	}).validate_for(0, 0) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	if _ := (Operation{
		kind:  .measure
		q0:    0
		cbit:  0
		basis: .unset
	}).validate_for(2, 2) {
		assert false
	} else {
		expect_err_code(err, err_invalid_gate)
	}

	if _ := (Operation{
		kind:  .measure
		q0:    0
		cbit:  2
		basis: .z
	}).validate_for(2, 2) {
		assert false
	} else {
		expect_err_code(err, err_out_of_bounds)
	}

	if _ := (Operation{
		kind: .ccx
		q0:   0
		q1:   1
		q2:   0
	}).validate_for(3, 0) {
		assert false
	} else {
		expect_err_code(err, err_duplicate_qubit)
	}

	if _, _, _, _ := single_qubit_matrix(Operation{
		kind: .cx
		q0:   0
		q1:   1
	}) {
		assert false
	} else {
		expect_err_code(err, err_invalid_gate)
	}

	if _, _, _, _ := single_qubit_matrix(Operation{
		kind: .barrier
		q0:   0
	}) {
		assert false
	} else {
		expect_err_code(err, err_invalid_gate)
	}

	if _, _, _, _ := single_qubit_matrix(Operation{
		kind:  .rx
		q0:    0
		theta: math.inf(1)
	}) {
		assert false
	} else {
		expect_err_code(err, err_non_finite_param)
	}
}

fn test_circuit_limits_and_construction() {
	if _ := (CircuitLimits{}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := preset_circuit_limits(0, 10) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := preset_circuit_limits(max_int, 10) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	lim := preset_circuit_limits(4, 16) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert lim.max_qubits == 4 && lim.max_cbits == 4 && lim.max_ops == 16 && lim.max_registers == 8

	if mut bad := new_circuit(0, 0, lim) {
		bad.destroy()
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	if mut bad := new_circuit(5, 0, lim) {
		bad.destroy()
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}

	mut c := new_circuit(3, 0, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert c.is_valid()
	assert c.id() != 0
	assert c.num_qubits() == 3 && c.num_cbits() == 0
	assert c.limits().max_ops == 16
	assert (c.depth() or { -1 }) == 0
	c.destroy()
	c.destroy()
	assert !c.is_valid()
	assert c.id() == 0
}

fn test_registers_and_atomic_errors() {
	lim := CircuitLimits{
		max_qubits:    4
		max_cbits:     4
		max_ops:       64
		max_registers: 3
	}
	mut c := new_circuit(4, 2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c.destroy()
	}

	if _ := c.register_quantum('', 1) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := c.register_quantum('Qbad', 1) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := c.register_quantum('q-bad', 1) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := c.register_quantum('q0', 0) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	long_name := 'a'.repeat(max_register_name_bytes + 1)
	defer {
		unsafe { long_name.free() }
	}
	if _ := c.register_quantum(long_name, 1) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	rq := c.register_quantum('qdata_0', 2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rq.is_valid() && rq.kind() == .quantum && rq.start() == 0 && rq.size() == 2
		&& rq.circuit_id() == c.id()

	if _ := c.register_classical('qdata_0', 1) {
		assert false
	} else {
		expect_err_code(err, err_duplicate_register)
	}

	if _ := c.register_quantum('qoverflow', 3) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}

	rc := c.register_classical('creg', 2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rc.is_valid() && rc.kind() == .classical && rc.start() == 0 && rc.size() == 2

	rq2 := c.register_quantum('qaux', 2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rq2.start() == 2 && rq2.size() == 2

	if _ := c.register_classical('extra', 1) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	assert c.register_count() == 3

	r0 := c.register_at(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r0.start() == 0 && r0.size() == 2
	if _ := c.register_at(3) {
		assert false
	} else {
		expect_err_code(err, err_out_of_bounds)
	}

	mut small := []u8{len: 4, init: u8(0x7a)}
	defer {
		unsafe { small.free() }
	}
	if _ := c.copy_register_name_into(0, mut small) {
		assert false
	} else {
		expect_err_code(err, err_buffer_too_small)
	}
	for b in small {
		assert b == u8(0x7a)
	}

	mut buf := []u8{len: 16}
	defer {
		unsafe { buf.free() }
	}
	n := c.copy_register_name_into(0, mut buf) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert n == 7
	s := buf[..n].bytestr()
	defer {
		unsafe { s.free() }
	}
	assert s == 'qdata_0'
}

fn test_all_gates_growth_and_teardown() {
	lim := CircuitLimits{
		max_qubits:    4
		max_cbits:     2
		max_ops:       64
		max_registers: 4
	}
	mut c := new_circuit(3, 2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		c.destroy()
	}
	q0 := c.qubit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	q1 := c.qubit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	q2 := c.qubit(2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c0 := c.cbit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert q0.is_valid() && q0.index() == 0 && q0.circuit_id() == c.id()
	assert c0.is_valid() && c0.index() == 0 && c0.circuit_id() == c.id()

	if _ := c.cbit(2) {
		assert false
	} else {
		expect_err_code(err, err_out_of_bounds)
	}

	c.id_gate(q0) or { assert false }
	c.x(q0) or { assert false }
	c.y(q0) or { assert false }
	c.z(q0) or { assert false }
	c.h(q0) or { assert false }
	c.s(q0) or { assert false }
	c.sdg(q0) or { assert false }
	c.sx(q0) or { assert false }
	c.cx(q0, q1) or { assert false }
	c.cy(q0, q1) or { assert false }
	c.cz(q0, q1) or { assert false }
	c.swap(q1, q2) or { assert false }
	c.reset(q2) or { assert false }
	c.barrier(q0) or { assert false }
	c.measure_in_basis(q0, c0, .x) or { assert false }
	assert c.is_clifford_only()
	assert c.has_measurements()
	assert c.gate_count(.h) == 1

	c.t(q0) or { assert false }
	c.tdg(q0) or { assert false }
	c.rx(q0, 0.5) or { assert false }
	c.ry(q0, 0.5) or { assert false }
	c.rz(q0, 0.5) or { assert false }
	c.phase(q0, 0.5) or { assert false }
	c.u3(q0, 0.1, 0.2, 0.3) or { assert false }
	c.ccx(q0, q1, q2) or { assert false }
	assert !c.is_clifford_only()
	assert c.op_count() == 23

	op_last := c.op_at(22) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert op_last.kind == .ccx
	if _ := c.op_at(23) {
		assert false
	} else {
		expect_err_code(err, err_out_of_bounds)
	}
	c.validate() or {
		errors.destroy_error(err)
		assert false
	}
	d := c.depth() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert d > 0

	// Uninitialized handles and destroyed circuit must fail closed with err_uninitialized.
	if _ := c.x(QubitId{}) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
	if _ := c.measure(q0, ClassicalBitId{}) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
	mut empty := Circuit{}
	if _ := empty.qubit(0) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
	if _ := empty.depth() {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
}
