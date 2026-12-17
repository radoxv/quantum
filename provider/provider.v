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
import kernels.bits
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

const initial_tracked_jobs_cap = 64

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

// Internal string helpers for -gc none ownership.
fn clone_str(s string) string {
	return if s == '' { '' } else { s.clone() }
}

fn free_str(s string) {
	if s != '' {
		unsafe { s.free() }
	}
}

fn crc32c_str(s string) u32 {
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

// validate verifies non-empty names, positive ceilings, and a valid BasisGateSet.
pub fn (c CapabilitiesConfig) validate() ! {
	if c.backend_name == '' || c.backend_name.len > max_id_bytes {
		return errors.new_literal(err_invalid_config, .invalid_input, 'backend_name must be 1..max_id_bytes')
	}
	if c.provider_name == '' || c.provider_name.len > max_id_bytes {
		return errors.new_literal(err_invalid_config, .invalid_input, 'provider_name must be 1..max_id_bytes')
	}
	if c.max_qubits <= 0 || c.max_shots <= 0 || c.max_circuit_ops <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_qubits, max_shots, and max_circuit_ops must be positive')
	}
	c.basis.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid basis gate set')
	}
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
	cfg.validate()!
	mut ok := false
	mut b_name := clone_str(cfg.backend_name)
	defer {
		if !ok {
			free_str(b_name)
		}
	}
	mut p_name := clone_str(cfg.provider_name)
	defer {
		if !ok {
			free_str(p_name)
		}
	}
	ok = true
	return Capabilities{
		initialized: true
		b_name:      b_name
		p_name:      p_name
		max_q:       cfg.max_qubits
		max_s:       cfg.max_shots
		max_ops:     cfg.max_circuit_ops
		mid_meas:    cfg.supports_mid_circuit_meas
		allow_rst:   cfg.supports_reset
		allow_q3:    cfg.supports_qasm3
		gate_basis:  cfg.basis
		shot_micros: cfg.cost_per_shot_micros
	}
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
	if !c.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'capabilities is uninitialized')
	}
	if c.b_name == '' || c.b_name.len > max_id_bytes || c.p_name == ''
		|| c.p_name.len > max_id_bytes || c.max_q <= 0 || c.max_s <= 0 || c.max_ops <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid capabilities state')
	}
	c.gate_basis.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid basis gate set')
	}
}

// supports_circuit verifies that circuit and shots satisfy all backend capabilities.
pub fn (c &Capabilities) supports_circuit(circuit &quantum.Circuit, shots int) ! {
	if !c.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'capabilities is uninitialized')
	}
	if circuit == unsafe { nil } || !circuit.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	circuit.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid circuit')
	}
	if shots <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'shots must be positive')
	}
	if shots > c.max_s {
		return errors.new_literal(err_unsupported_capability, .unsupported, 'shots exceed backend max_shots')
	}
	nq := circuit.num_qubits()
	nc := circuit.num_cbits()
	n_ops := circuit.op_count()
	if nq > c.max_q {
		return errors.new_literal(err_unsupported_capability, .unsupported, 'circuit qubits exceed backend max_qubits')
	}
	if n_ops > c.max_ops {
		return errors.new_literal(err_unsupported_capability, .unsupported, 'circuit ops exceed backend max_circuit_ops')
	}
	if nc > 64 {
		return errors.new_literal(err_unsupported_capability, .unsupported, 'circuit classical bits exceed 64')
	}
	mut last_unitary_or_reset := -1
	mut last_touch := []int{len: nq, init: -1}
	defer {
		unsafe { last_touch.free() }
	}
	for i in 0 .. n_ops {
		op := circuit.op_at(i) or {
			errors.destroy_error(err)
			return errors.new_literal(err_invalid_config, .invalid_input, 'failed to read circuit op')
		}
		if op.kind == .barrier {
			continue
		}
		if op.kind.is_unitary() || op.kind == .reset {
			last_unitary_or_reset = i
		}
		ar := op.kind.arity()
		if ar >= 1 && op.q0 >= 0 && op.q0 < nq {
			last_touch[op.q0] = i
		}
		if ar >= 2 && op.q1 >= 0 && op.q1 < nq {
			last_touch[op.q1] = i
		}
		if ar >= 3 && op.q2 >= 0 && op.q2 < nq {
			last_touch[op.q2] = i
		}
	}
	for i in 0 .. n_ops {
		op := circuit.op_at(i) or {
			errors.destroy_error(err)
			return errors.new_literal(err_invalid_config, .invalid_input, 'failed to read circuit op')
		}
		if !c.gate_basis.supports(op.kind) {
			return errors.new_literal(err_unsupported_capability, .unsupported, 'gate not supported by backend basis')
		}
		if op.kind == .reset && !c.allow_rst {
			return errors.new_literal(err_unsupported_capability, .unsupported, 'reset not supported by backend')
		}
		if op.kind == .measure && !c.mid_meas {
			if i < last_unitary_or_reset || (op.q0 >= 0 && op.q0 < nq && i < last_touch[op.q0]) {
				return errors.new_literal(err_unsupported_capability, .unsupported, 'mid-circuit measurement not supported by backend')
			}
		}
	}
}

