# Module `quantum.provider`

- **V6 Surface:** `quantum.provider` (P2)
- **Import:** `import quantum.provider`
- **Layer:** 3
- **Allowed runtime imports:** `quantum`, `quantum.circuitio`, `quantum.compile`, `quantum.noise`, `base.clock`, `base.context`, `base.errors`, `base.resources`, `kernels.bits`, `observe`, `security.secrets`, `wire`, `wire.http`
- **Error code range:** `210800..210899`

## Responsibility

Remote quantum hardware and cloud-simulator adapter: explicit backend
`Capabilities` and feature negotiation, validated HTTPS/TLS and HTTP policy
forwarding (`ProviderCallEnv`), isolated API credentials via
`security.secrets.SecretBytes`, `base.context` cancellation and monotonic
deadlines, canonical-payload idempotent job submission (`JobId`),
`base.resources.Quota` shot and cost accounting with uncertain-outcome
reservation retention, terminal-state-preserving `JobStatus` / best-effort
`cancel`, and checksum-verified `JobResult` with uncertainty bounds.
Single-owner, externally synchronized, non-reentrant.

## Stable Error Codes

| Constant | Code | Category | Meaning |
| --- | --- | --- | --- |
| `err_invalid_config` | `210801` | `invalid_input` | Invalid `Capabilities`, `BackendConfig`, `SubmitOptions`, `BackendProviderRef`, or empty token |
| `err_uninitialized` | `210802` | `invalid_input` | Operation on zero-valued or destroyed `Backend`, `Capabilities`, `JobId`, `ProviderSubmitReply`, `JobStatus`, or `JobResult` |
| `err_tls_required` | `210803` | `conflict` | Non-HTTPS endpoint or insecure `wire.TlsPolicy` rejected fail-closed |
| `err_unsupported_capability` | `210804` | `unsupported` | Circuit qubit count, op count, gate set, shots, reset, or mid-circuit measure unsupported by backend |
| `err_budget_exceeded` | `210805` | `limit_exceeded` | Shot quota, cost quota, or per-job `max_cost_micros` exceeded |
| `err_idempotency_conflict` | `210806` | `conflict` | Same `idempotency_key` reused with a different canonical QASM payload, format, or shot count |
| `err_canceled` | `210807` | `canceled` | `bctx.Context` canceled before provider invocation |
| `err_deadline_exceeded` | `210808` | `timeout` | `bctx.Context` deadline exceeded before provider invocation |
| `err_job_not_found` | `210809` | `not_found` | Unknown `JobId` or job belongs to a different backend/provider |
| `err_job_not_completed` | `210810` | `conflict` | `result()` called while authoritative job status is not `.completed` |
| `err_corrupt_result` | `210811` | `corrupt` | Provider returned count sum disagreeing with submitted shots, mismatched identity, or mismatched `payload_crc32c` |
| `err_provider_failed` | `210812` | `unavailable` | Underlying `BackendProviderRef` definitively rejected the submission (`.rejected_not_executed`) or status/cancel/result failed |
| `err_limit_exceeded` | `210813` | `limit_exceeded` | Tracked job table reached `max_tracked_jobs` (free completed entries via `forget_terminal`) |
| `err_submission_outcome_unknown` | `210814` | `unavailable` | Remote submission outcome is uncertain (`.outcome_unknown` or transport error); quotas and idempotency entry are retained until reconciled |

## Public Types & Functions

