module provider

import base.clock
import base.context as bctx
import base.errors
import base.resources
import kernels.bits
import observe
import quantum
import quantum.circuitio
import quantum.compile
import wire
import wire.http

struct MockState {
mut:
	submit_calls    int
	status_calls    int
	cancel_calls    int
	result_calls    int
	token_len       int
	saw_strict      bool
	last_crc32c     u32
	next_disp       SubmitDisposition = .accepted
	submit_err      bool
	next_state      JobState = .completed
	corrupt_crc     bool
	corrupt_b       bool
	bad_submit_prov bool
	bad_submit_key  bool
	bad_status_jid  bool
	out_of_width_bs bool
	tmp_jid         JobId
}

fn probe_token(raw []u8, user_data voidptr) ! {
	unsafe {
		mut out := &int(user_data)
		*out = raw.len
	}
}

fn mock_crc32c(s string) u32 {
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

fn mock_submit(self voidptr, mut ctx bctx.Context, env ProviderCallEnv, qasm string, shots int, idem_key string) !ProviderSubmitReply {
	_ = ctx
	_ = shots
	mut st := unsafe { &MockState(self) }
	st.submit_calls++
	if env.token != unsafe { nil } {
		env.token.expose(probe_token, voidptr(&st.token_len))!
	}
	st.saw_strict = env.tls != unsafe { nil } && env.tls.mode == .verify_strict
		&& env.tls.verify_hostname && env.endpoint != unsafe { nil }
		&& env.endpoint.scheme == 'https' && env.http_limits != unsafe { nil }
	st.last_crc32c = mock_crc32c(qasm)
	if st.submit_err {
		return errors.new_literal(err_provider_failed, .unavailable, 'transport failure')
	}
	match st.next_disp {
		.accepted {
			id_str := 'job-${st.submit_calls}'
			prov_str := if st.bad_submit_prov { 'wrong-cloud' } else { 'mock-cloud' }
			key_str := if st.bad_submit_key { 'wrong-key' } else { idem_key }
			st.tmp_jid = new_job_id(id_str, prov_str, key_str) or {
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
		.rejected_not_executed {
			return new_submit_reply_rejected(400)
		}
		.outcome_unknown {
			return new_submit_reply_unknown(504)
		}
		else {
			return new_submit_reply_unknown(500)
		}
	}
}

fn mock_status(self voidptr, mut ctx bctx.Context, env ProviderCallEnv, id &JobId) !JobStatus {
	_ = ctx
	_ = env
	mut st := unsafe { &MockState(self) }
	st.status_calls++
	ts := clock.parse('2026-12-12T00:00:00Z')!
	if st.bad_status_jid {
		st.tmp_jid = new_job_id('wrong-job', 'mock-cloud', 'wrong-key')!
		res := new_job_status(&st.tmp_jid, st.next_state, ts, 0, 0) or {
			st.tmp_jid.destroy()
			return err
		}
		st.tmp_jid.destroy()
		return res
	}
	return new_job_status(id, st.next_state, ts, 0, 0)
}

fn mock_cancel(self voidptr, mut ctx bctx.Context, env ProviderCallEnv, id &JobId) !JobStatus {
	_ = ctx
	_ = env
	mut st := unsafe { &MockState(self) }
	st.cancel_calls++
	ts := clock.parse('2026-12-12T00:00:00Z')!
	return new_job_status(id, .canceled, ts, 0, 0)
}

fn mock_result(self voidptr, mut ctx bctx.Context, env ProviderCallEnv, id &JobId) !JobResult {
	_ = ctx
	_ = env
	mut st := unsafe { &MockState(self) }
	st.result_calls++
	ts := clock.parse('2026-12-12T00:00:00Z')!
	counts := if st.out_of_width_bs {
		[
			BitstringCount{
				bitstring: 4
				count:     100
			},
		]
	} else {
		[
			BitstringCount{
				bitstring: 0
				count:     60
			},
			BitstringCount{
				bitstring: 3
				count:     40
			},
		]
	}
	defer {
		unsafe { counts.free() }
	}
	crc := if st.corrupt_crc { st.last_crc32c ^ u32(0xff) } else { st.last_crc32c }
	b_name := if st.corrupt_b { 'wrong-backend' } else { 'mock-qpu-1' }
	return new_job_result(id, b_name, 'mock-cloud', 100, counts, resources.measured_cost(1000),
		ts, crc, 0.95)
}

fn make_io_limits() !circuitio.IoLimits {
	lim := quantum.preset_circuit_limits(16, 128)!
	return circuitio.IoLimits{
		max_input_bytes:  4096
		max_output_bytes: 4096
		max_lines:        256
		max_diagnostics:  16
		circuit_limits:   lim
	}
}

fn make_bell_circuit() !quantum.Circuit {
	lim := quantum.preset_circuit_limits(16, 128)!
	mut c := quantum.new_circuit(2, 2, lim)!
	q0 := c.qubit(0)!
	q1 := c.qubit(1)!
	c0 := c.cbit(0)!
	c1 := c.cbit(1)!
	c.h(q0)!
	c.cx(q0, q1)!
	c.measure(q0, c0)!
	c.measure(q1, c1)!
	return c
}

fn make_cfg(mut st MockState, shot_budget u64, cost_budget u64, max_jobs int) !BackendConfig {
	clk := observe.system_clock_ref(.system_utc)!
	return BackendConfig{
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
		capabilities:       CapabilitiesConfig{
			backend_name:              'mock-qpu-1'
			provider_name:             'mock-cloud'
			max_qubits:                4
			max_shots:                 1000
			max_circuit_ops:           64
			supports_mid_circuit_meas: false
			supports_reset:            false
			supports_qasm3:            true
			basis:                     compile.preset_basis_clifford_t()
			cost_per_shot_micros:      10
		}
		shot_budget:        resources.finite_limit(shot_budget)
		cost_budget_micros: resources.finite_limit(cost_budget)
		max_tracked_jobs:   max_jobs
		clock_ref:          clk
		provider:           BackendProviderRef{
			self:      voidptr(&st)
			name:      'mock-cloud'
			submit_fn: mock_submit
			status_fn: mock_status
			cancel_fn: mock_cancel
			result_fn: mock_result
		}
	}
}

fn test_capabilities_and_supports_circuit() ! {
	assert !has_builtin_remote_transport()
	cfg := CapabilitiesConfig{
		backend_name:              'qpu-a'
		provider_name:             'prov-a'
		max_qubits:                2
		max_shots:                 500
		max_circuit_ops:           16
		supports_mid_circuit_meas: false
		supports_reset:            false
		supports_qasm3:            true
		basis:                     compile.preset_basis_clifford_t()
		cost_per_shot_micros:      5
	}
	mut caps := new_capabilities(cfg)!
	defer {
		caps.destroy()
	}
	caps.validate()!
	assert caps.is_valid() && caps.backend_name() == 'qpu-a' && caps.provider_name() == 'prov-a'
	assert caps.estimated_cost_micros(100)! == 500

	mut cloned := caps.clone()!
	defer {
		cloned.destroy()
	}
	assert cloned.max_qubits() == 2

	mut bell := make_bell_circuit()!
	defer {
		bell.destroy()
	}
	caps.supports_circuit(&bell, 100)!

	// Shots > max_shots fails with err_unsupported_capability
	if _ := caps.supports_circuit(&bell, 501) {
		assert false
	} else {
		assert errors.code_of(err) == err_unsupported_capability
		errors.destroy_error(err)
	}

	// Unsupported gate (rx not in clifford_t)
	lim := quantum.preset_circuit_limits(4, 16)!
	mut rx_circ := quantum.new_circuit(1, 0, lim)!
	defer {
		rx_circ.destroy()
	}
	rx_circ.rx(rx_circ.qubit(0)!, 0.5)!
	if _ := caps.supports_circuit(&rx_circ, 10) {
		assert false
	} else {
		assert errors.code_of(err) == err_unsupported_capability
		errors.destroy_error(err)
	}

	// Reset unsupported
	mut rst_circ := quantum.new_circuit(1, 0, lim)!
	defer {
		rst_circ.destroy()
	}
	rst_circ.reset(rst_circ.qubit(0)!)!
	if _ := caps.supports_circuit(&rst_circ, 10) {
		assert false
	} else {
		assert errors.code_of(err) == err_unsupported_capability
		errors.destroy_error(err)
	}

	// Mid-circuit measurement unsupported
	mut mid_circ := quantum.new_circuit(1, 1, lim)!
	defer {
		mid_circ.destroy()
	}
	q0 := mid_circ.qubit(0)!
	c0 := mid_circ.cbit(0)!
	mid_circ.measure(q0, c0)!
	mid_circ.x(q0)!
	if _ := caps.supports_circuit(&mid_circ, 10) {
		assert false
	} else {
		assert errors.code_of(err) == err_unsupported_capability
		errors.destroy_error(err)
	}

	caps.destroy()
	caps.destroy() // idempotent
	assert !caps.is_valid()
}

fn test_tls_and_config_fail_closed() ! {
	mut st := MockState{}
	mut cfg := make_cfg(mut st, 1000, 10000, 8)!

	mut http_cfg := BackendConfig{
		...cfg
		endpoint: 'http://qpu.example.test:80/v1/jobs'
	}
	if _ := http_cfg.validate() {
		assert false
	} else {
		assert errors.code_of(err) == err_tls_required
		errors.destroy_error(err)
	}

	mut plain_tls := BackendConfig{
		...cfg
		tls: wire.TlsPolicy{
			mode: .disabled_plaintext_only
		}
	}
	if _ := plain_tls.validate() {
		assert false
	} else {
		assert errors.code_of(err) == err_tls_required
		errors.destroy_error(err)
	}

	// Empty token fails new_backend
	empty_tok := []u8{}
	if _ := new_backend(cfg, empty_tok, 64) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}
}

fn test_backend_submit_idempotency_quotas_and_lifecycle() ! {
	mut st := MockState{}
	cfg := make_cfg(mut st, 100, 1000, 2)!
	tok := [u8(`t`), `o`, `k`, `-`, `1`, `2`, `3`, `4`]
	defer {
		unsafe { tok.free() }
	}
	mut b := new_backend(cfg, tok, 64)!
	defer {
		b.destroy()
	}
	assert !b.str().contains('tok-1234')

	mut bell := make_bell_circuit()!
	defer {
		bell.destroy()
	}
	io_lim := make_io_limits()!
	opts := SubmitOptions{
		shots:           100
		idempotency_key: 'idem-1'
		max_cost_micros: resources.finite_limit(2000)
		format:          .openqasm_3
		qasm_limits:     io_lim
	}
	mut ctx := bctx.background()
	mut jid1 := b.submit(mut ctx, &bell, opts)!
	defer {
		jid1.destroy()
	}
	assert st.submit_calls == 1 && st.token_len == 8 && st.saw_strict
	assert b.used_shots() == 100 && b.remaining_shots() or { u64(999) } == 0

	// Replay succeeds even when remaining_shots == 0
	mut jid2 := b.submit(mut ctx, &bell, opts)!
	defer {
		jid2.destroy()
	}
	assert jid1.equals(&jid2) && st.submit_calls == 1

	// Conflicting payload with same key fails with err_idempotency_conflict
	lim := quantum.preset_circuit_limits(4, 16)!
	mut other := quantum.new_circuit(1, 1, lim)!
	defer {
		other.destroy()
	}
	other.x(other.qubit(0)!)!
	other.measure(other.qubit(0)!, other.cbit(0)!)!
	if _ := b.submit(mut ctx, &other, opts) {
		assert false
	} else {
		assert errors.code_of(err) == err_idempotency_conflict
		errors.destroy_error(err)
	}

	// Best-effort cancel on already completed job does not call cancel_fn
	mut c_st := b.cancel(mut ctx, &jid1)!
	defer {
		c_st.destroy()
	}
	assert c_st.state() == .completed && c_st.is_terminal() && st.cancel_calls == 0

	// Result succeeds and validates CRC32C
	mut res := b.result(mut ctx, &jid1)!
	defer {
		res.destroy()
	}
	assert res.shots() == 100 && res.count_of(0) == 60 && res.count_of(3) == 40

	// Terminal job can be forgotten
	b.forget_terminal(&jid1)!
	assert b.tracked_jobs() == 0

	b.destroy()
	b.destroy() // idempotent
}

fn test_rejection_rollback_and_unknown_outcome_retention() ! {
	mut st := MockState{
		next_disp: .rejected_not_executed
	}
	cfg := make_cfg(mut st, 500, 5000, 4)!
	tok := [u8(`s`), `e`, `c`]
	defer {
		unsafe { tok.free() }
	}
	mut b := new_backend(cfg, tok, 32)!
	defer {
		b.destroy()
	}
	mut bell := make_bell_circuit()!
	defer {
		bell.destroy()
	}
	io_lim := make_io_limits()!
	mut ctx := bctx.background()

	// Definitive rejection rolls back quotas
	if _ := b.submit(mut ctx, &bell, SubmitOptions{
		shots:           100
		idempotency_key: 'rej-1'
		max_cost_micros: resources.finite_limit(5000)
		format:          .openqasm_3
		qasm_limits:     io_lim
	}) {
		assert false
	} else {
		assert errors.code_of(err) == err_provider_failed
		errors.destroy_error(err)
	}
	assert b.used_shots() == 0 && b.used_cost_micros() == 0 && b.tracked_jobs() == 0

	// Unknown outcome retains quotas until release_confirmed_rejected
	st.next_disp = .outcome_unknown
	if _ := b.submit(mut ctx, &bell, SubmitOptions{
		shots:           100
		idempotency_key: 'unk-1'
		max_cost_micros: resources.finite_limit(5000)
		format:          .openqasm_3
		qasm_limits:     io_lim
	}) {
		assert false
	} else {
		assert errors.code_of(err) == err_submission_outcome_unknown
		errors.destroy_error(err)
	}
	assert b.used_shots() == 100 && b.used_cost_micros() == 1000 && b.tracked_jobs() == 1

	b.release_confirmed_rejected('unk-1')!
	assert b.used_shots() == 0 && b.used_cost_micros() == 0 && b.tracked_jobs() == 0
}

fn test_canceled_context_and_corrupt_result() ! {
	mut st := MockState{}
	cfg := make_cfg(mut st, 500, 5000, 4)!
	tok := [u8(`s`), `e`, `c`]
	defer {
		unsafe { tok.free() }
	}
	mut b := new_backend(cfg, tok, 32)!
	defer {
		b.destroy()
	}
	mut bell := make_bell_circuit()!
	defer {
		bell.destroy()
	}
	io_lim := make_io_limits()!

	mut bg := bctx.background()
	mut c_ctx, mut cancel := bctx.with_cancel_bounded(mut bg, 4, 4)!
	defer {
		cancel.close()
		c_ctx.destroy()
	}
	cancel.cancel()
	if _ := b.submit(mut c_ctx, &bell, SubmitOptions{
		shots:           100
		idempotency_key: 'can-1'
		max_cost_micros: resources.finite_limit(5000)
		format:          .openqasm_3
		qasm_limits:     io_lim
	}) {
		assert false
	} else {
		assert errors.code_of(err) == err_canceled
		errors.destroy_error(err)
	}
	assert st.submit_calls == 0

	st.corrupt_crc = true
	mut jid := b.submit(mut bg, &bell, SubmitOptions{
		shots:           100
		idempotency_key: 'ok-1'
		max_cost_micros: resources.finite_limit(5000)
		format:          .openqasm_3
		qasm_limits:     io_lim
	})!
	defer {
		jid.destroy()
	}
	if _ := b.result(mut bg, &jid) {
		assert false
	} else {
		assert errors.code_of(err) == err_corrupt_result
		errors.destroy_error(err)
	}
}

fn test_reply_job_identity_binding_and_bitstring_width() ! {
	mut st := MockState{
		bad_submit_prov: true
	}
	cfg := make_cfg(mut st, 1000, 10000, 8)!
	tok := [u8(`s`), `e`, `c`]
	defer {
		unsafe { tok.free() }
	}
	mut b := new_backend(cfg, tok, 32)!
	defer {
		b.destroy()
	}
	mut bell := make_bell_circuit()!
	defer {
		bell.destroy()
	}
	io_lim := make_io_limits()!
	mut bg := bctx.background()

	// (b) Malformed accepted JobId (wrong provider / wrong idempotency key) -> .outcome_unknown retaining quotas
	if _ := b.submit(mut bg, &bell, SubmitOptions{
		shots:           100
		idempotency_key: 'bad-prov-1'
		max_cost_micros: resources.finite_limit(5000)
		format:          .openqasm_3
		qasm_limits:     io_lim
	}) {
		assert false
	} else {
		assert errors.code_of(err) == err_submission_outcome_unknown
		errors.destroy_error(err)
	}
	assert b.used_shots() == 100 && b.used_cost_micros() == 1000 && b.tracked_jobs() == 1

	st.bad_submit_prov = false
	st.bad_submit_key = true
	if _ := b.submit(mut bg, &bell, SubmitOptions{
		shots:           100
		idempotency_key: 'bad-key-1'
		max_cost_micros: resources.finite_limit(5000)
		format:          .openqasm_3
		qasm_limits:     io_lim
	}) {
		assert false
	} else {
		assert errors.code_of(err) == err_submission_outcome_unknown
		errors.destroy_error(err)
	}
	assert b.used_shots() == 200 && b.used_cost_micros() == 2000 && b.tracked_jobs() == 2

	// (a) status() returning wrong job's JobStatus rejected with 210811 without mutating last_state
	st.bad_submit_key = false
	st.bad_status_jid = true
	st.next_state = .completed
	mut jid := b.submit(mut bg, &bell, SubmitOptions{
		shots:           100
		idempotency_key: 'good-1'
		max_cost_micros: resources.finite_limit(5000)
		format:          .openqasm_3
		qasm_limits:     io_lim
	})!
	defer {
		jid.destroy()
	}
	if _ := b.status(mut bg, &jid) {
		assert false
	} else {
		assert errors.code_of(err) == err_corrupt_result
		errors.destroy_error(err)
	}
	// State must still be .queued (not mutated to .completed), so result() sees mismatched status too
	if _ := b.result(mut bg, &jid) {
		assert false
	} else {
		assert errors.code_of(err) == err_corrupt_result
		errors.destroy_error(err)
	}

	// (c) Out-of-width bitstring (bell has 2 cbits, bitstring=4 >= 2^2) rejected with 210811
	st.bad_status_jid = false
	st.out_of_width_bs = true
	if _ := b.result(mut bg, &jid) {
		assert false
	} else {
		assert errors.code_of(err) == err_corrupt_result
		errors.destroy_error(err)
	}
}

struct TickClockState {
mut:
	armed bool
	calls int
}

fn tick_mono_cb(data voidptr) u64 {
	mut st := unsafe { &TickClockState(data) }
	if !st.armed {
		return 0
	}
	st.calls++
	return u64(st.calls) * 10
}

fn test_hardening_backend_large_max_tracked_jobs_no_oom() ! {
	// BUG-11: Large valid max_tracked_jobs must not pre-allocate gigabytes upfront in new_backend,
	// and growing past initial capacity (64) must remain leak-free under -gc none.
	mut st := MockState{}
	cfg := make_cfg(mut st, 100_000, 1_000_000, max_int)!
	tok := [u8(`s`), `e`, `c`]
	defer {
		unsafe { tok.free() }
	}
	mut b := new_backend(cfg, tok, 32)!
	defer {
		b.destroy()
	}
	mut bell := make_bell_circuit()!
	defer {
		bell.destroy()
	}
	io_lim := make_io_limits()!
	mut bg := bctx.background()
	mut key_buf := [u8(`h`), `u`, `g`, `e`, `-`, `c`, `a`, `p`, `-`, `0`, `0`]
	defer {
		unsafe { key_buf.free() }
	}
	for i in 0 .. 70 {
		key_buf[9] = u8(`0` + (i / 10))
		key_buf[10] = u8(`0` + (i % 10))
		key := unsafe { tos(&key_buf[0], key_buf.len) }
		mut jid := b.submit(mut bg, &bell, SubmitOptions{
			shots:           10
			idempotency_key: key
			max_cost_micros: resources.finite_limit(5000)
			format:          .openqasm_3
			qasm_limits:     io_lim
		})!
		jid.destroy()
	}
	assert b.tracked_jobs() == 70

	// Rev L2: Fill max_tracked_jobs = 100 (hitting 64 -> 100 clamp), reject 101st,
	// and verify idempotent replay of entry 00 after growth returns the exact same JobId.
	mut st100 := MockState{}
	cfg100 := make_cfg(mut st100, 100_000, 1_000_000, 100)!
	mut b100 := new_backend(cfg100, tok, 32)!
	defer {
		b100.destroy()
	}
	mut first_jid := JobId{}
	defer {
		first_jid.destroy()
	}
	for i in 0 .. 100 {
		key_buf[9] = u8(`0` + (i / 10))
		key_buf[10] = u8(`0` + (i % 10))
		key := unsafe { tos(&key_buf[0], key_buf.len) }
		mut jid := b100.submit(mut bg, &bell, SubmitOptions{
			shots:           10
			idempotency_key: key
			max_cost_micros: resources.finite_limit(5000)
			format:          .openqasm_3
			qasm_limits:     io_lim
		})!
		if i == 0 {
			first_jid = jid.clone()!
		}
		jid.destroy()
	}
	assert b100.tracked_jobs() == 100
	if _ := b100.submit(mut bg, &bell, SubmitOptions{
		shots:           10
		idempotency_key: 'overflow-101'
		max_cost_micros: resources.finite_limit(5000)
		format:          .openqasm_3
		qasm_limits:     io_lim
	}) {
		assert false
	} else {
		assert errors.code_of(err) == err_limit_exceeded
		errors.destroy_error(err)
	}
	// Replay key 00 after growth and at max_tracked_jobs capacity -> exact same JobId, no extra submit call.
	calls_before_replay := st100.submit_calls
	mut replayed := b100.submit(mut bg, &bell, SubmitOptions{
		shots:           10
		idempotency_key: 'huge-cap-00'
		max_cost_micros: resources.finite_limit(5000)
		format:          .openqasm_3
		qasm_limits:     io_lim
	})!
	defer {
		replayed.destroy()
	}
	assert replayed.equals(&first_jid)
	assert st100.submit_calls == calls_before_replay

	// Adv M7: Context expiring after initial check and quota reservation must abort before dispatch
	// and atomically roll back both shot and cost quotas.
	mut st_dl := MockState{}
	cfg_dl := make_cfg(mut st_dl, 500, 5000, 8)!
	mut b_dl := new_backend(cfg_dl, tok, 32)!
	defer {
		b_dl.destroy()
	}
	mut tc := TickClockState{}
	mono := bctx.new_monotonic_source(tick_mono_cb, voidptr(&tc), 99)!
	mut root := bctx.background_with_clock(mono)!
	mut dl_ctx, mut dl_cancel := bctx.with_deadline_bounded(mut root, 15, 4, 4)!
	defer {
		dl_cancel.close()
		dl_ctx.destroy()
	}
	tc.armed = true
	if _ := b_dl.submit(mut dl_ctx, &bell, SubmitOptions{
		shots:           100
		idempotency_key: 'late-deadline-1'
		max_cost_micros: resources.finite_limit(5000)
		format:          .openqasm_3
		qasm_limits:     io_lim
	}) {
		assert false
	} else {
		assert errors.code_of(err) == err_deadline_exceeded
		errors.destroy_error(err)
	}
	assert st_dl.submit_calls == 0
	assert b_dl.used_shots() == 0 && b_dl.used_cost_micros() == 0 && b_dl.tracked_jobs() == 0
}