// estimated_cost_micros computes checked cost_per_shot_micros * shots in micro-units.
pub fn (c &Capabilities) estimated_cost_micros(shots int) !u64 {
	if !c.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'capabilities is uninitialized')
	}
	if shots <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'shots must be positive')
	}
	s := u64(shots)
	if c.shot_micros != 0 && s > max_u64 / c.shot_micros {
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'estimated cost overflows u64')
	}
	return s * c.shot_micros
}

// clone creates an independent owned copy of c.
pub fn (c &Capabilities) clone() !Capabilities {
	c.validate()!
	mut ok := false
	mut b_name := clone_str(c.b_name)
	defer {
		if !ok {
			free_str(b_name)
		}
	}
	mut p_name := clone_str(c.p_name)
	defer {
		if !ok {
			free_str(p_name)
		}
	}
	ok = true
	return Capabilities{
		initialized: true
		b_name:      b_name
		p_name:      p_name
		max_q:       c.max_q
		max_s:       c.max_s
		max_ops:     c.max_ops
		mid_meas:    c.mid_meas
		allow_rst:   c.allow_rst
		allow_q3:    c.allow_q3
		gate_basis:  c.gate_basis
		shot_micros: c.shot_micros
	}
}

// destroy releases owned capability strings idempotently under -gc none.
pub fn (mut c Capabilities) destroy() {
	if !c.initialized {
		return
	}
	free_str(c.b_name)
	free_str(c.p_name)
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
	if id == '' || id.len > max_id_bytes || provider_id == ''
		|| provider_id.len > max_id_bytes || idempotency_key == ''
		|| idempotency_key.len > max_id_bytes {
		return errors.new_literal(err_invalid_config, .invalid_input, 'job_id fields must be 1..max_id_bytes')
	}
	mut ok := false
	mut raw_id := clone_str(id)
	defer {
		if !ok {
			free_str(raw_id)
		}
	}
	mut prov_id := clone_str(provider_id)
	defer {
		if !ok {
			free_str(prov_id)
		}
	}
	mut idem_key := clone_str(idempotency_key)
	defer {
		if !ok {
			free_str(idem_key)
		}
	}
	ok = true
	return JobId{
		initialized: true
		raw_id:      raw_id
		prov_id:     prov_id
		idem_key:    idem_key
	}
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
	if !j.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'job_id is uninitialized')
	}
	return new_job_id(j.raw_id, j.prov_id, j.idem_key)
}

