module quantum

import base.errors
import math

struct RngState {
mut:
	s u64
}

fn (mut r RngState) next_u64() u64 {
	r.s += u64(0x9e3779b97f4a7c15)
	mut z := r.s
	z = (z ^ (z >> 30)) * u64(0xbf58476d1ce4e5b9)
	z = (z ^ (z >> 27)) * u64(0x94d049bb133111eb)
	return z ^ (z >> 31)
}

fn (mut r RngState) rand_angle() f64 {
	u := r.next_u64() >> 11
	frac := f64(u) / f64(u64(1) << 53)
	return (frac * 2.0 - 1.0) * (2.0 * math.pi)
}

fn check_2x2_unitary(u00 Complex, u01 Complex, u10 Complex, u11 Complex, tol f64) bool {
	// U^dag * U == I
	d00 := u00.conj().mul(u00).add(u10.conj().mul(u10))
	d01 := u00.conj().mul(u01).add(u10.conj().mul(u11))
	d10 := u01.conj().mul(u00).add(u11.conj().mul(u10))
	d11 := u01.conj().mul(u01).add(u11.conj().mul(u11))
	// U * U^dag == I
	r00 := u00.mul(u00.conj()).add(u01.mul(u01.conj()))
	r01 := u00.mul(u10.conj()).add(u01.mul(u11.conj()))
	r10 := u10.mul(u00.conj()).add(u11.mul(u01.conj()))
	r11 := u10.mul(u10.conj()).add(u11.mul(u11.conj()))
	one := complex_one()
	zero := complex_zero()
	return d00.approx_eq(one, tol) && d01.approx_eq(zero, tol) && d10.approx_eq(zero, tol)
		&& d11.approx_eq(one, tol) && r00.approx_eq(one, tol) && r01.approx_eq(zero, tol)
		&& r10.approx_eq(zero, tol) && r11.approx_eq(one, tol)
}

