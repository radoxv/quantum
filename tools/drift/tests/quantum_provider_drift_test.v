module main

import base.clock
import base.context as bctx
import base.errors
import base.resources
import drift_v
import kernels.bits
import observe
import quantum
import quantum.circuitio
import quantum.compile
import quantum.provider
import wire
import wire.http
import x.json2

struct DriftProviderState {
mut:
	submit_calls      int
	status_calls      int
	cancel_calls      int
	result_calls      int
	token_len         int
	token_exact_match bool
	saw_strict        bool
	last_crc32c       u32
	next_disp         provider.SubmitDisposition = .accepted
	next_state        provider.JobState          = .completed
	corrupt_crc       bool
	tmp_jid           provider.JobId
}

fn drift_token_probe(raw []u8, user_data voidptr) ! {
	mut st := unsafe { &DriftProviderState(user_data) }
	st.token_len = raw.len
	expected := 'tok-super-secret-999'
	mut eq := raw.len == expected.len
	if eq {
		for i in 0 .. raw.len {
			if raw[i] != expected[i] {
				eq = false
				break
			}
		}
	}
	st.token_exact_match = eq
}

fn drift_crc32c(s string) u32 {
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

fn drift_submit(self voidptr, mut ctx bctx.Context, env provider.ProviderCallEnv, qasm string, shots int, idem_key string) !provider.ProviderSubmitReply {
	_ = ctx
	_ = shots
	mut st := unsafe { &DriftProviderState(self) }
	st.submit_calls++
	if env.token != unsafe { nil } {
		env.token.expose(drift_token_probe, voidptr(st))!
	}
	mut http_ok := false
	if env.http_limits != unsafe { nil } {
		if _ := env.http_limits.validate() {
			http_ok = true
		} else {
			errors.destroy_error(err)
		}
	}
	st.saw_strict = env.tls != unsafe { nil } && env.tls.mode == .verify_strict
		&& env.tls.verify_hostname && env.endpoint != unsafe { nil }
		&& env.endpoint.scheme == 'https' && env.endpoint.host != '' && http_ok
	st.last_crc32c = drift_crc32c(qasm)
	match st.next_disp {
		.accepted {
			id_str := 'drift-job-${st.submit_calls}'
			st.tmp_jid = provider.new_job_id(id_str, 'drift-cloud', idem_key) or {
				unsafe { id_str.free() }
				return err
			}
			unsafe { id_str.free() }
			reply := provider.new_submit_reply_accepted(&st.tmp_jid) or {
				st.tmp_jid.destroy()
				return err
			}
			st.tmp_jid.destroy()
			return reply
		}
		.rejected_not_executed {
			return provider.new_submit_reply_rejected(400)
		}
		.outcome_unknown {
			return provider.new_submit_reply_unknown(504)
		}
		else {
			return provider.new_submit_reply_unknown(500)
		}
	}
}

fn drift_status(self voidptr, mut ctx bctx.Context, env provider.ProviderCallEnv, id &provider.JobId) !provider.JobStatus {
	_ = ctx
	_ = env
	mut st := unsafe { &DriftProviderState(self) }
	st.status_calls++
	ts := clock.parse('2026-12-12T00:00:00Z')!
	return provider.new_job_status(id, st.next_state, ts, 0, 0)
}

fn drift_cancel(self voidptr, mut ctx bctx.Context, env provider.ProviderCallEnv, id &provider.JobId) !provider.JobStatus {
	_ = ctx
	_ = env
	mut st := unsafe { &DriftProviderState(self) }
	st.cancel_calls++
	ts := clock.parse('2026-12-12T00:00:00Z')!
	return provider.new_job_status(id, .canceled, ts, 0, 0)
}

fn drift_result(self voidptr, mut ctx bctx.Context, env provider.ProviderCallEnv, id &provider.JobId) !provider.JobResult {
	_ = ctx
	_ = env
	mut st := unsafe { &DriftProviderState(self) }
	st.result_calls++
	ts := clock.parse('2026-12-12T00:00:00Z')!
	counts := [
		provider.BitstringCount{
			bitstring: 0
			count:     60
		},
		provider.BitstringCount{
			bitstring: 3
			count:     40
		},
	]
	defer {
		unsafe { counts.free() }
	}
	crc := if st.corrupt_crc { st.last_crc32c ^ u32(0xff) } else { st.last_crc32c }
	return provider.new_job_result(id, 'drift-qpu', 'drift-cloud', 100, counts, resources.measured_cost(1000),
		ts, crc, 0.95)
}

fn make_drift_cfg(mut st DriftProviderState, shot_budget u64, cost_budget u64) !provider.BackendConfig {
	clk := observe.system_clock_ref(.system_utc)!
	return provider.BackendConfig{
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
			backend_name:              'drift-qpu'
			provider_name:             'drift-cloud'
			max_qubits:                2
			max_shots:                 1000
			max_circuit_ops:           32
			supports_mid_circuit_meas: false
			supports_reset:            false
			supports_qasm3:            true
			basis:                     compile.preset_basis_clifford_t()
			cost_per_shot_micros:      10
		}
		shot_budget:        resources.finite_limit(shot_budget)
		cost_budget_micros: resources.finite_limit(cost_budget)
		max_tracked_jobs:   8
		clock_ref:          clk
		provider:           provider.BackendProviderRef{
			self:      voidptr(&st)
			name:      'drift-cloud'
			submit_fn: drift_submit
			status_fn: drift_status
			cancel_fn: drift_cancel
			result_fn: drift_result
		}
	}
}