// destroy releases owned identifier strings idempotently under -gc none.
pub fn (mut j JobId) destroy() {
	if !j.initialized {
		return
	}
	free_str(j.raw_id)
	free_str(j.prov_id)
	free_str(j.idem_key)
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
	if job_id == unsafe { nil } || !job_id.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'job_id must be valid')
	}
	if state == .unset || !updated_at.is_valid() || queue_position < 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid job status parameters')
	}
	jid_copy := job_id.clone()!
	return JobStatus{
		initialized: true
		jid:         jid_copy
		st:          state
		ts:          updated_at
		q_pos:       queue_position
		err_code:    error_code
	}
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
	if !s.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'job_status is uninitialized')
	}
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
	if job_id == unsafe { nil } || !job_id.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'job_id must be valid')
	}
	if backend_name == '' || backend_name.len > max_id_bytes || provider_name == ''
		|| provider_name.len > max_id_bytes {
		return errors.new_literal(err_invalid_config, .invalid_input, 'backend_name and provider_name must be 1..max_id_bytes')
	}
	if shots == 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'shots must be positive')
	}
	if !completed_at.is_valid() || !measured_cost.is_available() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'completed_at and measured_cost must be valid/available')
	}
	if !(confidence_level > 0.0 && confidence_level < 1.0) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'confidence_level must be finite in (0, 1)')
	}
	if counts.len == 0 || counts.len > max_result_outcomes {
		return errors.new_literal(err_corrupt_result, .corrupt, 'result counts length out of range')
	}
	mut seen := map[u64]bool{}
	defer {
		unsafe { seen.free() }
	}
	mut sum := u64(0)
	mut max_count := u64(0)
	for item in counts {
		if item.bitstring in seen {
			return errors.new_literal(err_corrupt_result, .corrupt, 'duplicate bitstring in result counts')
		}
		seen[item.bitstring] = true
		if item.count > max_u64 - sum {
			return errors.new_literal(err_corrupt_result, .corrupt, 'result count sum overflows u64')
		}
		sum += item.count
		if item.count > max_count {
			max_count = item.count
		}
	}
	if sum != shots {
		return errors.new_literal(err_corrupt_result, .corrupt, 'result count sum does not match shots')
	}
	top_ci := noise.proportion_ci(max_count, shots, confidence_level, .wilson) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid confidence interval parameters')
	}
	mut ok := false
	mut jid_copy := job_id.clone()!
	defer {
		if !ok {
			jid_copy.destroy()
		}
	}
	mut b_copy := clone_str(backend_name)
	defer {
		if !ok {
			free_str(b_copy)
		}
	}
	mut p_copy := clone_str(provider_name)
	defer {
		if !ok {
			free_str(p_copy)
		}
	}
	mut cloned_counts := []BitstringCount{len: counts.len}
	unsafe {
		cloned_counts.flags.set(.noslices)
	}
	for i in 0 .. counts.len {
		cloned_counts[i] = counts[i]
	}
	ok = true
	return JobResult{
		initialized: true
		jid:         jid_copy
		b_name:      b_copy
		p_name:      p_copy
		n_shots:     shots
		crc32c:      payload_crc32c
		cost:        measured_cost
		ts:          completed_at
		top_ci:      top_ci
		counts:      cloned_counts
	}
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
	if !r.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'job_result is uninitialized')
	}
	if index < 0 || index >= r.counts.len {
		return errors.new_literal(err_invalid_config, .invalid_input, 'outcome index out of bounds')
	}
	return r.counts[index]
}

// count_of returns the shot count observed for bitstring (0 if absent).
pub fn (r &JobResult) count_of(bitstring u64) u64 {
	if !r.initialized {
		return 0
	}
	for item in r.counts {
		if item.bitstring == bitstring {
			return item.count
		}
	}
	return 0
}

