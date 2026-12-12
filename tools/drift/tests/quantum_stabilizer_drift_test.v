module main

import base.errors
import collections.bitset
import drift_v
import kernels.random
import math
import quantum
import quantum.stabilizer
import x.json2

fn two_amp_oracle_is_one(apply_s_twice bool) bool {
	inv_sq2 := 1.0 / math.sqrt2
	// Start in |0> = (1, 0)
	mut a0 := quantum.complex_one()
	mut a1 := quantum.complex_zero()
	// H: (a0 + a1)/sqrt(2), (a0 - a1)/sqrt(2)
	h0 := a0.add(a1).scale(inv_sq2)
	h1 := a0.sub(a1).scale(inv_sq2)
	a0 = h0
	a1 = h1
	// Z or S;S: |0> -> |0>, |1> -> -|1>
	if apply_s_twice {
		// S: |1> -> i|1>, applied twice -> -|1>
		i_unit := quantum.complex_i()
		a1 = a1.mul(i_unit).mul(i_unit)
	} else {
		a1 = a1.scale(-1.0)
	}
	// H again
	f0 := a0.add(a1).scale(inv_sq2)
	f1 := a0.sub(a1).scale(inv_sq2)
	return f0.norm_sq() < 1e-12 && math.abs(f1.norm_sq() - 1.0) < 1e-12
}

