module main

import base.clock
import base.context as bctx
import base.resources
import collections.bitset
import kernels.bits
import kernels.random
import observe
import quantum
import quantum.circuitio
import quantum.compile
import quantum.estimate
import quantum.noise
import quantum.provider
import quantum.qec
import quantum.sim
import quantum.stabilizer
import wire
import wire.http

struct DemoBackendState {
mut:
	submitted   int
	last_crc32c u32
	token_len   int
	tmp_jid     provider.JobId
}

fn demo_token_probe(raw []u8, user_data voidptr) ! {
	unsafe {
		mut out_len := &int(user_data)
		*out_len = raw.len
	}
}

fn demo_submit(self voidptr, mut ctx bctx.Context, env provider.ProviderCallEnv, qasm string, shots int, idem_key string) !provider.ProviderSubmitReply {
	_ = ctx
	_ = shots
	mut st := unsafe { &DemoBackendState(self) }
	if env.token != unsafe { nil } {
		env.token.expose(demo_token_probe, voidptr(&st.token_len))!
	}
	assert env.tls != unsafe { nil } && env.tls.mode == .verify_strict
	mut qb := []u8{len: qasm.len}
	defer {
		unsafe { qb.free() }
	}
	for i in 0 .. qasm.len {
		qb[i] = qasm[i]
	}
	st.last_crc32c = bits.crc32c(qb)
	st.submitted++
	st.tmp_jid.destroy()
	st.tmp_jid = provider.new_job_id('job-001', 'demo-cloud', idem_key)!
	reply := provider.new_submit_reply_accepted(&st.tmp_jid) or {
		st.tmp_jid.destroy()
		return err
	}
	st.tmp_jid.destroy()
	return reply
}

fn demo_status(self voidptr, mut ctx bctx.Context, env provider.ProviderCallEnv, id &provider.JobId) !provider.JobStatus {
	_ = self
	_ = ctx
	_ = env
	ts := clock.parse('2026-12-12T00:00:00Z')!
	return provider.new_job_status(id, .completed, ts, 0, 0)
}

fn demo_cancel(self voidptr, mut ctx bctx.Context, env provider.ProviderCallEnv, id &provider.JobId) !provider.JobStatus {
	_ = self
	_ = ctx
	_ = env
	ts := clock.parse('2026-12-12T00:00:00Z')!
	return provider.new_job_status(id, .completed, ts, 0, 0)
}

fn demo_result(self voidptr, mut ctx bctx.Context, env provider.ProviderCallEnv, id &provider.JobId) !provider.JobResult {
	_ = ctx
	_ = env
	st := unsafe { &DemoBackendState(self) }
	ts := clock.parse('2026-12-12T00:00:00Z')!
	counts := [
		provider.BitstringCount{
			bitstring: 0
			count:     64
		},
		provider.BitstringCount{
			bitstring: 3
			count:     64
		},
	]
	defer {
		unsafe { counts.free() }
	}
	return provider.new_job_result(id, 'demo-qpu-1', 'demo-cloud', 128, counts, resources.measured_cost(1280),
		ts, st.last_crc32c, 0.95)
}

fn bitset_test_bit(b &bitset.BitSet, idx int) bool {
	return b.test(idx) or { false }
}

