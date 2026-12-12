module provider

import base.clock
import base.context as bctx
import base.resources
import kernels.bits
import observe
import quantum
import quantum.circuitio
import quantum.compile
import wire
import wire.http

struct LawState {
mut:
	calls       int
	next_disp   SubmitDisposition = .accepted
	next_state  JobState          = .queued
	last_crc32c u32
	tmp_jid     JobId
}

fn law_crc32c(s string) u32 {
	if s == '' {
		return bits.crc32c_finalize(bits.crc32c_init())
	}
	mut buf := []u8{len: s.len}
	defer {
		unsafe { buf.free() }
	}
	for i in 0 .. s.len {
		buf[i] = s[i]
	}
	return bits.crc32c(buf)
}

fn law_submit(self voidptr, mut ctx bctx.Context, env ProviderCallEnv, qasm string, shots int, idem_key string) !ProviderSubmitReply {
	_ = ctx
	_ = env
	_ = shots
	mut st := unsafe { &LawState(self) }
	st.calls++
	st.last_crc32c = law_crc32c(qasm)
	if st.next_disp == .rejected_not_executed {
		return new_submit_reply_rejected(400)
	}
	if st.next_disp == .outcome_unknown {
		return new_submit_reply_unknown(504)
	}
	id_str := 'law-job-${st.calls}'
	st.tmp_jid = new_job_id(id_str, 'law-cloud', idem_key) or {
		free_str(id_str)
		return err
	}
	free_str(id_str)
	reply := new_submit_reply_accepted(&st.tmp_jid) or {
		st.tmp_jid.destroy()
		return err
	}
	st.tmp_jid.destroy()
	return reply
}

fn law_status(self voidptr, mut ctx bctx.Context, env ProviderCallEnv, id &JobId) !JobStatus {
	_ = ctx
	_ = env
	st := unsafe { &LawState(self) }
	ts := clock.parse('2026-12-12T00:00:00Z')!
	return new_job_status(id, st.next_state, ts, 0, 0)
}

fn law_cancel(self voidptr, mut ctx bctx.Context, env ProviderCallEnv, id &JobId) !JobStatus {
	_ = ctx
	_ = env
	st := unsafe { &LawState(self) }
	ts := clock.parse('2026-12-12T00:00:00Z')!
	return new_job_status(id, st.next_state, ts, 0, 0)
}

fn law_result(self voidptr, mut ctx bctx.Context, env ProviderCallEnv, id &JobId) !JobResult {
	_ = ctx
	_ = env
	st := unsafe { &LawState(self) }
	ts := clock.parse('2026-12-12T00:00:00Z')!
	counts := [BitstringCount{
		bitstring: 0
		count:     50
	}]
	defer {
		unsafe { counts.free() }
	}
	return new_job_result(id, 'law-qpu', 'law-cloud', 50, counts, resources.measured_cost(500),
		ts, st.last_crc32c, 0.95)
}

fn test_law_quota_conservation_and_idempotency() ! {
	mut st := LawState{}
	clk := observe.system_clock_ref(.system_utc)!
	shot_budget := u64(300)
	cost_budget := u64(3000)
	cfg := BackendConfig{
		endpoint:           'https://law.example.test:443/v1'
		tls:                wire.TlsPolicy{
			mode:            .verify_strict
			min_version:     .tls_1_3
			verify_hostname: true
			trust_store_id:  'system'
		}
		http_limits:        http.HttpLimits{
			max_uri_bytes:    1024
			max_headers:      16
			max_header_bytes: 2048
			max_body_bytes:   32768
			max_redirects:    1
		}
		capabilities:       CapabilitiesConfig{
			backend_name:              'law-qpu'
			provider_name:             'law-cloud'
			max_qubits:                4
			max_shots:                 200
			max_circuit_ops:           32
			supports_mid_circuit_meas: true
			supports_reset:            true
			supports_qasm3:            true
			basis:                     compile.preset_basis_clifford_t()
			cost_per_shot_micros:      10
		}
		shot_budget:        resources.finite_limit(shot_budget)
		cost_budget_micros: resources.finite_limit(cost_budget)
		max_tracked_jobs:   8
		clock_ref:          clk
		provider:           BackendProviderRef{
			self:      voidptr(&st)
			name:      'law-cloud'
			submit_fn: law_submit
			status_fn: law_status
			cancel_fn: law_cancel
			result_fn: law_result
		}
	}
	tok := [u8(`a`), `b`, `c`]
	defer {
		unsafe { tok.free() }
	}
	mut b := new_backend(cfg, tok, 16)!
	defer {
		b.destroy()
	}
	lim := quantum.preset_circuit_limits(4, 16)!
	mut c := quantum.new_circuit(1, 1, lim)!
	defer {
		c.destroy()
	}
	c.h(c.qubit(0)!)!
	c.measure(c.qubit(0)!, c.cbit(0)!)!
	io_lim := circuitio.IoLimits{
		max_input_bytes:  2048
		max_output_bytes: 2048
		max_lines:        128
		max_diagnostics:  8
		circuit_limits:   lim
	}
	mut ctx := bctx.background()
	opts := SubmitOptions{
		shots:           50
		idempotency_key: 'law-1'
		max_cost_micros: resources.finite_limit(1000)
		format:          .openqasm_3
		qasm_limits:     io_lim
	}
	mut j1 := b.submit(mut ctx, &c, opts)!
	defer {
		j1.destroy()
	}
	for _ in 0 .. 5 {
		mut j_rep := b.submit(mut ctx, &c, opts)!
		assert j1.equals(&j_rep)
		j_rep.destroy()
	}
	assert st.calls == 1
	assert b.used_shots() + (b.remaining_shots() or { u64(0) }) == shot_budget
	assert b.used_cost_micros() + (b.remaining_cost_micros() or { u64(0) }) == cost_budget

	// Terminal stickiness law
	st.next_state = .completed
	mut s1 := b.status(mut ctx, &j1)!
	assert s1.state() == .completed
	s1.destroy()
	st.next_state = .running
	mut s2 := b.status(mut ctx, &j1)!
	assert s2.state() == .completed
	s2.destroy()
}
