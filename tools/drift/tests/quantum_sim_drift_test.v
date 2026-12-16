module main

import base.errors
import base.resources
import drift_v
import kernels.random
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
		'sim_fusion_local_2q_parity' {
			nq := int(ctx.when_int(case_id, 'int_input')!)
			n_ops := int(ctx.when_int(case_id, 'int_arg')!)
			clim := quantum.preset_circuit_limits(nq, n_ops + 16)!
			mut c := quantum.new_circuit(nq, nq, clim)!
			defer {
				c.destroy()
			}
			mut gen := random.seeded(random.seed_from_u64(9051), .xoshiro256ss_v1)!
			for _ in 0 .. n_ops {
				pick := int(gen.next_u64_bounded(10)!)
				if pick < 6 {
					q := int(gen.next_u64_bounded(u64(nq))!)
					qh := c.qubit(q)!
					ang := gen.uniform_f64(-math.pi, math.pi)!
					match pick {
						0 { c.h(qh)! }
						1 { c.rx(qh, ang)! }
						2 { c.ry(qh, ang)! }
						3 { c.rz(qh, ang)! }
						4 { c.phase(qh, ang)! }
						else { c.t(qh)! }
					}
				} else {
					q0 := int(gen.next_u64_bounded(u64(nq))!)
					mut q1 := int(gen.next_u64_bounded(u64(nq - 1))!)
					if q1 >= q0 {
						q1++
					}
					qa := c.qubit(q0)!
					qb := c.qubit(q1)!
					match pick {
						6 { c.cx(qa, qb)! }
						7 { c.cy(qa, qb)! }
						8 { c.cz(qa, qb)! }
						else { c.swap(qa, qb)! }
					}
				}
			}
			lim := sim_test_limits(8, 4, 1024 * 1024, 4096)
			mut sv_ref := sim.new_state_vector(nq, lim)!
			defer {
				sv_ref.destroy()
			}
			mut sv_fus := sim.new_state_vector(nq, lim)!
			defer {
				sv_fus.destroy()
			}
			mut r1 := random.seeded(random.seed_from_u64(1), .xoshiro256ss_v1)!
			mut r2 := random.seeded(random.seed_from_u64(1), .xoshiro256ss_v1)!
			mut cb1 := sv_ref.apply_circuit(&c, mut r1)!
			defer {
				unsafe {
					cb1.free()
				}
			}
			mut plan := sim.fuse_local_gates(&c, .local_2q)!
			defer {
				plan.destroy()
			}
			mut cb2 := sv_fus.apply_fused_plan(&plan, mut r2)!
			defer {
				unsafe {
					cb2.free()
				}
			}
			mut l2_sq := 0.0
			mut max_e := 0.0
			for i in 0 .. sv_ref.dim() {
				ar := sv_ref.amplitude(i)!
				af := sv_fus.amplitude(i)!
				d := af.sub(ar).norm_sq()
				l2_sq += d
				e := math.sqrt(d)
				if e > max_e {
					max_e = e
				}
			}
			norm2 := math.sqrt(sv_fus.norm_sq()!)
			reduced := plan.unitary_sweep_count() < plan.original_op_count()
			int_out = if reduced { i64(1) } else { i64(0) }
			bool_out = math.sqrt(l2_sq) <= 1e-12 && max_e <= 1e-12
			bool_sec = math.abs(norm2 - 1.0) <= 1e-12 && reduced
		}
		'sim_fusion_fence_respect' {
			lim := sim_test_limits(6, 4, 1024 * 1024, 4096)
			clim := quantum.preset_circuit_limits(3, 32)!
			mut c_bar := quantum.new_circuit(2, 2, clim)!
			defer {
				c_bar.destroy()
			}
			// Opposite-wire barrier proves fencing is global across all qubits, not only barrier.q0.
			bq0 := c_bar.qubit(0)!
			bq1 := c_bar.qubit(1)!
			c_bar.x(bq0)!
			c_bar.barrier(bq1)!
			c_bar.x(bq0)!
			mut p_bar := sim.fuse_local_gates(&c_bar, .local_2q)!
			defer {
				p_bar.destroy()
			}
			int_out = i64(p_bar.block_count())
			bool_sec = p_bar.unitary_sweep_count() == 2

			mut cm := quantum.new_circuit(3, 3, clim)!
			defer {
				cm.destroy()
			}
			q0 := cm.qubit(0)!
			q1 := cm.qubit(1)!
			q2 := cm.qubit(2)!
			cm.rx(q0, 0.8)!
			cm.ry(q1, -0.6)!
			cm.cx(q0, q1)!
			cm.barrier(q0)!
			cm.measure_in_basis(q0, cm.cbit(0)!, .x)!
			cm.reset(q0)!
			cm.h(q0)!
			cm.cz(q0, q2)!
			cm.measure(q1, cm.cbit(1)!)!
			cm.measure(q2, cm.cbit(2)!)!

			mut sv_u := sim.new_state_vector(3, lim)!
			defer {
				sv_u.destroy()
			}
			mut sv_f := sim.new_state_vector(3, lim)!
			defer {
				sv_f.destroy()
			}
			mut ru := random.seeded(random.seed_from_u64(55), .pcg32_v1)!
			mut rf := random.seeded(random.seed_from_u64(55), .pcg32_v1)!
			mut bu := sv_u.apply_circuit(&cm, mut ru)!
			defer {
				unsafe {
					bu.free()
				}
			}
			mut bf := sv_f.apply_circuit_fused(&cm, .local_2q, mut rf)!
			defer {
				unsafe {
					bf.free()
				}
			}
			mut bits_match := bu.len == bf.len
			for k in 0 .. bu.len {
				if bu[k] != bf[k] {
					bits_match = false
				}
			}
			mut l2_sq := 0.0
			for i in 0 .. sv_u.dim() {
				au := sv_u.amplitude(i)!
				af := sv_f.amplitude(i)!
				l2_sq += af.sub(au).norm_sq()
			}
			bool_out = bits_match && math.sqrt(l2_sq) <= 1e-12
		}
		'sim_fusion_density_rejected' {
			lim := sim_test_limits(6, 4, 1024 * 1024, 1024)
			mut dm_rejected := false
			if _ := (sim.SimulatorConfig{
				mode:        .density_matrix
				limits:      lim
				fallback:    .fail_closed
				rng_algo:    .pcg32_v1
				fusion_mode: .local_2q
			}).validate()
			{
				dm_rejected = false
			} else {
				dm_rejected = errors.code_of(err) == sim.err_invalid_config
				errors.destroy_error(err)
			}
			clim := quantum.preset_circuit_limits(2, 8)!
			mut c := quantum.new_circuit(1, 1, clim)!
			defer {
				c.destroy()
			}
			c.h(c.qubit(0)!)!
			c.measure(c.qubit(0)!, c.cbit(0)!)!
			mut nm := noise.new_noise_model(noise.max_cptp_tolerance)!
			defer {
				nm.destroy()
			}
			mut s := sim.new_simulator(sim.SimulatorConfig{
				mode:        .statevector
				limits:      lim
				fallback:    .fail_closed
				rng_algo:    .pcg32_v1
				fusion_mode: .local_2q
			})!
			defer {
				s.destroy()
			}
			if mut ms := s.sample_noisy(&c, &nm, 16, 1) {
				ms.destroy()
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			bool_out = dm_rejected && !ok
		}
		'sim_unset_optin_policies' {
			lim := sim_test_limits(6, 4, 1024 * 1024, 1024)
			mut fusion_unset_bad := false
			if _ := (sim.SimulatorConfig{
				mode:        .statevector
				limits:      lim
				fallback:    .fail_closed
				rng_algo:    .pcg32_v1
				fusion_mode: .unset
			}).validate()
			{
				fusion_unset_bad = false
			} else {
				fusion_unset_bad = errors.code_of(err) == sim.err_invalid_config
				errors.destroy_error(err)
			}
			if _ := (sim.SimulatorConfig{
				mode:          .statevector
				limits:        lim
				fallback:      .fail_closed
				rng_algo:      .pcg32_v1
				sample_method: .unset
			}).validate()
			{
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			bool_out = fusion_unset_bad && !ok
		}
		'sim_alias_vose_parity' {
			shots := int(ctx.when_int(case_id, 'int_input')!)
			seed := u64(ctx.when_int(case_id, 'int_arg')!)
			lim := sim_test_limits(6, 4, 1024 * 1024, 200_000)
			clim := quantum.preset_circuit_limits(4, 32)!
			mut c := quantum.new_circuit(4, 4, clim)!
			defer {
				c.destroy()
			}
			// Entangle qubits 0..2; keep qubit 3 in |0> so basis states 8..15 have exact zero mass.
			q0 := c.qubit(0)!
			q1 := c.qubit(1)!
			q2 := c.qubit(2)!
			q3 := c.qubit(3)!
			c.ry(q0, 0.7)!
			c.ry(q1, 1.1)!
			c.cx(q0, q1)!
			c.ry(q2, 0.5)!
			c.cx(q1, q2)!
			c.rz(q2, -0.4)!
			c.measure(q0, c.cbit(0)!)!
			c.measure(q1, c.cbit(1)!)!
			c.measure(q2, c.cbit(2)!)!
			c.measure(q3, c.cbit(3)!)!

			mut sv := sim.new_state_vector(4, lim)!
			defer {
				sv.destroy()
			}
			for i in 0 .. c.op_count() {
				g := c.op_at(i)!
				if g.kind.is_unitary() {
					sv.apply_gate(g)!
				}
			}
			dim := sv.dim()
			mut probs := []f64{len: dim}
			probs.flags.set(.noslices)
			defer {
				unsafe {
					probs.free()
				}
			}
			sv.probabilities_into(mut probs)!

			// Level 1 deterministic table mass oracle.
			mut tbl := sim.new_alias_table(probs)!
			defer {
				tbl.destroy()
			}
			mut recon := []f64{len: dim}
			recon.flags.set(.noslices)
			defer {
				unsafe {
					recon.free()
				}
			}
			inv_n := 1.0 / f64(dim)
			mut table_ok := true
			for i in 0 .. dim {
				bp := tbl.bucket_prob(i)!
				ba := tbl.bucket_alias(i)!
				if !math.is_finite(bp) || bp < 0.0 || bp > 1.0 || ba < 0 || ba >= dim {
					table_ok = false
				}
				recon[i] += bp * inv_n
				recon[ba] += (1.0 - bp) * inv_n
			}
			for i in 0 .. dim {
				if probs[i] == 0.0 {
					if recon[i] != 0.0 {
						table_ok = false
					}
				} else if math.abs(recon[i] - probs[i]) > 1e-13 {
					table_ok = false
				}
			}
			bool_out = table_ok

			// Level 2 statistical TVD + deterministic replay oracle.
			mut s := sim.new_simulator(sim.SimulatorConfig{
				mode:          .statevector
				limits:        lim
				fallback:      .fail_closed
				rng_algo:      .xoshiro256ss_v1
				sample_method: .alias_vose_v1
			})!
			defer {
				s.destroy()
			}
			mut ms1 := s.sample(&c, shots, seed)!
			defer {
				ms1.destroy()
			}
			mut ms2 := s.sample(&c, shots, seed)!
			defer {
				ms2.destroy()
			}
			mut replay_ok := ms1.unique_outcomes() == ms2.unique_outcomes()
			for i in 0 .. ms1.unique_outcomes() {
				o1 := ms1.outcome_at(i)!
				o2 := ms2.outcome_at(i)!
				if o1.bitstring != o2.bitstring || o1.count != o2.count {
					replay_ok = false
				}
			}
			mut zeros_ok := true
			mut tvd := 0.0
			for i in 0 .. dim {
				if probs[i] == 0.0 && ms1.count_of(u64(i)) != 0 {
					zeros_ok = false
				}
				tvd += math.abs(ms1.empirical_prob(u64(i)) - probs[i])
			}
			tvd *= 0.5
			int_out = i64(ms1.shots())
			bool_sec = replay_ok && zeros_ok && tvd <= 0.01
		}
		'sim_alias_vose_midcircuit_rejected' {
			lim := sim_test_limits(6, 4, 1024 * 1024, 4096)
			clim := quantum.preset_circuit_limits(2, 16)!
			mut s := sim.new_simulator(sim.SimulatorConfig{
				mode:          .statevector
				limits:        lim
				fallback:      .fail_closed
				rng_algo:      .xoshiro256ss_v1
				sample_method: .alias_vose_v1
			})!
			defer {
				s.destroy()
			}
			mut nm := noise.new_noise_model(noise.max_cptp_tolerance)!
			defer {
				nm.destroy()
			}
			// Verify all 4 non-terminal circuit classes fail closed on both sample and sample_noisy.
			mut all_rejected := true
			for kind in 0 .. 4 {
				mut c := quantum.new_circuit(1, 1, clim)!
				q0 := c.qubit(0)!
				c0 := c.cbit(0)!
				if kind == 0 {
					c.h(q0)!
					c.measure(q0, c0)!
					c.x(q0)!
				} else if kind == 1 {
					c.reset(q0)!
					c.measure(q0, c0)!
				} else if kind == 2 {
					c.measure_in_basis(q0, c0, .x)!
				} else {
					c.measure_in_basis(q0, c0, .y)!
				}
				if mut ms := s.sample(&c, 64, 7) {
					ms.destroy()
					all_rejected = false
				} else {
					code := errors.code_of(err)
					cat := errors.code_name(errors.category_of(err))
					errors.destroy_error(err)
					if code != sim.err_invalid_config || cat != 'invalid_input' {
						all_rejected = false
					}
				}
				if mut msn := s.sample_noisy(&c, &nm, 64, 7) {
					msn.destroy()
					all_rejected = false
				} else {
					code := errors.code_of(err)
					cat := errors.code_name(errors.category_of(err))
					errors.destroy_error(err)
					if code != sim.err_invalid_config || cat != 'invalid_input' {
						all_rejected = false
					}
				}
				c.destroy()
			}
			ok = !all_rejected
			if all_rejected {
				err_code = '${sim.err_invalid_config}'
				category = 'invalid_input'
			}
			bool_out = all_rejected
		}
		'sim_default_zero_drift' {
			shots := int(ctx.when_int(case_id, 'int_input')!)
			seed := u64(ctx.when_int(case_id, 'int_arg')!)
			lim := sim_test_limits(6, 4, 1024 * 1024, 4096)
			clim := quantum.preset_circuit_limits(3, 32)!
			mut c_unitary := quantum.new_circuit(3, 3, clim)!
			defer {
				c_unitary.destroy()
			}
			uq0 := c_unitary.qubit(0)!
			uq1 := c_unitary.qubit(1)!
			uq2 := c_unitary.qubit(2)!
			c_unitary.rx(uq0, 0.7)!
			c_unitary.ry(uq1, 0.9)!
			c_unitary.cx(uq0, uq1)!
			c_unitary.rz(uq1, -0.4)!
			c_unitary.cx(uq1, uq2)!

			// Pre-measurement amplitude bits pinned against frozen v0.1.1 IEEE-754 golden values.
			golden_re := [u64(0x3fea871fc67520c6), 0x3f9e57a967585752, 0, 0, 0, 0, 0x3fd9a0f94c0d18fd,
				0xbfaf68241c691a0c]!
			golden_im := [u64(0x3fc582841bb2a214), 0xbfc2b5e281d9bfdb, 0, 0, 0, 0, 0xbfb4c7e6a418c51e,
				0xbfd35de85aa13549]!
			mut sv_a := sim.new_state_vector(3, lim)!
			defer {
				sv_a.destroy()
			}
			mut sv_b := sim.new_state_vector(3, lim)!
			defer {
				sv_b.destroy()
			}
			mut ra := random.seeded(random.seed_from_u64(seed), .pcg32_v1)!
			mut rb := random.seeded(random.seed_from_u64(seed), .pcg32_v1)!
			mut ba := sv_a.apply_circuit(&c_unitary, mut ra)!
			defer {
				unsafe {
					ba.free()
				}
			}
			mut bb := sv_b.apply_circuit_fused(&c_unitary, .disabled, mut rb)!
			defer {
				unsafe {
					bb.free()
				}
			}
			mut amp_exact := true
			for i in 0 .. sv_a.dim() {
				aa := sv_a.amplitude(i)!
				ab := sv_b.amplitude(i)!
				if math.f64_bits(aa.re) != golden_re[i] || math.f64_bits(aa.im) != golden_im[i]
					|| math.f64_bits(ab.re) != golden_re[i]
					|| math.f64_bits(ab.im) != golden_im[i] {
					amp_exact = false
				}
			}
			bool_out = amp_exact

			// Append terminal Z measurements and verify frozen v0.1.1 PCG32 seed=77 golden counts.
			c_unitary.measure(uq0, c_unitary.cbit(0)!)!
			c_unitary.measure(uq1, c_unitary.cbit(1)!)!
			c_unitary.measure(uq2, c_unitary.cbit(2)!)!
			mut s_def := sim.new_simulator(sim.SimulatorConfig{
				mode:     .statevector
				limits:   lim
				fallback: .fail_closed
				rng_algo: .pcg32_v1
			})!
			defer {
				s_def.destroy()
			}
			mut ms_def := s_def.sample(&c_unitary, shots, seed)!
			defer {
				ms_def.destroy()
			}
			counts_exact := ms_def.unique_outcomes() == 4 && ms_def.count_of(0) == 729
				&& ms_def.count_of(1) == 26 && ms_def.count_of(6) == 173
				&& ms_def.count_of(7) == 96
			int_out = i64(ms_def.shots())
			bool_sec = counts_exact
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
		'local-2q-gate-fusion-amplitude-and-norm-parity',
		'local-fusion-respects-barrier-reset-measure-fences',
		'fusion-rejected-in-density-and-noisy-modes',
		'unset-fusion-or-sample-method-fails-closed',
		'alias-vose-deterministic-table-and-tvd-parity',
		'alias-vose-rejected-on-midcircuit-measurement',
		'default-config-preserves-unfused-cdf-bit-exact',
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