fn run_demo() ! {
	limits := quantum.preset_circuit_limits(16, 256)!
	mut bell := quantum.new_circuit(2, 2, limits)!
	defer {
		bell.destroy()
	}
	q0 := bell.qubit(0)!
	q1 := bell.qubit(1)!
	c0 := bell.cbit(0)!
	c1 := bell.cbit(1)!
	bell.h(q0)!
	bell.cx(q0, q1)!
	bell.measure(q0, c0)!
	bell.measure(q1, c1)!
	bell.validate()!

	io_limits := circuitio.IoLimits{
		max_input_bytes:  4096
		max_output_bytes: 4096
		max_lines:        256
		max_diagnostics:  16
		circuit_limits:   limits
	}
	mut qasm_buf := []u8{len: 512}
	defer {
		unsafe { qasm_buf.free() }
	}
	qasm_len := circuitio.write_qasm_into(&bell, .openqasm_3, mut qasm_buf, io_limits)!
	assert qasm_len > 0

	sim_cfg := sim.SimulatorConfig{
		mode:     .statevector
		limits:   sim.SimLimits{
			max_statevector_qubits: 8
			max_density_qubits:     4
			max_memory_bytes:       resources.finite_limit(1 << 20)
			max_shots:              4096
			norm_tolerance:         1e-9
		}
		fallback: .fail_closed
		rng_algo: .xoshiro256ss_v1
	}
	mut s := sim.new_simulator(sim_cfg)!
	defer {
		s.destroy()
	}
	mut summary := s.sample(&bell, 256, 42)!
	defer {
		summary.destroy()
	}
	assert summary.count_of(0) + summary.count_of(3) == 256

	stab_limits := stabilizer.TableauLimits{
		max_qubits: 64
		max_shots:  1024
	}
	empty_det := []stabilizer.Detector{}
	mut batch := stabilizer.sample_circuit(&bell, empty_det, 128, 42, random.Algorithm.xoshiro256ss_v1,
		stab_limits)!
	defer {
		batch.destroy()
	}
	assert batch.shots() == 128

	mut topo := compile.line_topology(2)!
	defer {
		topo.destroy()
	}
	mut layout := compile.identity_layout(2)!
	defer {
		layout.destroy()
	}
	passes := [compile.PassKind.cancel_inverses, .route_swaps]
	defer {
		unsafe { passes.free() }
	}
	mut comp := compile.compile_circuit(&bell, &topo, &layout, compile.CompileConfig{
		basis:            compile.preset_basis_clifford_t()
		cost_model:       compile.CostModel{
			single_qubit_cost: 1.0
			two_qubit_cost:    10.0
			swap_cost:         30.0
			depth_weight:      1.0
		}
		passes:           passes
		max_compiled_ops: 256
	})!
	defer {
		comp.destroy()
	}

	mut assump := estimate.new_assumptions(estimate.AssumptionsConfig{
		version:                   'qest-v1'
		rotation_synthesis_factor: 10.0
		routing_overhead_factor:   1.5
		sensitivity_delta_rel:     0.1
	})!
	defer {
		assump.destroy()
	}
	mut est := estimate.estimate_circuit(&bell, estimate.ErrorBudget{
		total:     0.01
		logical:   0.004
		t_states:  0.003
		rotations: 0.003
	}, estimate.PhysicalModel{
		scheme:                     .surface_code_planar
		physical_error_rate:        0.001
		threshold_error_rate:       0.01
		cycle_time_ns:              1000
		prefactor:                  0.1
		magic_state_factory_qubits: 2000
		magic_state_factory_cycles: 20
	}, &assump)!
	defer {
		est.destroy()
	}
	assert est.code_distance >= 3

	ch := noise.depolarizing(0.01)!
	assert ch.verify_cptp(1e-12)! < 1e-12

	mut spec := qec.new_repetition_code(3)!
	defer {
		spec.destroy()
	}
	mut err_bits := bitset.new_bit_set(3)!
	defer {
		err_bits.destroy()
	}
	err_bits.set(1)!
	mut syn := spec.compute_syndrome(&err_bits, .bit_flip_x)!
	defer {
		syn.destroy()
	}
	mut dec := qec.new_decoder(&spec, qec.DecoderConfig{
		kind:             .repetition_min_weight
		sector:           .bit_flip_x
		max_iterations:   16
		max_shots:        1024
		confidence_level: 0.95
		ci_method:        .wilson
	})!
	defer {
		dec.destroy()
	}
	mut corr := bitset.new_bit_set(3)!
	defer {
		corr.destroy()
	}
	outcome := dec.decode(&syn, mut corr)!
	assert outcome.status == .converged && bitset_test_bit(&corr, 1)

	mut state := DemoBackendState{}
	clk := observe.system_clock_ref(.system_utc)!
	token := [u8(`s`), `e`, `c`, `r`, `e`, `t`]
	defer {
		unsafe { token.free() }
	}
	mut backend := provider.new_backend(provider.BackendConfig{
		endpoint:           'https://qpu.example.test:443/v1/jobs'
		tls:                wire.TlsPolicy{
			mode:            .verify_strict
			min_version:     .tls_1_3
			verify_hostname: true
			trust_store_id:  'system'
		}
		http_limits:        http.HttpLimits{
			max_uri_bytes:    1024
			max_headers:      32
			max_header_bytes: 4096
			max_body_bytes:   65536
			max_redirects:    2
		}
		capabilities:       provider.CapabilitiesConfig{
			backend_name:              'demo-qpu-1'
			provider_name:             'demo-cloud'
			max_qubits:                16
			max_shots:                 4096
			max_circuit_ops:           256
			supports_mid_circuit_meas: true
			supports_reset:            true
			supports_qasm3:            true
			basis:                     compile.preset_basis_clifford_t()
			cost_per_shot_micros:      10
		}
		shot_budget:        resources.finite_limit(4096)
		cost_budget_micros: resources.finite_limit(100_000)
		max_tracked_jobs:   32
		clock_ref:          clk
		provider:           provider.BackendProviderRef{
			self:      voidptr(&state)
			name:      'demo-cloud'
			submit_fn: demo_submit
			status_fn: demo_status
			cancel_fn: demo_cancel
			result_fn: demo_result
		}
	}, token, 64)!
	defer {
		backend.destroy()
	}
	mut compiled_circ := comp.clone_circuit()!
	defer {
		compiled_circ.destroy()
	}
	mut ctx := bctx.background()
	mut job_id := backend.submit(mut ctx, &compiled_circ, provider.SubmitOptions{
		shots:           128
		idempotency_key: 'bell-demo-1'
		max_cost_micros: resources.finite_limit(5000)
		format:          .openqasm_3
		qasm_limits:     io_limits
	})!
	defer {
		job_id.destroy()
	}
	mut res := backend.result(mut ctx, &job_id)!
	defer {
		res.destroy()
	}
	assert res.shots() == 128 && state.token_len == 6
	println('quantum tour ok')
}

fn main() {
	run_demo() or { panic(err) }
}