fn make_drift_bell() !quantum.Circuit {
	lim := quantum.preset_circuit_limits(4, 32)!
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

fn make_drift_io_limits() !circuitio.IoLimits {
	lim := quantum.preset_circuit_limits(4, 32)!
	return circuitio.IoLimits{
		max_input_bytes:  4096
		max_output_bytes: 4096
		max_lines:        256
		max_diagnostics:  16
		circuit_limits:   lim
	}
}

fn run_provider_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut status := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut bool_out := false
	mut bool_sec := false
	float_out := f64(0.0)
	text_out := ''
	observed_writes := []string{}

	match op {
		'provider_plaintext_rejected' {
			uri := ctx.when_str(case_id, 'text_arg')!
			mut st := DriftProviderState{}
			base_cfg := make_drift_cfg(mut st, 500, 5000)!
			http_cfg := provider.BackendConfig{
				...base_cfg
				endpoint: uri
			}
			plain_cfg := provider.BackendConfig{
				...base_cfg
				tls: wire.TlsPolicy{
					mode: .disabled_plaintext_only
				}
			}
			mut plain_rejected := false
			if _ := plain_cfg.validate() {
				plain_rejected = false
			} else {
				plain_rejected = errors.code_of(err) == provider.err_tls_required
				errors.destroy_error(err)
			}
			if _ := http_cfg.validate() {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			bool_out = plain_rejected
		}
		'provider_secret_and_env_forwarded' {
			tok_str := ctx.when_str(case_id, 'text_arg')!
			mut st := DriftProviderState{}
			cfg := make_drift_cfg(mut st, 500, 5000)!
			mut tok := []u8{len: tok_str.len}
			defer {
				unsafe { tok.free() }
			}
			for i in 0 .. tok_str.len {
				tok[i] = tok_str[i]
			}
			mut b := provider.new_backend(cfg, tok, 64)!
			defer {
				b.destroy()
			}
			redacted := b.str()
			defer {
				unsafe { redacted.free() }
			}
			mut bell := make_drift_bell()!
			defer {
				bell.destroy()
			}
			io_lim := make_drift_io_limits()!
			mut b_ctx := bctx.background()
			mut jid := b.submit(mut b_ctx, &bell, provider.SubmitOptions{
				shots:           100
				idempotency_key: 'sec-1'
				max_cost_micros: resources.finite_limit(5000)
				format:          .openqasm_3
				qasm_limits:     io_lim
			})!
			defer {
				jid.destroy()
			}
			int_out = i64(st.token_len)
			bool_out = !redacted.contains(tok_str) && st.saw_strict && st.token_exact_match
			bool_sec = provider.has_builtin_remote_transport()
		}
		'provider_capability_rejected' {
			mut st := DriftProviderState{}
			cfg := make_drift_cfg(mut st, 500, 5000)!
			tok := [u8(`s`), `e`, `c`]
			defer {
				unsafe { tok.free() }
			}
			mut b := provider.new_backend(cfg, tok, 32)!
			defer {
				b.destroy()
			}
			lim := quantum.preset_circuit_limits(4, 32)!
			mut big := quantum.new_circuit(3, 0, lim)!
			defer {
				big.destroy()
			}
			big.h(big.qubit(0)!)!
			io_lim := make_drift_io_limits()!
			mut b_ctx := bctx.background()
			if _ := b.submit(mut b_ctx, &big, provider.SubmitOptions{
				shots:           10
				idempotency_key: 'cap-1'
				max_cost_micros: resources.finite_limit(1000)
				format:          .openqasm_3
				qasm_limits:     io_lim
			}) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(st.submit_calls)
		}
		'provider_idempotent_resubmit' {
			shots := int(ctx.when_int(case_id, 'int_input')!)
			mut st := DriftProviderState{}
			cfg := make_drift_cfg(mut st, u64(shots), u64(shots) * 10)!
			tok := [u8(`s`), `e`, `c`]
			defer {
				unsafe { tok.free() }
			}
			mut b := provider.new_backend(cfg, tok, 32)!
			defer {
				b.destroy()
			}
			mut bell := make_drift_bell()!
			defer {
				bell.destroy()
			}
			io_lim := make_drift_io_limits()!
			mut b_ctx := bctx.background()
			opts := provider.SubmitOptions{
				shots:           shots
				idempotency_key: 'idem-drift-1'
				max_cost_micros: resources.finite_limit(u64(shots) * 10)
				format:          .openqasm_3
				qasm_limits:     io_lim
			}
			mut j1 := b.submit(mut b_ctx, &bell, opts)!
			defer {
				j1.destroy()
			}
			rem_zero := (b.remaining_shots() or { u64(999) }) == 0
			mut j2 := b.submit(mut b_ctx, &bell, opts)!
			defer {
				j2.destroy()
			}
			int_out = i64(st.submit_calls)
			int_sec = i64(b.used_shots())
			bool_out = rem_zero && j1.equals(&j2)
		}
		'provider_idempotency_conflict' {
			shots := int(ctx.when_int(case_id, 'int_input')!)
			mut st := DriftProviderState{}
			cfg := make_drift_cfg(mut st, 1000, 10000)!
			tok := [u8(`s`), `e`, `c`]
			defer {
				unsafe { tok.free() }
			}
			mut b := provider.new_backend(cfg, tok, 32)!
			defer {
				b.destroy()
			}
			mut bell := make_drift_bell()!
			defer {
				bell.destroy()
			}
			lim := quantum.preset_circuit_limits(4, 32)!
			mut other := quantum.new_circuit(1, 1, lim)!
			defer {
				other.destroy()
			}
			other.x(other.qubit(0)!)!
			other.measure(other.qubit(0)!, other.cbit(0)!)!
			io_lim := make_drift_io_limits()!
			mut b_ctx := bctx.background()
			opts := provider.SubmitOptions{
				shots:           shots
				idempotency_key: 'conflict-1'
				max_cost_micros: resources.finite_limit(5000)
				format:          .openqasm_3
				qasm_limits:     io_lim
			}
			mut j1 := b.submit(mut b_ctx, &bell, opts)!
			defer {
				j1.destroy()
			}
			if _ := b.submit(mut b_ctx, &other, opts) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'provider_budget_exceeded' {
			shots := int(ctx.when_int(case_id, 'int_input')!)
			lim_shots := u64(ctx.when_int(case_id, 'int_limit')!)
			mut st := DriftProviderState{}
			cfg := make_drift_cfg(mut st, lim_shots, 100000)!
			tok := [u8(`s`), `e`, `c`]
			defer {
				unsafe { tok.free() }
			}
			mut b := provider.new_backend(cfg, tok, 32)!
			defer {
				b.destroy()
			}
			mut bell := make_drift_bell()!
			defer {
				bell.destroy()
			}
			io_lim := make_drift_io_limits()!
			mut b_ctx := bctx.background()
			if _ := b.submit(mut b_ctx, &bell, provider.SubmitOptions{
				shots:           shots
				idempotency_key: 'budget-1'
				max_cost_micros: resources.finite_limit(50000)
				format:          .openqasm_3
				qasm_limits:     io_lim
			}) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(b.remaining_shots() or { u64(0) })
		}
		'provider_definitive_rejection_rollback' {
			shots := int(ctx.when_int(case_id, 'int_input')!)
			lim_shots := u64(ctx.when_int(case_id, 'int_limit')!)
			cost_lim := lim_shots * 10
			mut st := DriftProviderState{
				next_disp: .rejected_not_executed
			}
			cfg := make_drift_cfg(mut st, lim_shots, cost_lim)!
			tok := [u8(`s`), `e`, `c`]
			defer {
				unsafe { tok.free() }
			}
			mut b := provider.new_backend(cfg, tok, 32)!
			defer {
				b.destroy()
			}
			mut bell := make_drift_bell()!
			defer {
				bell.destroy()
			}
			io_lim := make_drift_io_limits()!
			mut b_ctx := bctx.background()
			if _ := b.submit(mut b_ctx, &bell, provider.SubmitOptions{
				shots:           shots
				idempotency_key: 'rej-drift-1'
				max_cost_micros: resources.finite_limit(cost_lim)
				format:          .openqasm_3
				qasm_limits:     io_lim
			}) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(b.remaining_shots() or { u64(0) })
			bool_out = (b.remaining_cost_micros() or { u64(0) }) == cost_lim
		}
		'provider_unknown_outcome_retains_quota' {
			shots := int(ctx.when_int(case_id, 'int_input')!)
			lim_shots := u64(ctx.when_int(case_id, 'int_limit')!)
			mut st := DriftProviderState{
				next_disp: .outcome_unknown
			}
			cfg := make_drift_cfg(mut st, lim_shots, lim_shots * 10)!
			tok := [u8(`s`), `e`, `c`]
			defer {
				unsafe { tok.free() }
			}
			mut b := provider.new_backend(cfg, tok, 32)!
			defer {
				b.destroy()
			}
			mut bell := make_drift_bell()!
			defer {
				bell.destroy()
			}
			io_lim := make_drift_io_limits()!
			mut b_ctx := bctx.background()
			if _ := b.submit(mut b_ctx, &bell, provider.SubmitOptions{
				shots:           shots
				idempotency_key: 'unk-drift-1'
				max_cost_micros: resources.finite_limit(lim_shots * 10)
				format:          .openqasm_3
				qasm_limits:     io_lim
			}) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			rem_shots_before := b.remaining_shots() or { u64(0) }
			rem_cost_before := b.remaining_cost_micros() or { u64(0) }
			retained_both := rem_shots_before == lim_shots - u64(shots)
				&& rem_cost_before == (lim_shots - u64(shots)) * 10
			int_out = i64(rem_shots_before)
			int_sec = i64(b.tracked_jobs())
			b.release_confirmed_rejected('unk-drift-1')!
			released_both := (b.remaining_shots() or { u64(0) }) == lim_shots
				&& (b.remaining_cost_micros() or { u64(0) }) == lim_shots * 10
			bool_out = retained_both && released_both
		}
		'provider_canceled_context' {
			mut st := DriftProviderState{}
			cfg := make_drift_cfg(mut st, 500, 5000)!
			tok := [u8(`s`), `e`, `c`]
			defer {
				unsafe { tok.free() }
			}
			mut b := provider.new_backend(cfg, tok, 32)!
			defer {
				b.destroy()
			}
			mut bell := make_drift_bell()!
			defer {
				bell.destroy()
			}
			io_lim := make_drift_io_limits()!
			mut bg := bctx.background()
			mut c_ctx, mut cp := bctx.with_cancel_bounded(mut bg, 4, 4)!
			defer {
				cp.close()
				c_ctx.destroy()
			}
			cp.cancel()
			if _ := b.submit(mut c_ctx, &bell, provider.SubmitOptions{
				shots:           100
				idempotency_key: 'cancel-ctx-1'
				max_cost_micros: resources.finite_limit(5000)
				format:          .openqasm_3
				qasm_limits:     io_lim
			}) {
				ok = true
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			int_out = i64(st.submit_calls)
		}
		'provider_cancel_completed_terminal' {
			mut st := DriftProviderState{
				next_state: .completed
			}
			cfg := make_drift_cfg(mut st, 500, 5000)!
			tok := [u8(`s`), `e`, `c`]
			defer {
				unsafe { tok.free() }
			}
			mut b := provider.new_backend(cfg, tok, 32)!
			defer {
				b.destroy()
			}
			mut bell := make_drift_bell()!
			defer {
				bell.destroy()
			}
			io_lim := make_drift_io_limits()!
			mut b_ctx := bctx.background()
			mut jid := b.submit(mut b_ctx, &bell, provider.SubmitOptions{
				shots:           100
				idempotency_key: 'term-cancel-1'
				max_cost_micros: resources.finite_limit(5000)
				format:          .openqasm_3
				qasm_limits:     io_lim
			})!
			defer {
				jid.destroy()
			}
			mut cst := b.cancel(mut b_ctx, &jid)!
			defer {
				cst.destroy()
			}
			status = if cst.state() == .completed { 'completed' } else { 'other' }
			int_out = i64(st.cancel_calls)
			bool_out = cst.is_terminal()
		}
		'provider_corrupt_result_rejected' {
			mut st := DriftProviderState{
				next_state:  .completed
				corrupt_crc: true
			}
			cfg := make_drift_cfg(mut st, 500, 5000)!
			tok := [u8(`s`), `e`, `c`]
			defer {
				unsafe { tok.free() }
			}
			mut b := provider.new_backend(cfg, tok, 32)!
			defer {
				b.destroy()
			}
			mut bell := make_drift_bell()!
			defer {
				bell.destroy()
			}
			io_lim := make_drift_io_limits()!
			mut b_ctx := bctx.background()
			mut jid := b.submit(mut b_ctx, &bell, provider.SubmitOptions{
				shots:           100
				idempotency_key: 'corrupt-1'
				max_cost_micros: resources.finite_limit(5000)
				format:          .openqasm_3
				qasm_limits:     io_lim
			})!
			defer {
				jid.destroy()
			}
			bad_counts := [
				provider.BitstringCount{
					bitstring: 0
					count:     60
				},
				provider.BitstringCount{
					bitstring: 3
					count:     39
				},
			]
			defer {
				unsafe { bad_counts.free() }
			}
			ts_now := clock.parse('2026-12-12T00:00:00Z')!
			mut shot_sum_rejected := false
			if mut r_bad := provider.new_job_result(&jid, 'drift-qpu', 'drift-cloud',
				100, bad_counts, resources.measured_cost(1000), ts_now, st.last_crc32c,
				0.95)
			{
				r_bad.destroy()
			} else {
				shot_sum_rejected = errors.code_of(err) == provider.err_corrupt_result
				errors.destroy_error(err)
			}
			if _ := b.result(mut b_ctx, &jid) {
				ok = true
			} else {
				ok = !shot_sum_rejected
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
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, observed_writes)
	}
}

fn test_quantum_provider_contract() ! {
	cases := [
		'plaintext-http-or-insecure-tls-rejected',
		'credentials-and-policy-forwarded-and-redacted',
		'unsupported-capability-rejected-before-transport',
		'idempotent-resubmit-reuses-job-and-quota',
		'idempotency-key-conflict-different-circuit-payload',
		'shot-budget-exceeded-fail-closed',
		'definitive-rejection-rolls-back-quotas',
		'uncertain-outcome-retains-quota-until-reconciled',
		'canceled-context-fails-before-transport',
		'best-effort-cancel-preserves-completed-state',
		'corrupt-result-shot-or-crc-mismatch-rejected',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'quantum-provider'
		test:     'tools.drift.tests.quantum_provider_drift_test#test_quantum_provider_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_provider_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
