module main

import base.errors
import base.resources
import drift_v
import math
import quantum
import quantum.noise
import quantum.sim
import x.json2

fn sim_test_limits(max_sv_q int, max_dm_q int, max_mem u64, max_shots int) sim.SimLimits {
	return sim.SimLimits{
		max_statevector_qubits: max_sv_q
		max_density_qubits:     max_dm_q
		max_memory_bytes:       resources.finite_limit(max_mem)
		max_shots:              max_shots
		norm_tolerance:         1e-9
	}
}

fn run_sim_case(mut ctx drift_v.DriftContext, case_id string) ! {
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
		'sim_bell_statevector' {
			lim := sim_test_limits(6, 4, 1024 * 1024, 1024)
			mut sv := sim.new_state_vector(2, lim)!
			defer {
				sv.destroy()
			}
			sv.apply_gate(quantum.Operation{
				kind: .h
				q0:   0
			})!
			sv.apply_gate(quantum.Operation{
				kind: .cx
				q0:   0
				q1:   1
			})!
			inv_sq2 := 1.0 / math.sqrt2
			a0 := sv.amplitude(0)!
			a1 := sv.amplitude(1)!
			a2 := sv.amplitude(2)!
			a3 := sv.amplitude(3)!
			bell_ok := a0.approx_eq(quantum.Complex{ re: inv_sq2, im: 0.0 }, 1e-12)
				&& a1.approx_eq(quantum.complex_zero(), 1e-12)
				&& a2.approx_eq(quantum.complex_zero(), 1e-12)
				&& a3.approx_eq(quantum.Complex{ re: inv_sq2, im: 0.0 }, 1e-12)
			res := sv.check_normalized(1e-12)!

			// Asymmetric endianness check: X(0)|00> = |01> (basis index 1).
			mut sv_end := sim.new_state_vector(2, lim)!
			defer {
				sv_end.destroy()
			}
			sv_end.apply_gate(quantum.Operation{
				kind: .x
				q0:   0
			})!
			p1 := sv_end.probability(1)!
			int_out = if math.abs(p1 - 1.0) < 1e-12 { i64(1) } else { i64(0) }
			bool_out = bell_ok && res < 1e-12
			bool_sec = sim.is_classical_simulation()
		}
		'sim_ghz_sample' {
			shots := int(ctx.when_int(case_id, 'int_input')!)
			seed := u64(ctx.when_int(case_id, 'int_arg')!)
			clim := quantum.preset_circuit_limits(3, 16)!
			mut c := quantum.new_circuit(3, 3, clim)!
			defer {
				c.destroy()
			}
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			q2 := c.qubit(2)!
			c0 := c.cbit(0)!
			c1 := c.cbit(1)!
			c2 := c.cbit(2)!
			c.h(q0)!
			c.cx(q0, q1)!
			c.cx(q1, q2)!
			c.measure(q0, c0)!
			c.measure(q1, c1)!
			c.measure(q2, c2)!

			lim := sim_test_limits(6, 4, 1024 * 1024, 4096)
			mut s := sim.new_simulator(sim.SimulatorConfig{
				mode:     .statevector
				limits:   lim
				fallback: .fail_closed
				rng_algo: .pcg32_v1
			})!
			defer {
				s.destroy()
			}
			mut ms := s.sample(&c, shots, seed)!
			defer {
				ms.destroy()
			}
			c000 := ms.count_of(0)
			c111 := ms.count_of(7)
			int_out = i64(c000 + c111)
			bool_out = c000 > 180 && c111 > 180
		}
		'sim_budget_fail_closed' {
			nq := int(ctx.when_int(case_id, 'int_input')!)
			mem_lim := u64(ctx.when_int(case_id, 'int_limit')!)
			clim := quantum.preset_circuit_limits(nq, 8)!
			mut c := quantum.new_circuit(nq, nq, clim)!
			defer {
				c.destroy()
			}
			lim := sim_test_limits(8, 4, mem_lim, 1024)
			mut s := sim.new_simulator(sim.SimulatorConfig{
				mode:     .statevector
				limits:   lim
				fallback: .fail_closed
				rng_algo: .pcg32_v1
			})!
			defer {
				s.destroy()
			}
			bc := s.check_budget(&c)!
			int_out = i64(bc.required_bytes)
			if mut ms := s.sample(&c, 10, 1) {
				ms.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'sim_fallback_recommend_provider' {
			nq := int(ctx.when_int(case_id, 'int_input')!)
			mem_lim := u64(ctx.when_int(case_id, 'int_limit')!)
			clim := quantum.preset_circuit_limits(nq, 8)!
			mut c := quantum.new_circuit(nq, nq, clim)!
			defer {
				c.destroy()
			}
			lim := sim_test_limits(8, 4, mem_lim, 1024)
			mut s := sim.new_simulator(sim.SimulatorConfig{
				mode:     .statevector
				limits:   lim
				fallback: .recommend_provider
				rng_algo: .pcg32_v1
			})!
			defer {
				s.destroy()
			}
			bc := s.check_budget(&c)!
			bool_out = !bc.fits_budget && bc.recommend_provider
			if mut ms := s.sample(&c, 10, 1) {
				ms.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'sim_density_depolarizing' {
			p := ctx.when_any(case_id, 'float_input')!.f64()
			lim := sim_test_limits(6, 4, 1024 * 1024, 1024)
			mut dm := sim.new_density_matrix(1, lim)!
			defer {
				dm.destroy()
			}
			ch := noise.depolarizing(p)!
			dm.apply_channel(0, ch)!
			p0 := dm.probability(0)!
			p1 := dm.probability(1)!
			pur := dm.purity()!
			tr := dm.trace()!
			herm := dm.is_hermitian(1e-12)!
			bool_out = math.abs(p0 - 0.5) < 1e-12 && math.abs(p1 - 0.5) < 1e-12
				&& math.abs(pur - 0.5) < 1e-12 && math.abs(tr.re - 1.0) < 1e-12
				&& math.abs(tr.im) < 1e-12 && herm
			bool_sec = herm
			float_out = p0
		}
		'sim_density_budget_exceeded' {
			nq := int(ctx.when_int(case_id, 'int_input')!)
			mem_lim := u64(ctx.when_int(case_id, 'int_limit')!)
			clim := quantum.preset_circuit_limits(nq, 8)!
			mut c := quantum.new_circuit(nq, nq, clim)!
			defer {
				c.destroy()
			}
			lim := sim_test_limits(8, 6, mem_lim, 1024)
			mut s := sim.new_simulator(sim.SimulatorConfig{
				mode:     .density_matrix
				limits:   lim
				fallback: .fail_closed
				rng_algo: .pcg32_v1
			})!
			defer {
				s.destroy()
			}
			bc := s.check_budget(&c)!
			int_out = i64(bc.required_bytes)
			if mut dm := sim.new_density_matrix(nq, lim) {
				dm.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'sim_probs_into_too_small' {
			dst_len := int(ctx.when_int(case_id, 'int_limit')!)
			lim := sim_test_limits(6, 4, 1024 * 1024, 1024)
			mut sv := sim.new_state_vector(2, lim)!
			defer {
				sv.destroy()
			}
			mut dst := []f64{len: dst_len, init: 7.5}
			dst.flags.set(.noslices)
			defer {
				unsafe {
					dst.free()
				}
			}
			if _ := sv.probabilities_into(mut dst) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			bool_out = dst[0] == 7.5 && dst[1] == 7.5
		}
		'sim_tensor_norm_parity' {
			lim := sim_test_limits(6, 4, 1024 * 1024, 1024)
			mut sv := sim.new_state_vector(2, lim)!
			defer {
				sv.destroy()
			}
			// Asymmetric 2-qubit complex state: H(q0); S(q0); X(q1)
			// -> (|10> + i|11>)/sqrt(2), i.e. idx 2 = 1/sqrt(2), idx 3 = i/sqrt(2).
			sv.apply_gate(quantum.Operation{
				kind: .h
				q0:   0
			})!
			sv.apply_gate(quantum.Operation{
				kind: .s
				q0:   0
			})!
			sv.apply_gate(quantum.Operation{
				kind: .x
				q0:   1
			})!
			mut t := sv.to_tensor()!
			defer {
				t.destroy()
			}
			shp := t.shape()
			int_out = shp.dim(0)!
			int_sec = shp.dim(1)!
			l2 := sv.tensor_l2_norm()!
			inv_sq2 := 1.0 / math.sqrt2
			entries_ok := math.abs(t.at_2d(0, 0)!) < 1e-12
				&& math.abs(t.at_2d(0, 1)!) < 1e-12
				&& math.abs(t.at_2d(1, 0)!) < 1e-12
				&& math.abs(t.at_2d(1, 1)!) < 1e-12
				&& math.abs(t.at_2d(2, 0)! - inv_sq2) < 1e-12
				&& math.abs(t.at_2d(2, 1)!) < 1e-12
				&& math.abs(t.at_2d(3, 0)!) < 1e-12
				&& math.abs(t.at_2d(3, 1)! - inv_sq2) < 1e-12
			bool_out = t.rank() == 2 && math.abs(l2 - 1.0) < 1e-12 && entries_ok
		}
		'sim_unset_config' {
			cfg := sim.SimulatorConfig{}
			if _ := cfg.validate() {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'sim_invalid_shots' {
			bad_shots := int(ctx.when_int(case_id, 'int_input')!)
			clim := quantum.preset_circuit_limits(2, 8)!
			mut c := quantum.new_circuit(1, 1, clim)!
			defer {
				c.destroy()
			}
			lim := sim_test_limits(6, 4, 1024 * 1024, 1024)
			mut s := sim.new_simulator(sim.SimulatorConfig{
				mode:     .statevector
				limits:   lim
				fallback: .fail_closed
				rng_algo: .pcg32_v1
			})!
			defer {
				s.destroy()
			}
			if mut ms := s.sample(&c, bad_shots, 1) {
				ms.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'sim_cbits_over_64' {
			ncbits := int(ctx.when_int(case_id, 'int_input')!)
			clim := quantum.CircuitLimits{
				max_qubits:    4
				max_cbits:     ncbits
				max_ops:       16
				max_registers: 4
			}
			mut c := quantum.new_circuit(1, ncbits, clim)!
			defer {
				c.destroy()
			}
			lim := sim_test_limits(6, 4, 1024 * 1024, 1024)
			mut s := sim.new_simulator(sim.SimulatorConfig{
				mode:     .statevector
				limits:   lim
				fallback: .fail_closed
				rng_algo: .pcg32_v1
			})!
			defer {
				s.destroy()
			}
			if mut ms := s.sample(&c, 10, 1) {
				ms.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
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

fn test_quantum_sim_contract() ! {
	cases := [
		'bell-and-endianness-statevector-exact',
		'ghz-3q-seeded-sampling-balanced',
		'statevector-budget-one-byte-short-fail-closed',
		'simulator-fallback-recommends-provider',
		'density-matrix-depolarizing-exact-maximally-mixed',
		'density-matrix-4n-budget-exceeded',
		'probabilities-into-undersized-dst-atomic',
		'tensor-export-shape-and-linalg-l2-norm',
		'unset-simulator-config-fails-closed',
		'invalid-shots-rejected',
		'classical-width-over-64-rejected',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'quantum-sim'
		test:     'tools.drift.tests.quantum_sim_drift_test#test_quantum_sim_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_sim_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