// destroy releases owned result strings and counts idempotently under -gc none.
pub fn (mut r JobResult) destroy() {
	if !r.initialized {
		return
	}
	r.jid.destroy()
	free_str(r.b_name)
	free_str(r.p_name)
	unsafe {
		r.counts.free()
	}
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
	if o.shots <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'shots must be positive')
	}
	if o.idempotency_key == '' || o.idempotency_key.len > max_id_bytes {
		return errors.new_literal(err_invalid_config, .invalid_input, 'idempotency_key must be 1..max_id_bytes')
	}
	o.max_cost_micros.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid max_cost_micros')
	}
	if o.format != .openqasm_2 && o.format != .openqasm_3 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'format must be openqasm_2 or openqasm_3')
	}
	o.qasm_limits.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid qasm_limits')
	}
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
	if job_id == unsafe { nil } || !job_id.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'job_id must be valid')
	}
	jid_copy := job_id.clone()!
	return ProviderSubmitReply{
		initialized: true
		disp:        .accepted
		jid:         jid_copy
		err_code:    0
	}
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
	if p.name == '' || p.name.len > max_id_bytes {
		return errors.new_literal(err_invalid_config, .invalid_input, 'provider name must be 1..max_id_bytes')
	}
	if p.submit_fn == unsafe { nil } || p.status_fn == unsafe { nil }
		|| p.cancel_fn == unsafe { nil } || p.result_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'all provider callbacks must be non-nil')
	}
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
	if cfg.tls.mode == .disabled_plaintext_only {
		return errors.new_literal(err_tls_required, .conflict, 'plaintext tls policy rejected; strict tls required')
	}
	cfg.tls.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid tls policy')
	}
	if cfg.tls.mode != .verify_strict || !cfg.tls.verify_hostname {
		return errors.new_literal(err_tls_required, .conflict, 'strict tls with hostname verification required')
	}
	schemes := ['https', 'http']
	defer {
		unsafe { (&array(&schemes)).free() }
	}
	mut ep := wire.parse_endpoint(cfg.endpoint, schemes, 2048) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid endpoint uri')
	}
	is_http := ep.scheme == 'http'
	ep.destroy()
	if is_http {
		return errors.new_literal(err_tls_required, .conflict, 'plaintext http endpoint rejected; https required')
	}
	cfg.http_limits.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid http limits')
	}
	cfg.capabilities.validate()!
	cfg.shot_budget.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid shot budget')
	}
	cfg.cost_budget_micros.validate() or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid cost budget')
	}
	if cfg.max_tracked_jobs <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'max_tracked_jobs must be positive')
	}
	if !cfg.clock_ref.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid clock_ref')
	}
	cfg.provider.validate()!
}

struct TrackedJob {
mut:
	idempotency_key string
	format          circuitio.FormatProfile
	qasm_payload    string
	payload_crc32c  u32
	shots           int
	num_cbits       int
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
	cfg.validate()!
	mut ok := false
	mut token := secrets.new_secret_bytes(api_token, max_token_bytes) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid api token')
	}
	defer {
		if !ok {
			token.destroy()
		}
	}
	schemes := ['https']
	defer {
		unsafe { (&array(&schemes)).free() }
	}
	mut ep := wire.parse_endpoint(cfg.endpoint, schemes, 2048) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid https endpoint')
	}
	defer {
		if !ok {
			ep.destroy()
		}
	}
	mut tls_trust_store := clone_str(cfg.tls.trust_store_id)
	defer {
		if !ok {
			free_str(tls_trust_store)
		}
	}
	tls_pol := wire.TlsPolicy{
		mode:                cfg.tls.mode
		min_version:         cfg.tls.min_version
		verify_hostname:     cfg.tls.verify_hostname
		require_client_cert: cfg.tls.require_client_cert
		trust_store_id:      tls_trust_store
	}
	mut caps := new_capabilities(cfg.capabilities)!
	defer {
		if !ok {
			caps.destroy()
		}
	}
	shot_quota := resources.new_quota(cfg.shot_budget) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid shot quota')
	}
	cost_quota := resources.new_quota(cfg.cost_budget_micros) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid cost quota')
	}
	mut prov_name := clone_str(cfg.provider.name)
	defer {
		if !ok {
			free_str(prov_name)
		}
	}
	init_jobs_cap := if cfg.max_tracked_jobs < initial_tracked_jobs_cap {
		cfg.max_tracked_jobs
	} else {
		initial_tracked_jobs_cap
	}
	mut jobs := []TrackedJob{cap: init_jobs_cap}
	unsafe {
		jobs.flags.set(.noslices)
	}
	ok = true
	return Backend{
		initialized:     true
		ep:              ep
		tls_trust_store: tls_trust_store
		tls_pol:         tls_pol
		http_lim:        cfg.http_limits
		caps:            caps
		shot_quota:      shot_quota
		cost_quota:      cost_quota
		max_jobs:        cfg.max_tracked_jobs
		clk:             cfg.clock_ref
		prov_name:       prov_name
		prov:            BackendProviderRef{
			self:      cfg.provider.self
			name:      prov_name
			submit_fn: cfg.provider.submit_fn
			status_fn: cfg.provider.status_fn
			cancel_fn: cfg.provider.cancel_fn
			result_fn: cfg.provider.result_fn
		}
		token:           token
		jobs:            jobs
	}
}

fn (b &Backend) call_env() ProviderCallEnv {
	return ProviderCallEnv{
		endpoint:    &b.ep
		tls:         &b.tls_pol
		http_limits: &b.http_lim
		token:       &b.token
	}
}