- Constants: `max_result_outcomes = 65536`, `max_id_bytes = 256`.
- `pub fn has_builtin_remote_transport() bool` (always `false`)
- Enums (`.unset` first): `JobState` (`.queued`, `.running`, `.completed`, `.failed`, `.canceled`, `.timed_out`, `.outcome_unknown`, `is_terminal() bool`), `SubmitDisposition` (`.accepted`, `.rejected_not_executed`, `.outcome_unknown`).
- `BitstringCount` (`bitstring u64`, `count u64`).
- `CapabilitiesConfig` (`backend_name`, `provider_name`, `max_qubits`, `max_shots`, `max_circuit_ops`, `supports_mid_circuit_meas`, `supports_reset`, `supports_qasm3`, `basis`, `cost_per_shot_micros`, `validate() !`), `Capabilities` (`new_capabilities`, `is_valid`, `backend_name`, `provider_name`, `max_qubits`, `max_shots`, `max_circuit_ops`, `supports_mid_circuit_meas`, `supports_reset`, `supports_qasm3`, `basis`, `cost_per_shot_micros`, `validate`, `supports_circuit`, `estimated_cost_micros`, `clone`, `destroy`).
- `JobId` (`new_job_id`, `is_valid`, `id`, `provider_id`, `idempotency_key`, `equals`, `clone`, `destroy`).
- `JobStatus` (`new_job_status`, `is_valid`, `job_id_clone`, `state`, `is_terminal`, `updated_at`, `queue_position`, `error_code`, `destroy`).
- `JobResult` (`new_job_result`, `is_valid`, `backend_name`, `provider_name`, `shots`, `payload_crc32c`, `measured_cost`, `completed_at`, `ci_top_outcome`, `outcome_count`, `outcome_at`, `count_of`, `destroy`).
- `SubmitOptions` (`shots`, `idempotency_key`, `max_cost_micros`, `format`, `qasm_limits`, `validate() !`).
- `ProviderCallEnv` (`endpoint`, `tls`, `http_limits`, `token`), `ProviderSubmitReply` (`new_submit_reply_accepted`, `new_submit_reply_rejected`, `new_submit_reply_unknown`, `is_valid`, `disposition`, `error_code`, `destroy`).
- `ProviderSubmitFn`, `ProviderStatusFn`, `ProviderCancelFn`, `ProviderResultFn`, `BackendProviderRef` (`validate() !`).
- `BackendConfig` (`endpoint`, `tls`, `http_limits`, `capabilities`, `shot_budget`, `cost_budget_micros`, `max_tracked_jobs`, `clock_ref`, `provider`, `validate() !`).
- `Backend` (`new_backend`, `is_valid`, `str` (redacted), `submit`, `release_confirmed_rejected`, `forget_terminal`, `status`, `cancel`, `result`, `used_shots`, `used_cost_micros`, `remaining_shots`, `remaining_cost_micros`, `tracked_jobs`, `destroy`).

## Invariants & Boundaries

- **Policy validation & forwarding (honest transport boundary):** `Backend`
  validates `https` endpoints via `wire.parse_endpoint`, strict `wire.TlsPolicy`
  (`mode == .verify_strict && verify_hostname == true`), and `http.HttpLimits`,
  clones retained policy strings, and forwards all four policies plus
  `&secrets.SecretBytes` to every adapter callback via `ProviderCallEnv`.
  Wire-level TLS/HTTP enforcement is the adapter's responsibility
  (`has_builtin_remote_transport() == false`).
- **Credential isolation:** `api_token` is cloned into
  `security.secrets.SecretBytes`, accessible to callbacks strictly via
  call-scoped `SecretBytes.expose`, and zeroized on `destroy()`. `Backend.str()`,
  errors, `JobStatus`, and `JobResult` never expose raw token bytes.
- **Canonical idempotency:** exact replays compare `(idempotency_key, format,
  shots, payload_crc32c, canonical QASM bytes)` **before** checking remaining
  quotas or `max_tracked_jobs`. Exact replays return the existing `JobId` with 0
  additional quota charge; mismatched payloads fail closed with
  `err_idempotency_conflict`.
- **Uncertain-outcome quota safety:** quotas and tracking slots are reserved
  before dispatch (zero-priced jobs skip zero-amount cost quota acquisition).
  Definitive `.rejected_not_executed` replies roll back reserved quotas
  atomically; `.outcome_unknown` or callback errors **retain** reservations and
  the key until reconciled via `release_confirmed_rejected`. Terminal jobs can
  be evicted from the tracking table via `forget_terminal`.
- **Authoritative state & best-effort cancel:** `result()` and `cancel()` poll
  `status_fn` when the cached state is non-terminal; terminal states are sticky
  across all calls and never regress. `result()` validates returned job/backend/
  provider identity, exact shot sum, and `payload_crc32c`.
- **Single-owner, externally synchronized, non-reentrant.** Call `destroy()`
  idempotently under `-gc none`.
