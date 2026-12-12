// Module provider implements the V6 `quantum.provider` surface: remote quantum
// backend adapter with feature negotiation, validated HTTPS/TLS and HTTP policy
// forwarding via wire, isolated credentials via security.secrets.SecretBytes,
// context deadlines, canonical-payload idempotent submission, shot/cost quotas
// with uncertain-outcome retention, and best-effort cancellation.
// Single-owner, externally synchronized, non-reentrant.
module provider

import base.clock
import base.context as bctx
import base.errors
import base.resources
import observe
import quantum
import quantum.circuitio
import quantum.compile
import quantum.noise
import security.secrets
import wire
import wire.http

// Local stable error codes for quantum.provider (210800..210899).
pub const err_invalid_config = 210801
pub const err_uninitialized = 210802
pub const err_tls_required = 210803
pub const err_unsupported_capability = 210804
pub const err_budget_exceeded = 210805
pub const err_idempotency_conflict = 210806
pub const err_canceled = 210807
pub const err_deadline_exceeded = 210808
pub const err_job_not_found = 210809
pub const err_job_not_completed = 210810
pub const err_corrupt_result = 210811
pub const err_provider_failed = 210812
pub const err_limit_exceeded = 210813
pub const err_submission_outcome_unknown = 210814

// max_result_outcomes caps the number of distinct bitstrings accepted in a single JobResult.
pub const max_result_outcomes = 65536

// max_id_bytes caps JobId/idempotency_key string lengths.
pub const max_id_bytes = 256

// has_builtin_remote_transport reports whether provider opens network sockets directly.
// Always false: Backend validates and forwards endpoint, TLS/HTTP policy, and isolated
// credentials via ProviderCallEnv; wire-level enforcement is the adapter's responsibility.
pub fn has_builtin_remote_transport() bool {
	return false
}

// JobState classifies remote job lifecycle states. Zero value .unset fails closed.
pub enum JobState {
	unset
	queued
	running
	completed
	failed
	canceled
	timed_out
	outcome_unknown
}

// is_terminal reports whether s is a terminal job state (.completed, .failed, .canceled, .timed_out).
// .outcome_unknown is non-terminal and requires explicit reconciliation.
pub fn (s JobState) is_terminal() bool {
	return s == .completed || s == .failed || s == .canceled || s == .timed_out
}

// SubmitDisposition distinguishes accepted, definitively rejected (not executed),
// and unknown-outcome remote submissions. Zero value .unset fails closed.
pub enum SubmitDisposition {
	unset
	accepted
	rejected_not_executed
	outcome_unknown
}

// BitstringCount pairs one observed measurement bitstring with its shot count.
// Pure value type with zero heap allocations.
pub struct BitstringCount {
pub:
	bitstring u64
	count     u64
}

// CapabilitiesConfig configures a remote backend's declared gate set, bounds, and pricing.
// Zero value fails validate() closed.
pub struct CapabilitiesConfig {
pub:
	backend_name              string
	provider_name             string
	max_qubits                int
	max_shots                 int
	max_circuit_ops           int
	supports_mid_circuit_meas bool
	supports_reset            bool
	supports_qasm3            bool
	basis                     compile.BasisGateSet
	cost_per_shot_micros      u64
}