fn (b &Backend) check_ctx(ctx &bctx.Context) ! {
	if ctx == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'context must not be nil')
	}
	ctx.check() or {
		code := errors.code_of(err)
		errors.destroy_error(err)
		if code == bctx.err_canceled {
			return errors.new_literal(err_canceled, .canceled, 'context canceled')
		}
		if code == bctx.err_deadline_exceeded {
			return errors.new_literal(err_deadline_exceeded, .timeout, 'context deadline exceeded')
		}
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid context')
	}
}

fn (b &Backend) find_job_index(id &JobId) int {
	for i in 0 .. b.jobs.len {
		if b.jobs[i].job_id.equals(id) {
			return i
		}
	}
	return -1
}

fn (mut b Backend) append_tracked_job(job TrackedJob) {
	if b.jobs.len < b.jobs.cap {
		b.jobs << job
		return
	}
	mut new_cap := if b.jobs.cap == 0 {
		initial_tracked_jobs_cap
	} else if b.jobs.cap > b.max_jobs / 2 {
		b.max_jobs
	} else {
		b.jobs.cap * 2
	}
	if new_cap > b.max_jobs {
		new_cap = b.max_jobs
	}
	if new_cap <= b.jobs.len {
		new_cap = b.jobs.len + 1
	}
	mut next_jobs := []TrackedJob{cap: new_cap}
	unsafe {
		next_jobs.flags.set(.noslices)
	}
	for i in 0 .. b.jobs.len {
		next_jobs << b.jobs[i]
	}
	next_jobs << job
	unsafe {
		b.jobs.free()
		b.jobs = next_jobs
	}
}