fn run_stabilizer_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut status := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut bool_out := false
	mut bool_sec := false
	mut float_out := f64(0.0)
	mut text_out := ''
	observed_writes := []string{}

	match op {
		'stab_bell_sample' {
			shots := int(ctx.when_int(case_id, 'int_input')!)
			seed := u64(ctx.when_int(case_id, 'int_arg')!)
			clim := quantum.preset_circuit_limits(4, 16)!
			mut c := quantum.new_circuit(2, 2, clim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			c0 := c.cbit(0)!
			c1 := c.cbit(1)!
			c.h(q0)!
			c.cx(q0, q1)!
			c.measure(q0, c0)!
			c.measure(q1, c1)!

			tlim := stabilizer.TableauLimits{
				max_qubits: 8
				max_shots:  1024
			}
			mut batch := stabilizer.sample_circuit(&c, []stabilizer.Detector{}, shots,
				seed, .pcg32_v1, tlim)!
			defer {
				batch.destroy()
			}
			mut c00 := 0
			mut c11 := 0
			for s in 0 .. shots {
				b0 := batch.measurement_at(s, 0)!
				b1 := batch.measurement_at(s, 1)!
				if b0 == 0 && b1 == 0 {
					c00++
				} else if b0 == 1 && b1 == 1 {
					c11++
				}
			}
			mut tab := stabilizer.new_tableau(2, tlim)!
			defer {
				tab.destroy()
			}
			tab.apply_gate(quantum.Operation{ kind: .h, q0: 0 })!
			tab.apply_gate(quantum.Operation{ kind: .cx, q0: 0, q1: 1 })!
			int_out = i64(c00 + c11)
			bool_out = c00 > 80 && c11 > 80
			bool_sec = tab.check_commutation()
		}
		'stab_phase_deterministic' {
			shots := int(ctx.when_int(case_id, 'int_input')!)
			clim := quantum.preset_circuit_limits(2, 16)!
			tlim := stabilizer.TableauLimits{
				max_qubits: 4
				max_shots:  256
			}
			// Circuit 1: H; Z; H |0> = |1>
			mut c_hzh := quantum.new_circuit(1, 1, clim)!
			defer {
				c_hzh.destroy()
			}
			q0 := c_hzh.qubit(0)!
			c0 := c_hzh.cbit(0)!
			c_hzh.h(q0)!
			c_hzh.z(q0)!
			c_hzh.h(q0)!
			c_hzh.measure(q0, c0)!

			// Circuit 2: H; S; S; H |0> = |1>
			mut c_hssh := quantum.new_circuit(1, 1, clim)!
			defer {
				c_hssh.destroy()
			}
			sq0 := c_hssh.qubit(0)!
			sc0 := c_hssh.cbit(0)!
			c_hssh.h(sq0)!
			c_hssh.s(sq0)!
			c_hssh.s(sq0)!
			c_hssh.h(sq0)!
			c_hssh.measure(sq0, sc0)!

			mut b1 := stabilizer.sample_circuit(&c_hzh, []stabilizer.Detector{}, shots,
				11, .pcg32_v1, tlim)!
			defer {
				b1.destroy()
			}
			mut b2 := stabilizer.sample_circuit(&c_hssh, []stabilizer.Detector{}, shots,
				22, .pcg32_v1, tlim)!
			defer {
				b2.destroy()
			}
			mut sum1 := 0
			mut all_one_2 := true
			for s in 0 .. shots {
				v1 := b1.measurement_at(s, 0)!
				v2 := b2.measurement_at(s, 0)!
				sum1 += int(v1)
				if v2 != 1 {
					all_one_2 = false
				}
			}
			int_out = i64(sum1)
			bool_out = sum1 == shots && all_one_2 && two_amp_oracle_is_one(false)
				&& two_amp_oracle_is_one(true)
		}
		'stab_ghz_4q' {
			shots := int(ctx.when_int(case_id, 'int_input')!)
			seed := u64(ctx.when_int(case_id, 'int_arg')!)
			clim := quantum.preset_circuit_limits(4, 16)!
			mut c := quantum.new_circuit(4, 4, clim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			q2 := c.qubit(2)!
			q3 := c.qubit(3)!
			c.h(q0)!
			c.cx(q0, q1)!
			c.cx(q1, q2)!
			c.cx(q2, q3)!
			for i in 0 .. 4 {
				qi := c.qubit(i)!
				ci := c.cbit(i)!
				c.measure(qi, ci)!
			}
			tlim := stabilizer.TableauLimits{
				max_qubits: 8
				max_shots:  512
			}
			mut batch := stabilizer.sample_circuit(&c, []stabilizer.Detector{}, shots,
				seed, .xoshiro256ss_v1, tlim)!
			defer {
				batch.destroy()
			}
			mut c0000 := 0
			mut c1111 := 0
			for s in 0 .. shots {
				m0 := batch.measurement_at(s, 0)!
				m1 := batch.measurement_at(s, 1)!
				m2 := batch.measurement_at(s, 2)!
				m3 := batch.measurement_at(s, 3)!
				if m0 == 0 && m1 == 0 && m2 == 0 && m3 == 0 {
					c0000++
				} else if m0 == 1 && m1 == 1 && m2 == 1 && m3 == 1 {
					c1111++
				}
			}
			int_out = i64(c0000 + c1111)
			bool_out = c0000 > 35 && c1111 > 35
		}
		'stab_reject_t_gate' {
			clim := quantum.preset_circuit_limits(2, 8)!
			tlim := stabilizer.TableauLimits{
				max_qubits: 4
				max_shots:  16
			}
			mut tab := stabilizer.new_tableau(1, tlim)!
			defer {
				tab.destroy()
			}
			mut c := quantum.new_circuit(1, 0, clim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			c.x(q0)!
			c.t(q0)!
			mut rng := random.seeded(random.seed_from_u64(5), .pcg32_v1)!
			if _ := tab.apply_circuit(&c, mut rng) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			bool_out = tab.measure_z(0, mut rng)! == 0
		}
		'stab_reject_rx_gate' {
			tlim := stabilizer.TableauLimits{
				max_qubits: 4
				max_shots:  16
			}
			mut tab := stabilizer.new_tableau(1, tlim)!
			defer {
				tab.destroy()
			}
			if _ := tab.apply_gate(quantum.Operation{
				kind:  .rx
				q0:    0
				theta: 0.3
			})
			{
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'stab_reject_x_basis_measure' {
			clim := quantum.preset_circuit_limits(2, 8)!
			tlim := stabilizer.TableauLimits{
				max_qubits: 4
				max_shots:  16
			}
			mut tab := stabilizer.new_tableau(1, tlim)!
			defer {
				tab.destroy()
			}
			mut c := quantum.new_circuit(1, 1, clim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			c0 := c.cbit(0)!
			c.x(q0)!
			c.measure_in_basis(q0, c0, .x)!
			mut rng := random.seeded(random.seed_from_u64(9), .pcg32_v1)!
			if _ := tab.apply_circuit(&c, mut rng) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			bool_out = tab.measure_z(0, mut rng)! == 0
		}
		'stab_pauli_frame_propagation' {
			tlim := stabilizer.TableauLimits{
				max_qubits: 4
				max_shots:  16
			}
			mut f := stabilizer.new_pauli_frame(2, tlim)!
			defer {
				f.destroy()
			}
			f.inject_error(0, .x)!
			f.apply_gate(quantum.Operation{ kind: .cx, q0: 0, q1: 1 })!
			f.apply_gate(quantum.Operation{ kind: .h, q0: 1 })!
			int_out = i64(f.x_weight())
			int_sec = i64(f.z_weight())
			bool_out = f.measure_z_flip(0)! && !f.measure_z_flip(1)!
		}
		'stab_detector_syndrome' {
			clim := quantum.preset_circuit_limits(2, 8)!
			tlim := stabilizer.TableauLimits{
				max_qubits: 4
				max_shots:  64
			}
			mut c := quantum.new_circuit(2, 2, clim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			c0 := c.cbit(0)!
			c1 := c.cbit(1)!
			c.h(q0)!
			c.cx(q0, q1)!
			c.x(q1)!
			c.measure(q0, c0)!
			c.measure(q1, c1)!
			mut det_t := [0, 1]
			defer {
				unsafe {
					det_t.free()
				}
			}
			mut det := stabilizer.new_detector(det_t, 0.0, 0.0, 1.0)!
			defer {
				det.destroy()
			}
			mut dets := []stabilizer.Detector{cap: 1}
			unsafe {
				dets.flags.set(.noslices)
			}
			dets << det
			defer {
				unsafe {
					dets.free()
				}
			}
			mut batch := stabilizer.sample_circuit(&c, dets, 16, 42, .pcg32_v1, tlim)!
			defer {
				batch.destroy()
			}
			mut all_triggered := true
			for s in 0 .. 16 {
				if !batch.detector_at(s, 0)! {
					all_triggered = false
				}
			}
			mut syn := batch.syndrome_at(0)!
			defer {
				syn.destroy()
			}
			mut dst := bitset.new_bit_set(1)!
			defer {
				dst.destroy()
			}
			// Ensure copy_bits_into overwrites nonzero bits atomically.
			mut syn_zero := stabilizer.new_syndrome(1)!
			defer {
				syn_zero.destroy()
			}
			dst.set(0)!
			syn_zero.copy_bits_into(mut dst)!
			cleared_ok := !dst.test(0)!
			syn.copy_bits_into(mut dst)!
			set_ok := dst.test(0)!
			int_out = i64(syn.weight())
			bool_out = all_triggered && cleared_ok && set_ok
		}
		'stab_empty_detector' {
			mut dup_t := [0, 0]
			defer {
				unsafe {
					dup_t.free()
				}
			}
			if _ := stabilizer.new_detector(dup_t, 0.0, 0.0, 0.0) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'stab_limit_exceeded' {
			n_q := int(ctx.when_int(case_id, 'int_input')!)
			max_q := int(ctx.when_int(case_id, 'int_limit')!)
			tlim := stabilizer.TableauLimits{
				max_qubits: max_q
				max_shots:  16
			}
			if mut tab := stabilizer.new_tableau(n_q, tlim) {
				tab.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'stab_seed_reproducible' {
			shots := int(ctx.when_int(case_id, 'int_input')!)
			seed := u64(ctx.when_int(case_id, 'int_arg')!)
			clim := quantum.preset_circuit_limits(2, 8)!
			tlim := stabilizer.TableauLimits{
				max_qubits: 4
				max_shots:  128
			}
			mut c := quantum.new_circuit(2, 2, clim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			c0 := c.cbit(0)!
			c1 := c.cbit(1)!
			c.h(q0)!
			c.cx(q0, q1)!
			c.measure(q0, c0)!
			c.measure(q1, c1)!
			mut b1 := stabilizer.sample_circuit(&c, []stabilizer.Detector{}, shots, seed,
				.pcg32_v1, tlim)!
			defer {
				b1.destroy()
			}
			mut b2 := stabilizer.sample_circuit(&c, []stabilizer.Detector{}, shots, seed,
				.pcg32_v1, tlim)!
			defer {
				b2.destroy()
			}
			mut match_count := 0
			for s in 0 .. shots {
				if b1.measurement_at(s, 0)! == b2.measurement_at(s, 0)!
					&& b1.measurement_at(s, 1)! == b2.measurement_at(s, 1)! {
					match_count++
				}
			}
			int_out = i64(match_count)
			bool_out = match_count == shots
		}
		else {
			return error('unsupported operation: ${op}')
		}
	}

	mut obs_map := map[string]json2.Any{}
	obs_map['ok'] = json2.Any(ok)
	obs_map['error_code'] = json2.Any(err_code)
	obs_map['category'] = json2.Any(category)
	obs_map['status'] = json2.Any(status)
	obs_map['int_output'] = json2.Any(int_out)
	obs_map['int_secondary'] = json2.Any(int_sec)
	obs_map['bool_output'] = json2.Any(bool_out)
	obs_map['bool_secondary'] = json2.Any(bool_sec)
	obs_map['float_output'] = json2.Any(float_out)
	obs_map['text_output'] = json2.Any(text_out)
	obs := json2.Any(obs_map).json_str()
	defer {
		unsafe {
			obs.free()
			if err_code != '' {
				err_code.free()
			}
			if text_out != '' {
				text_out.free()
			}
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, observed_writes)
	}
}

fn test_quantum_stabilizer_contract() ! {
	cases := [
		'tableau-bell-balanced-and-commuting',
		'tableau-phase-sensitive-deterministic-oracle',
		'tableau-ghz-4q-correlation',
		'non-clifford-t-gate-rejected-atomic',
		'non-clifford-rx-gate-rejected',
		'non-z-measurement-basis-rejected',
		'pauli-frame-exact-support-propagation',
		'detector-parity-and-syndrome-bitset',
		'invalid-or-duplicate-detector-rejected',
		'tableau-limit-exceeded-fails-closed',
		'deterministic-seed-reproducibility',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'quantum-stabilizer'
		test:     'tools.drift.tests.quantum_stabilizer_drift_test#test_quantum_stabilizer_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_stabilizer_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