// validate verifies non-empty names, positive ceilings, and a valid BasisGateSet.
pub fn (c CapabilitiesConfig) validate() ! {
	_ = c
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// Capabilities holds owned backend feature limits for pre-submission negotiation.
// Single owner; call destroy() idempotently under -gc none.
pub struct Capabilities {
	initialized bool
mut:
	b_name      string
	p_name      string
	max_q       int
	max_s       int
	max_ops     int
	mid_meas    bool
	allow_rst   bool
	allow_q3    bool
	gate_basis  compile.BasisGateSet
	shot_micros u64
}

// new_capabilities validates cfg and clones its names into an owned Capabilities value.
pub fn new_capabilities(cfg CapabilitiesConfig) !Capabilities {
	_ = cfg
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// is_valid reports whether c is initialized and not destroyed.
pub fn (c &Capabilities) is_valid() bool {
	return c.initialized
}

// backend_name returns a borrowed view of the backend identifier.
pub fn (c &Capabilities) backend_name() string {
	return c.b_name
}

// provider_name returns a borrowed view of the provider identifier.
pub fn (c &Capabilities) provider_name() string {
	return c.p_name
}

// max_qubits returns the backend's maximum supported qubit count.
pub fn (c &Capabilities) max_qubits() int {
	return c.max_q
}

// max_shots returns the backend's maximum shots per job.
pub fn (c &Capabilities) max_shots() int {
	return c.max_s
}

// max_circuit_ops returns the backend's maximum operation count per circuit.
pub fn (c &Capabilities) max_circuit_ops() int {
	return c.max_ops
}

// supports_mid_circuit_meas reports whether the backend allows mid-circuit measurement.
pub fn (c &Capabilities) supports_mid_circuit_meas() bool {
	return c.mid_meas
}

// supports_reset reports whether the backend supports qubit reset instructions.
pub fn (c &Capabilities) supports_reset() bool {
	return c.allow_rst
}

// supports_qasm3 reports whether the backend accepts OpenQASM 3.0 payloads.
pub fn (c &Capabilities) supports_qasm3() bool {
	return c.allow_q3
}

// basis returns the native BasisGateSet declared by the backend.
pub fn (c &Capabilities) basis() compile.BasisGateSet {
	return c.gate_basis
}

// cost_per_shot_micros returns the declared pricing rate in micro-units per shot (0 = free).
pub fn (c &Capabilities) cost_per_shot_micros() u64 {
	return c.shot_micros
}

// validate checks that c is initialized and internally consistent.
pub fn (c &Capabilities) validate() ! {
	_ = c
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// supports_circuit verifies that circuit and shots satisfy all backend capabilities.
pub fn (c &Capabilities) supports_circuit(circuit &quantum.Circuit, shots int) ! {
	_ = c
	_ = circuit
	_ = shots
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// estimated_cost_micros computes checked cost_per_shot_micros * shots in micro-units.
pub fn (c &Capabilities) estimated_cost_micros(shots int) !u64 {
	_ = c
	_ = shots
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// clone creates an independent owned copy of c.
pub fn (c &Capabilities) clone() !Capabilities {
	_ = c
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy releases owned capability strings idempotently under -gc none.
pub fn (mut c Capabilities) destroy() {
	c = Capabilities{}
}

// JobId uniquely identifies a submitted job together with its provider and idempotency key.
// Single owner; call destroy() idempotently under -gc none.
pub struct JobId {
	initialized bool
mut:
	raw_id   string
	prov_id  string
	idem_key string
}

// new_job_id validates non-empty fields and clones them into an owned JobId.
pub fn new_job_id(id string, provider_id string, idempotency_key string) !JobId {
	_ = id
	_ = provider_id
	_ = idempotency_key
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// is_valid reports whether j is initialized and not destroyed.
pub fn (j &JobId) is_valid() bool {
	return j.initialized
}

// id returns a borrowed view of the provider-assigned job identifier.
pub fn (j &JobId) id() string {
	return j.raw_id
}

// provider_id returns a borrowed view of the owning provider identifier.
pub fn (j &JobId) provider_id() string {
	return j.prov_id
}

// idempotency_key returns a borrowed view of the submission idempotency key.
pub fn (j &JobId) idempotency_key() string {
	return j.idem_key
}

// equals reports whether j and other identify the same job and provider.
pub fn (j &JobId) equals(other &JobId) bool {
	return j.initialized && other.initialized && j.raw_id == other.raw_id
		&& j.prov_id == other.prov_id && j.idem_key == other.idem_key
}

// clone creates an independent owned copy of j.
pub fn (j &JobId) clone() !JobId {
	_ = j
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy releases owned identifier strings idempotently under -gc none.
pub fn (mut j JobId) destroy() {
	j = JobId{}
}

// JobStatus records the observed lifecycle state and timestamp of a remote job.
// Single owner; call destroy() idempotently under -gc none.
pub struct JobStatus {
	initialized bool
mut:
	jid      JobId
	st       JobState
	ts       clock.Timestamp
	q_pos    int
	err_code int
}

// new_job_status validates fields and constructs an owned JobStatus.
pub fn new_job_status(job_id &JobId, state JobState, updated_at clock.Timestamp, queue_position int, error_code int) !JobStatus {
	_ = job_id
	_ = state
	_ = updated_at
	_ = queue_position
	_ = error_code
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// is_valid reports whether s is initialized and not destroyed.
pub fn (s &JobStatus) is_valid() bool {
	return s.initialized && s.st != .unset
}

// state returns the JobState of s.
pub fn (s &JobStatus) state() JobState {
	return s.st
}

// is_terminal reports whether s is in a terminal state.
pub fn (s &JobStatus) is_terminal() bool {
	return s.initialized && s.st.is_terminal()
}

// updated_at returns the status civil Timestamp.
pub fn (s &JobStatus) updated_at() clock.Timestamp {
	return s.ts
}

// queue_position returns the reported queue depth position (>= 0).
pub fn (s &JobStatus) queue_position() int {
	return s.q_pos
}

// error_code returns the provider failure code (0 when none).
pub fn (s &JobStatus) error_code() int {
	return s.err_code
}

// job_id_clone returns an independent owned copy of the associated JobId.
pub fn (s &JobStatus) job_id_clone() !JobId {
	return s.jid.clone()
}

// destroy releases owned JobId storage idempotently under -gc none.
pub fn (mut s JobStatus) destroy() {
	s.jid.destroy()
	s = JobStatus{}
}

// JobResult owns verified measurement counts, payload CRC32C checksum, measured cost, and uncertainty.
// Single owner; call destroy() idempotently under -gc none.
pub struct JobResult {
	initialized bool
mut:
	jid     JobId
	b_name  string
	p_name  string
	n_shots u64
	crc32c  u32
	cost    resources.Cost
	ts      clock.Timestamp
	top_ci  noise.ConfidenceInterval
	counts  []BitstringCount
}

// new_job_result validates that sum(counts) == shots, distinct bitstrings <= max_result_outcomes,
// and constructs an owned JobResult.
pub fn new_job_result(job_id &JobId, backend_name string, provider_name string, shots u64, counts []BitstringCount, measured_cost resources.Cost, completed_at clock.Timestamp, payload_crc32c u32, confidence_level f64) !JobResult {
	_ = job_id
	_ = backend_name
	_ = provider_name
	_ = shots
	_ = counts
	_ = measured_cost
	_ = completed_at
	_ = payload_crc32c
	_ = confidence_level
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// is_valid reports whether r is initialized and not destroyed.
pub fn (r &JobResult) is_valid() bool {
	return r.initialized && r.n_shots > 0
}

// backend_name returns a borrowed view of the backend that executed the job.
pub fn (r &JobResult) backend_name() string {
	return r.b_name
}

// provider_name returns a borrowed view of the provider that executed the job.
pub fn (r &JobResult) provider_name() string {
	return r.p_name
}

// shots returns the verified total shot count.
pub fn (r &JobResult) shots() u64 {
	return r.n_shots
}

// payload_crc32c returns the CRC32C integrity checksum of the submitted OpenQASM payload.
// Not a cryptographic provenance proof.
pub fn (r &JobResult) payload_crc32c() u32 {
	return r.crc32c
}

// measured_cost returns the resources.Cost reported for the job.
pub fn (r &JobResult) measured_cost() resources.Cost {
	return r.cost
}

// completed_at returns the completion civil Timestamp.
pub fn (r &JobResult) completed_at() clock.Timestamp {
	return r.ts
}

// ci_top_outcome returns the Wilson confidence interval of the most frequent bitstring.
pub fn (r &JobResult) ci_top_outcome() noise.ConfidenceInterval {
	return r.top_ci
}

// outcome_count returns the number of distinct bitstrings in r.
pub fn (r &JobResult) outcome_count() int {
	return r.counts.len
}

// outcome_at returns the BitstringCount at 0 <= index < outcome_count().
pub fn (r &JobResult) outcome_at(index int) !BitstringCount {
	_ = r
	_ = index
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// count_of returns the shot count observed for bitstring (0 if absent).
pub fn (r &JobResult) count_of(bitstring u64) u64 {
	_ = r
	_ = bitstring
	return 0
}

// destroy releases owned result strings and counts idempotently under -gc none.
pub fn (mut r JobResult) destroy() {
	r.jid.destroy()
	r = JobResult{}
}

// SubmitOptions specifies shots, idempotency key, cost cap, and serialization format.
// Zero value fails validate() closed.
pub struct SubmitOptions {
pub:
	shots           int
	idempotency_key string
	max_cost_micros resources.Limit
	format          circuitio.FormatProfile
	qasm_limits     circuitio.IoLimits
}

// validate verifies positive shots, non-empty idempotency_key, explicit cost cap, and OpenQASM format.
pub fn (o SubmitOptions) validate() ! {
	_ = o
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// ProviderCallEnv bundles call-scoped borrowed references to the validated endpoint,
// TLS policy, HTTP limits, and isolated SecretBytes credentials forwarded to every
// BackendProviderRef callback. Adapters must not retain any pointer past callback return.
pub struct ProviderCallEnv {
pub:
	endpoint    &wire.Endpoint       = unsafe { nil }
	tls         &wire.TlsPolicy      = unsafe { nil }
	http_limits &http.HttpLimits     = unsafe { nil }
	token       &secrets.SecretBytes = unsafe { nil }
}

// ProviderSubmitReply communicates whether the remote backend accepted the job,
// definitively rejected it before execution (safe to release reserved quotas), or
// encountered an uncertain transport outcome (quotas and idempotency key retained).
// Single owner; call destroy() idempotently under -gc none.
pub struct ProviderSubmitReply {
	initialized bool
mut:
	disp     SubmitDisposition
	jid      JobId
	err_code int
}

// new_submit_reply_accepted constructs an accepted ProviderSubmitReply owning a clone of job_id.
pub fn new_submit_reply_accepted(job_id &JobId) !ProviderSubmitReply {
	_ = job_id
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// new_submit_reply_rejected constructs a definitive pre-execution rejection reply
// (Backend releases reserved shot/cost quotas atomically).
pub fn new_submit_reply_rejected(error_code int) ProviderSubmitReply {
	return ProviderSubmitReply{
		initialized: true
		disp:        .rejected_not_executed
		err_code:    error_code
	}
}

// new_submit_reply_unknown constructs an uncertain-outcome reply (Backend retains
// reserved quotas and the idempotency entry until explicitly reconciled).
pub fn new_submit_reply_unknown(error_code int) ProviderSubmitReply {
	return ProviderSubmitReply{
		initialized: true
		disp:        .outcome_unknown
		err_code:    error_code
	}
}

// is_valid reports whether r holds a constructed ProviderSubmitReply.
pub fn (r &ProviderSubmitReply) is_valid() bool {
	return r.initialized && r.disp != .unset
}

// disposition returns the SubmitDisposition of r.
pub fn (r &ProviderSubmitReply) disposition() SubmitDisposition {
	return r.disp
}

// error_code returns the provider error code for rejected/unknown replies (0 on accepted).
pub fn (r &ProviderSubmitReply) error_code() int {
	return r.err_code
}

// destroy releases owned JobId storage idempotently under -gc none.
pub fn (mut r ProviderSubmitReply) destroy() {
	r.jid.destroy()
	r = ProviderSubmitReply{}
}

// ProviderSubmitFn submits a serialized OpenQASM circuit to an external backend adapter
// using call-scoped env (endpoint, TlsPolicy, HttpLimits, and SecretBytes.expose).
pub type ProviderSubmitFn = fn (self voidptr, mut ctx bctx.Context, env ProviderCallEnv, qasm string, shots int, idempotency_key string) !ProviderSubmitReply

// ProviderStatusFn polls the current JobStatus for job_id using call-scoped env.
pub type ProviderStatusFn = fn (self voidptr, mut ctx bctx.Context, env ProviderCallEnv, job_id &JobId) !JobStatus

// ProviderCancelFn requests best-effort cancellation of job_id using call-scoped env.
pub type ProviderCancelFn = fn (self voidptr, mut ctx bctx.Context, env ProviderCallEnv, job_id &JobId) !JobStatus

// ProviderResultFn retrieves the completed JobResult for job_id using call-scoped env.
pub type ProviderResultFn = fn (self voidptr, mut ctx bctx.Context, env ProviderCallEnv, job_id &JobId) !JobResult

// BackendProviderRef is a borrowed vtable handle to a remote quantum backend transport adapter.
// Zero value fails validate() closed.
pub struct BackendProviderRef {
pub:
	self      voidptr
	name      string
	submit_fn ProviderSubmitFn = unsafe { nil }
	status_fn ProviderStatusFn = unsafe { nil }
	cancel_fn ProviderCancelFn = unsafe { nil }
	result_fn ProviderResultFn = unsafe { nil }
}

// validate checks non-empty name and all four non-nil provider callbacks.
pub fn (p BackendProviderRef) validate() ! {
	_ = p
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// BackendConfig configures HTTPS endpoint, TLS/HTTP policies, capabilities, quotas, and adapter.
// Zero value fails validate() closed.
pub struct BackendConfig {
pub:
	endpoint           string
	tls                wire.TlsPolicy
	http_limits        http.HttpLimits
	capabilities       CapabilitiesConfig
	shot_budget        resources.Limit
	cost_budget_micros resources.Limit
	max_tracked_jobs   int
	clock_ref          observe.ClockRef
	provider           BackendProviderRef
}

// validate enforces HTTPS endpoint, verified TLS, valid HTTP limits, capabilities, budgets, and vtable.
pub fn (cfg BackendConfig) validate() ! {
	_ = cfg
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

struct TrackedJob {
mut:
	idempotency_key string
	format          circuitio.FormatProfile
	qasm_payload    string
	payload_crc32c  u32
	shots           int
	reserved_cost   u64
	job_id          JobId
	last_state      JobState
}

// Backend manages authenticated, quota-bounded, idempotent job submission to a remote provider.
// Single-owner, externally synchronized, non-reentrant. Credentials are isolated inside
// security.secrets.SecretBytes and zeroized on destroy(). Call destroy() idempotently under -gc none.
pub struct Backend {
	initialized bool
mut:
	ep              wire.Endpoint
	tls_trust_store string
	tls_pol         wire.TlsPolicy
	http_lim        http.HttpLimits
	caps            Capabilities
	shot_quota      resources.Quota
	cost_quota      resources.Quota
	max_jobs        int
	clk             observe.ClockRef
	prov_name       string
	prov            BackendProviderRef
	token           secrets.SecretBytes
	jobs            []TrackedJob
}

// new_backend validates cfg, clones retained policy strings, isolates api_token in SecretBytes,
// and initializes shot/cost quotas.
pub fn new_backend(cfg BackendConfig, api_token []u8, max_token_bytes int) !Backend {
	_ = cfg
	_ = api_token
	_ = max_token_bytes
	return errors.new_literal(err_invalid_config, .unsupported, 'not implemented')
}

// is_valid reports whether b is initialized and not destroyed.
pub fn (b &Backend) is_valid() bool {
	return b.initialized
}

// str always returns a redacted representation so isolated credentials are never exposed.
pub fn (b Backend) str() string {
	return 'quantum.provider.Backend{[CREDENTIALS REDACTED]}'
}

// tracked_jobs returns the number of tracked jobs (including uncertain-outcome entries) in b.
pub fn (b &Backend) tracked_jobs() int {
	return b.jobs.len
}

// used_shots returns total reserved/consumed shots accounted by b.
pub fn (b &Backend) used_shots() u64 {
	return if b.initialized { b.shot_quota.used() } else { u64(0) }
}

// used_cost_micros returns total reserved/consumed estimated cost in micro-units accounted by b.
pub fn (b &Backend) used_cost_micros() u64 {
	return if b.initialized { b.cost_quota.used() } else { u64(0) }
}

// remaining_shots returns the remaining shot quota (none if unlimited).
pub fn (b &Backend) remaining_shots() ?u64 {
	return if b.initialized { b.shot_quota.remaining() } else { none }
}

// remaining_cost_micros returns the remaining cost quota in micro-units (none if unlimited).
pub fn (b &Backend) remaining_cost_micros() ?u64 {
	return if b.initialized { b.cost_quota.remaining() } else { none }
}

// submit validates context, canonical replay idempotency (checked before quota/table limits),
// capabilities, and shot/cost quotas, then dispatches via BackendProviderRef with ProviderCallEnv.
// Releases quotas only on explicit .rejected_not_executed; retains quotas and key on
// .outcome_unknown or transport error to avoid undercounting billable remote jobs.
pub fn (mut b Backend) submit(mut ctx bctx.Context, compiled &quantum.Circuit, opts SubmitOptions) !JobId {
	_ = b
	_ = ctx
	_ = compiled
	_ = opts
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// release_confirmed_rejected explicitly releases reserved quotas and clears an .outcome_unknown
// entry after out-of-band confirmation that the remote provider did not accept the submission.
pub fn (mut b Backend) release_confirmed_rejected(idempotency_key string) ! {
	_ = b
	_ = idempotency_key
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// forget_terminal removes a job already in a terminal state from the tracking table to free
// capacity under max_tracked_jobs (historical quota accounting is preserved).
pub fn (mut b Backend) forget_terminal(id &JobId) ! {
	_ = b
	_ = id
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// status checks context and queries authoritative JobStatus of id via ProviderCallEnv;
// terminal states are sticky and never regress.
pub fn (mut b Backend) status(mut ctx bctx.Context, id &JobId) !JobStatus {
	_ = b
	_ = ctx
	_ = id
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// cancel checks authoritative status first, returns immediately if already terminal,
// otherwise requests best-effort cancellation via ProviderCallEnv without regressing terminal states.
pub fn (mut b Backend) cancel(mut ctx bctx.Context, id &JobId) !JobStatus {
	_ = b
	_ = ctx
	_ = id
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// result checks context, polls status if not yet observed terminal, requires .completed,
// and retrieves + verifies JobResult (job/backend/provider identity, shot sum, payload_crc32c).
pub fn (mut b Backend) result(mut ctx bctx.Context, id &JobId) !JobResult {
	_ = b
	_ = ctx
	_ = id
	return errors.new_literal(err_uninitialized, .unsupported, 'not implemented')
}

// destroy zeroizes credentials and releases all owned resources idempotently under -gc none.
pub fn (mut b Backend) destroy() {
	b.token.destroy()
	b.ep.destroy()
	b.caps.destroy()
	b = Backend{}
}