fn (mut b Backend) remove_job_at(idx int) {
	free_str(b.jobs[idx].idempotency_key)
	free_str(b.jobs[idx].qasm_payload)
	b.jobs[idx].job_id.destroy()
	last := b.jobs.len - 1
	if idx != last {
		b.jobs[idx] = b.jobs[last]
	}
	b.jobs[last] = TrackedJob{}
	b.jobs.trim(last)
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
	if !b.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'backend is uninitialized')
	}
	if compiled == unsafe { nil } || !compiled.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'circuit is uninitialized')
	}
	opts.validate()!
	b.check_ctx(&ctx)!

	qasm := circuitio.to_qasm(compiled, opts.format, opts.qasm_limits)!
	defer {
		free_str(qasm)
	}
	crc := crc32c_str(qasm)

	for i in 0 .. b.jobs.len {
		if b.jobs[i].idempotency_key == opts.idempotency_key {
			if b.jobs[i].format == opts.format && b.jobs[i].shots == opts.shots
				&& b.jobs[i].payload_crc32c == crc && b.jobs[i].qasm_payload == qasm {
				if b.jobs[i].last_state == .outcome_unknown {
					return errors.new_literal(err_submission_outcome_unknown, .unavailable, 'previous submission outcome unknown')
				}
				return b.jobs[i].job_id.clone()
			}
			return errors.new_literal(err_idempotency_conflict, .conflict, 'idempotency key reused with different payload')
		}
	}

	if b.jobs.len >= b.max_jobs {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'max_tracked_jobs reached')
	}
	if opts.format == .openqasm_3 && !b.caps.supports_qasm3() {
		return errors.new_literal(err_unsupported_capability, .unsupported, 'openqasm_3 not supported by backend')
	}
	b.caps.supports_circuit(compiled, opts.shots)!

	est_cost := b.caps.estimated_cost_micros(opts.shots)!
	if opts.max_cost_micros.kind() == .finite && est_cost > opts.max_cost_micros.value() {
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'estimated cost exceeds max_cost_micros')
	}

	shot_ok := b.shot_quota.try_acquire(u64(opts.shots)) or {
		errors.destroy_error(err)
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'shot quota acquire failed')
	}
	if !shot_ok {
		return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'shot budget exceeded')
	}
	if est_cost > 0 {
		cost_ok := b.cost_quota.try_acquire(est_cost) or {
			errors.destroy_error(err)
			b.shot_quota.release(u64(opts.shots)) or { errors.destroy_error(err) }
			return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'cost quota acquire failed')
		}
		if !cost_ok {
			b.shot_quota.release(u64(opts.shots)) or { errors.destroy_error(err) }
			return errors.new_literal(err_budget_exceeded, .limit_exceeded, 'cost budget exceeded')
		}
	}

	b.check_ctx(&ctx) or {
		b.shot_quota.release(u64(opts.shots)) or { errors.destroy_error(err) }
		if est_cost > 0 {
			b.cost_quota.release(est_cost) or { errors.destroy_error(err) }
		}
		return err
	}

	mut reply := b.prov.submit_fn(b.prov.self, mut ctx, b.call_env(), qasm, opts.shots,
		opts.idempotency_key) or {
		errors.destroy_error(err)
		b.append_tracked_job(TrackedJob{
			idempotency_key: clone_str(opts.idempotency_key)
			format:          opts.format
			qasm_payload:    clone_str(qasm)
			payload_crc32c:  crc
			shots:           opts.shots
			num_cbits:       compiled.num_cbits()
			reserved_cost:   est_cost
			job_id:          JobId{}
			last_state:      .outcome_unknown
		})
		return errors.new_literal(err_submission_outcome_unknown, .unavailable, 'submission outcome unknown after provider error')
	}
	defer {
		reply.destroy()
	}

	if !reply.is_valid() || reply.disp == .outcome_unknown {
		b.append_tracked_job(TrackedJob{
			idempotency_key: clone_str(opts.idempotency_key)
			format:          opts.format
			qasm_payload:    clone_str(qasm)
			payload_crc32c:  crc
			shots:           opts.shots
			num_cbits:       compiled.num_cbits()
			reserved_cost:   est_cost
			job_id:          JobId{}
			last_state:      .outcome_unknown
		})
		return errors.new_literal(err_submission_outcome_unknown, .unavailable, 'submission outcome unknown')
	}

	if reply.disp == .rejected_not_executed {
		b.shot_quota.release(u64(opts.shots)) or { errors.destroy_error(err) }
		if est_cost > 0 {
			b.cost_quota.release(est_cost) or { errors.destroy_error(err) }
		}
		return errors.new_literal(err_provider_failed, .unavailable, 'provider rejected submission')
	}

	mut duplicate_raw_id := false
	for i in 0 .. b.jobs.len {
		if b.jobs[i].job_id.is_valid() && b.jobs[i].job_id.raw_id == reply.jid.raw_id {
			duplicate_raw_id = true
			break
		}
	}
	if !reply.jid.is_valid() || reply.jid.prov_id != b.caps.p_name
		|| reply.jid.idem_key != opts.idempotency_key || duplicate_raw_id {
		b.append_tracked_job(TrackedJob{
			idempotency_key: clone_str(opts.idempotency_key)
			format:          opts.format
			qasm_payload:    clone_str(qasm)
			payload_crc32c:  crc
			shots:           opts.shots
			num_cbits:       compiled.num_cbits()
			reserved_cost:   est_cost
			job_id:          JobId{}
			last_state:      .outcome_unknown
		})
		return errors.new_literal(err_submission_outcome_unknown, .unavailable, 'accepted reply job_id binding invalid')
	}

	mut jid_stored := reply.jid.clone()!
	mut jid_ok := false
	defer {
		if !jid_ok {
			jid_stored.destroy()
		}
	}
	mut jid_ret := jid_stored.clone()!
	jid_ok = true
	b.append_tracked_job(TrackedJob{
		idempotency_key: clone_str(opts.idempotency_key)
		format:          opts.format
		qasm_payload:    clone_str(qasm)
		payload_crc32c:  crc
		shots:           opts.shots
		num_cbits:       compiled.num_cbits()
		reserved_cost:   est_cost
		job_id:          jid_stored
		last_state:      .queued
	})
	return jid_ret
}