fn test_law_single_qubit_unitarity_and_analytic_oracles() {
	tol := 1e-12
	fixed_gates := [GateKind.id, .x, .y, .z, .h, .s, .sdg, .t, .tdg, .sx]
	defer {
		unsafe { fixed_gates.free() }
	}
	for g in fixed_gates {
		u00, u01, u10, u11 := single_qubit_matrix(Operation{
			kind: g
			q0:   0
		}) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert check_2x2_unitary(u00, u01, u10, u11, tol)
	}

	// SX^2 == X
	sx00, sx01, sx10, sx11 := single_qubit_matrix(Operation{
		kind: .sx
		q0:   0
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert sx00.mul(sx00).add(sx01.mul(sx10)).approx_eq(complex_zero(), tol)
	assert sx00.mul(sx01).add(sx01.mul(sx11)).approx_eq(complex_one(), tol)
	assert sx10.mul(sx00).add(sx11.mul(sx10)).approx_eq(complex_one(), tol)
	assert sx10.mul(sx01).add(sx11.mul(sx11)).approx_eq(complex_zero(), tol)

	// Analytic H, S, T, RX, RY, RZ, P, U3 checks
	inv_sq2 := 1.0 / math.sqrt2
	h00, h01, h10, h11 := single_qubit_matrix(Operation{
		kind: .h
		q0:   0
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert h00.approx_eq(Complex{ re: inv_sq2, im: 0.0 }, tol)
	assert h01.approx_eq(Complex{ re: inv_sq2, im: 0.0 }, tol)
	assert h10.approx_eq(Complex{ re: inv_sq2, im: 0.0 }, tol)
	assert h11.approx_eq(Complex{ re: -inv_sq2, im: 0.0 }, tol)

	rot_gates := [GateKind.rx, .ry, .rz]
	defer {
		unsafe { rot_gates.free() }
	}
	mut rng := RngState{
		s: u64(0x123456789abcdef0)
	}
	for _ in 0 .. 128 {
		theta := rng.rand_angle()
		phi := rng.rand_angle()
		lam := rng.rand_angle()

		for g in rot_gates {
			a00, a01, a10, a11 := single_qubit_matrix(Operation{
				kind:  g
				q0:    0
				theta: theta
			}) or {
				errors.destroy_error(err)
				assert false
				return
			}
			assert check_2x2_unitary(a00, a01, a10, a11, tol)
		}

		p00, p01, p10, p11 := single_qubit_matrix(Operation{
			kind: .phase
			q0:   0
			lam:  lam
		}) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert check_2x2_unitary(p00, p01, p10, p11, tol)
		assert p00.approx_eq(complex_one(), tol)
		assert p11.approx_eq(Complex{ re: math.cos(lam), im: math.sin(lam) }, tol)

		u00, u01, u10, u11 := single_qubit_matrix(Operation{
			kind:  .u3
			q0:    0
			theta: theta
			phi:   phi
			lam:   lam
		}) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert check_2x2_unitary(u00, u01, u10, u11, tol)
	}

	// Boundary unitarity when phi + lam overflows f64 (1e308 + 1e308 = +Inf).
	b00, b01, b10, b11 := single_qubit_matrix(Operation{
		kind:  .u3
		q0:    0
		theta: 1.2
		phi:   1e308
		lam:   1e308
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert math.is_finite(b00.re) && math.is_finite(b00.im)
	assert math.is_finite(b01.re) && math.is_finite(b01.im)
	assert math.is_finite(b10.re) && math.is_finite(b10.im)
	assert math.is_finite(b11.re) && math.is_finite(b11.im)
	assert check_2x2_unitary(b00, b01, b10, b11, tol)
}

fn test_law_handle_isolation_distinctness_and_clone() {
	lim := preset_circuit_limits(4, 32) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut a := new_circuit(3, 2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		a.destroy()
	}
	mut b := new_circuit(3, 2, lim) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		b.destroy()
	}
	assert a.id() != b.id() && a.id() != 0 && b.id() != 0

	qa0 := a.qubit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	qa1 := a.qubit(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	ca0 := a.cbit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	qb0 := b.qubit(0) or {
		errors.destroy_error(err)
		assert false
		return
	}

	if _ := b.h(qa0) {
		assert false
	} else {
		assert errors.code_of(err) == err_cross_circuit_handle
		errors.destroy_error(err)
	}
	if _ := b.measure(qb0, ca0) {
		assert false
	} else {
		assert errors.code_of(err) == err_cross_circuit_handle
		errors.destroy_error(err)
	}
	assert b.op_count() == 0

	a.h(qa0) or { assert false }
	if _ := a.cx(qa0, qa0) {
		assert false
	} else {
		assert errors.code_of(err) == err_duplicate_qubit
		errors.destroy_error(err)
	}
	assert a.op_count() == 1
	a.cx(qa0, qa1) or { assert false }
	a.register_quantum('qmain', 2) or {
		errors.destroy_error(err)
		assert false
		return
	}

	mut cl := a.clone() or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		cl.destroy()
	}
	assert cl.id() != a.id() && cl.id() != 0
	assert cl.op_count() == a.op_count()
	assert cl.register_count() == a.register_count()
	assert (cl.depth() or { -1 }) == (a.depth() or { -2 })

	if _ := cl.x(qa0) {
		assert false
	} else {
		assert errors.code_of(err) == err_cross_circuit_handle
		errors.destroy_error(err)
	}

	// Undersized copy_ops_into leaves sentinel untouched.
	sentinel := Operation{
		kind: .ccx
		q0:   2
		q1:   1
		q2:   0
	}
	mut small_dst := [sentinel]
	defer {
		unsafe { small_dst.free() }
	}
	if _ := cl.copy_ops_into(mut small_dst) {
		assert false
	} else {
		assert errors.code_of(err) == err_buffer_too_small
		errors.destroy_error(err)
	}
	assert small_dst[0].kind == .ccx && small_dst[0].q0 == 2

	mut full_dst := []Operation{len: 2}
	defer {
		unsafe { full_dst.free() }
	}
	copied := cl.copy_ops_into(mut full_dst) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert copied == 2 && full_dst[0].kind == .h && full_dst[1].kind == .cx
}