// release_confirmed_rejected explicitly releases reserved quotas and clears an .outcome_unknown
// entry after out-of-band confirmation that the remote provider did not accept the submission.
pub fn (mut b Backend) release_confirmed_rejected(idempotency_key string) ! {
	if !b.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'backend is uninitialized')
	}
	if idempotency_key == '' {
		return errors.new_literal(err_job_not_found, .not_found, 'unknown-outcome job not found')
	}
	for i in 0 .. b.jobs.len {
		if b.jobs[i].idempotency_key == idempotency_key
			&& b.jobs[i].last_state == .outcome_unknown {
			b.shot_quota.release(u64(b.jobs[i].shots)) or { errors.destroy_error(err) }
			if b.jobs[i].reserved_cost > 0 {
				b.cost_quota.release(b.jobs[i].reserved_cost) or { errors.destroy_error(err) }
			}
			b.remove_job_at(i)
			return
		}
	}
	return errors.new_literal(err_job_not_found, .not_found, 'unknown-outcome job not found')
}

// forget_terminal removes a job already in a terminal state from the tracking table to free
// capacity under max_tracked_jobs (historical quota accounting is preserved).
pub fn (mut b Backend) forget_terminal(id &JobId) ! {
	if !b.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'backend is uninitialized')
	}
	if id == unsafe { nil } || !id.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'job_id is uninitialized')
	}
	idx := b.find_job_index(id)
	if idx < 0 {
		return errors.new_literal(err_job_not_found, .not_found, 'job not found')
	}
	if !b.jobs[idx].last_state.is_terminal() {
		return errors.new_literal(err_job_not_completed, .conflict, 'job is not in a terminal state')
	}
	b.remove_job_at(idx)
}

// status checks context and queries authoritative JobStatus of id via ProviderCallEnv;
// terminal states are sticky and never regress.
pub fn (mut b Backend) status(mut ctx bctx.Context, id &JobId) !JobStatus {
	if !b.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'backend is uninitialized')
	}
	if id == unsafe { nil } || !id.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'job_id is uninitialized')
	}
	b.check_ctx(&ctx)!
	idx := b.find_job_index(id)
	if idx < 0 {
		return errors.new_literal(err_job_not_found, .not_found, 'job not found')
	}
	mut st := b.prov.status_fn(b.prov.self, mut ctx, b.call_env(), id) or {
		errors.destroy_error(err)
		return errors.new_literal(err_provider_failed, .unavailable, 'provider status failed')
	}
	if !st.is_valid() {
		st.destroy()
		return errors.new_literal(err_provider_failed, .unavailable, 'provider returned invalid status')
	}
	if !st.jid.equals(id) {
		st.destroy()
		return errors.new_literal(err_corrupt_result, .corrupt, 'provider status job_id mismatch')
	}
	if b.jobs[idx].last_state.is_terminal() {
		if st.state() != b.jobs[idx].last_state {
			sticky := new_job_status(id, b.jobs[idx].last_state, st.updated_at(), 0, st.error_code())!
			st.destroy()
			return sticky
		}
		return st
	}
	if st.state() != .unset && st.state() != .outcome_unknown {
		b.jobs[idx].last_state = st.state()
	}
	return st
}

// cancel checks authoritative status first, returns immediately if already terminal,
// otherwise requests best-effort cancellation via ProviderCallEnv without regressing terminal states.
pub fn (mut b Backend) cancel(mut ctx bctx.Context, id &JobId) !JobStatus {
	if !b.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'backend is uninitialized')
	}
	if id == unsafe { nil } || !id.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'job_id is uninitialized')
	}
	b.check_ctx(&ctx)!
	idx := b.find_job_index(id)
	if idx < 0 {
		return errors.new_literal(err_job_not_found, .not_found, 'job not found')
	}
	if !b.jobs[idx].last_state.is_terminal() {
		mut polled := b.prov.status_fn(b.prov.self, mut ctx, b.call_env(), id) or {
			errors.destroy_error(err)
			return errors.new_literal(err_provider_failed, .unavailable, 'provider status failed')
		}
		if !polled.is_valid() {
			polled.destroy()
			return errors.new_literal(err_provider_failed, .unavailable, 'provider returned invalid status')
		}
		if !polled.jid.equals(id) {
			polled.destroy()
			return errors.new_literal(err_corrupt_result, .corrupt, 'provider status job_id mismatch')
		}
		if polled.state().is_terminal() {
			b.jobs[idx].last_state = polled.state()
			return polled
		}
		if polled.state() != .unset && polled.state() != .outcome_unknown {
			b.jobs[idx].last_state = polled.state()
		}
		polled.destroy()
	} else {
		return b.status(mut ctx, id)
	}

	mut canceled_st := b.prov.cancel_fn(b.prov.self, mut ctx, b.call_env(), id) or {
		errors.destroy_error(err)
		return errors.new_literal(err_provider_failed, .unavailable, 'provider cancel failed')
	}
	if !canceled_st.is_valid() {
		canceled_st.destroy()
		return errors.new_literal(err_provider_failed, .unavailable, 'provider returned invalid cancel status')
	}
	if !canceled_st.jid.equals(id) {
		canceled_st.destroy()
		return errors.new_literal(err_corrupt_result, .corrupt, 'provider cancel status job_id mismatch')
	}
	if b.jobs[idx].last_state.is_terminal() && canceled_st.state() != b.jobs[idx].last_state {
		sticky := new_job_status(id, b.jobs[idx].last_state, canceled_st.updated_at(), 0,
			canceled_st.error_code())!
		canceled_st.destroy()
		return sticky
	}
	if canceled_st.state() != .unset && canceled_st.state() != .outcome_unknown {
		b.jobs[idx].last_state = canceled_st.state()
	}
	return canceled_st
}

// result checks context, polls status if not yet observed terminal, requires .completed,
// and retrieves + verifies JobResult (job/backend/provider identity, shot sum, payload_crc32c).
pub fn (mut b Backend) result(mut ctx bctx.Context, id &JobId) !JobResult {
	if !b.initialized {
		return errors.new_literal(err_uninitialized, .invalid_input, 'backend is uninitialized')
	}
	if id == unsafe { nil } || !id.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'job_id is uninitialized')
	}
	b.check_ctx(&ctx)!
	idx := b.find_job_index(id)
	if idx < 0 {
		return errors.new_literal(err_job_not_found, .not_found, 'job not found')
	}
	if !b.jobs[idx].last_state.is_terminal() {
		mut st := b.prov.status_fn(b.prov.self, mut ctx, b.call_env(), id) or {
			errors.destroy_error(err)
			return errors.new_literal(err_provider_failed, .unavailable, 'provider status failed')
		}
		if !st.is_valid() {
			st.destroy()
			return errors.new_literal(err_provider_failed, .unavailable, 'provider returned invalid status')
		}
		if !st.jid.equals(id) {
			st.destroy()
			return errors.new_literal(err_corrupt_result, .corrupt, 'provider status job_id mismatch')
		}
		if st.state() != .unset && st.state() != .outcome_unknown {
			b.jobs[idx].last_state = st.state()
		}
		st.destroy()
	}
	if b.jobs[idx].last_state != .completed {
		return errors.new_literal(err_job_not_completed, .conflict, 'job is not completed')
	}
	mut res := b.prov.result_fn(b.prov.self, mut ctx, b.call_env(), id) or {
		errors.destroy_error(err)
		return errors.new_literal(err_provider_failed, .unavailable, 'provider result failed')
	}
	if !res.is_valid() || !res.jid.equals(id) || res.b_name != b.caps.b_name
		|| res.p_name != b.caps.p_name || res.n_shots != u64(b.jobs[idx].shots)
		|| res.crc32c != b.jobs[idx].payload_crc32c {
		res.destroy()
		return errors.new_literal(err_corrupt_result, .corrupt, 'result validation failed')
	}
	num_cbits := b.jobs[idx].num_cbits
	if num_cbits < 64 {
		for bc in res.counts {
			if num_cbits < 0 || (bc.bitstring >> u64(num_cbits)) != 0 {
				res.destroy()
				return errors.new_literal(err_corrupt_result, .corrupt, 'result bitstring exceeds circuit num_cbits')
			}
		}
	}
	return res
}

// destroy zeroizes credentials and releases all owned resources idempotently under -gc none.
pub fn (mut b Backend) destroy() {
	if !b.initialized {
		return
	}
	for i in 0 .. b.jobs.len {
		free_str(b.jobs[i].idempotency_key)
		free_str(b.jobs[i].qasm_payload)
		b.jobs[i].job_id.destroy()
	}
	unsafe {
		b.jobs.free()
	}
	free_str(b.tls_trust_store)
	free_str(b.prov_name)
	b.token.destroy()
	b.ep.destroy()
	b.caps.destroy()
	b = Backend{}
}
