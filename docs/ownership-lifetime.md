# Ownership, Lifetime (`-gc none`) & Error Atomicity — `radoxv/quantum`

`radoxv/quantum` compiles and runs under both default Boehm GC and `-gc none`,
and is designed and gated for **0 leaks** under Linux GCC ASan/LSan/UBSan
(`make lsan` and `make ext-probe`) and **0 diagnostics** under `vlint`
(`make lint`).

## 1. Ownership & Teardown Rules

- **Single owner & idempotent `destroy()`:** every heap-owning type releases
  owned slices, strings, bitsets, mutexes, quotas, secret buffers, and nested
  containers in reverse order, zeroes pointers/lengths, and sets
  `initialized = false`. Calling `destroy()` repeatedly or on a zero value is a
  safe no-op.
- **Borrowed inputs & deep-cloned retained state:** constructors and mutators
  borrow caller strings, slices, circuits, and configs for the call duration
  and deep-clone any retained fields with rollback guards
  (`mut ok := false; defer { if !ok { ... } }`) so rejected calls leak 0 bytes.
- **Borrowed external vtables (`*Ref`):** `observe.ClockRef`,
  `qec.DecoderProviderRef`, and `provider.BackendProviderRef` do **not** own
  their `self voidptr`. Callers must keep backing objects alive until all
  `Decoder` / `Backend` instances referencing them are destroyed.
- **Encapsulated owned children:** `ParseResult` (`circ`) and `CompileResult`
  (`circ`, `init_layout`, `fin_layout`) keep owned child structs private and
  expose `clone_*()` and invalidating `take_circuit()` so callers cannot
  shallow-copy a child and trigger double-`destroy()`.
- **Non-transfer `Syndrome` borrowing:** `qec.Decoder.evaluate` borrows its
  `[]stabilizer.Syndrome` slice read-only for the call duration and never
  retains or destroys any element. `Syndrome.copy_bits_into` overwrites every
  word in an equal-universe caller `BitSet` atomically without aliasing raw
  word pointers.
- **Provider call environment & return ownership:** `Backend` validates
  endpoint, `TlsPolicy`, `HttpLimits`, and isolated `SecretBytes` credentials,
  cloning retained policy strings (`tls_trust_store`, `prov_name`) and
  forwarding call-scoped borrowed pointers via `ProviderCallEnv` (adapters must
  never retain any `ProviderCallEnv` pointer past callback return).
  `BackendProviderRef` callbacks construct owned replies exclusively via public
  constructors (`provider.new_job_id`, `provider.new_submit_reply_accepted`,
  `provider.new_submit_reply_rejected`, `provider.new_submit_reply_unknown`,
  `provider.new_job_status`, `provider.new_job_result`).
- **Concurrency contract:** `Backend` is single-owner, externally synchronized,
  and non-reentrant (including getters and `destroy()`).
- **Credential isolation (`SecretBytes`):** `provider.Backend` stores API
  credentials exclusively inside `security.secrets.SecretBytes` and grants
  call-scoped read-only access through `SecretBytes.expose`; `destroy()`
  invokes `SecretBytes.destroy()`, performing best-effort zeroization via
  `memory.zeroize_bytes` before freeing.
- **Pre-allocation budget checks:** `sim.StateVector`, `sim.DensityMatrix`,
  `stabilizer.Tableau`, `stabilizer.ShotBatch`, `compile.Topology`,
  `circuitio.parse_qasm`, `provider.new_job_result`, and
  `compile.compile_circuit` check explicit limits and integer overflow before
  allocating heap memory.

### Owning Types Requiring `destroy()` Under `-gc none`

| Module | Owning types |
| --- | --- |
| `quantum` | `Circuit` |
| `quantum.circuitio` | `Diagnostic`, `ParseResult` |
| `quantum.sim` | `StateVector`, `DensityMatrix`, `FusedPlan`, `AliasTable`, `MeasurementSummary`, `Simulator` |
| `quantum.stabilizer` | `Tableau`, `PauliFrame`, `Detector`, `Syndrome`, `ShotBatch` |
| `quantum.compile` | `Topology`, `Layout`, `CompileResult` |
| `quantum.estimate` | `Assumptions`, `Estimate` |
| `quantum.noise` | `Calibration`, `NoiseModel` |
| `quantum.qec` | `CodeSpec`, `Decoder` |
| `quantum.provider` | `Capabilities`, `JobId`, `ProviderSubmitReply`, `JobStatus`, `JobResult`, `Backend` |

### Pure Value Types (0 Heap Allocations)

`quantum.Complex`, `quantum.QubitId`, `quantum.ClassicalBitId`,
`quantum.RegisterRange`, `quantum.Operation`, `quantum.CircuitLimits`,
`circuitio.QirProfile`, `circuitio.ProfileCheckReport`, `circuitio.IoLimits`,
`sim.SimLimits`, `sim.BudgetCheck`, `sim.SimulatorConfig`, `sim.OutcomeCount`,
`stabilizer.TableauLimits`, `compile.BasisGateSet`, `compile.CostModel`,
`compile.CostReport`, `estimate.LogicalResources`, `estimate.ErrorBudget`,
`estimate.PhysicalModel`, `estimate.ResourceInterval`, `noise.KrausOp`,
`noise.Channel`, `noise.ConfidenceInterval`, `noise.MitigationResult`,
`qec.DecodeReply`, `qec.DecodeOutcome`, `qec.LogicalErrorRate`,
`provider.BitstringCount`, `provider.ProviderCallEnv`, and all enum
discriminants allocate 0 bytes.

## 2. V 0.5.3 `-gc none` Safeguards

- All domain errors use `base.errors.new_literal(code, category, '...')` with
  disjoint codes in `210000..210899`. Release caught errors with
  `base.errors.destroy_error(err)` under `-gc none`.
- V 0.5.3 manual-memory hazards are kept distinct and verified under LSan:
  1. Direct propagation of narrow scalar Results (`!u8`, `!bool`, `vlang/v#33658`)
     alongside stack-owned `defer` values is probed and isolated in helpers
     when needed;
  2. `&T` methods returning `!R` that contain owned handles/slices are probed
     under LSan with both source-first and output-first teardown orders, and
     borrowed `!string` escapes (such as register names) are replaced by
     `copy_register_name_into(index, mut dst)`;
  3. Inline fixed-size arrays (`[N]T`) are avoided inside Result-returned value
     structs (`Channel` uses explicit scalar fields `k0..k3`).
- Owned arrays set `.flags.set(.noslices)` and pre-allocate exact capacity to
  avoid uncapped `<<` backing-array leaks.
- No `vlib/log`, `os.stat`, or `os.mmap_open` calls appear anywhere in the
  repository.

## 3. Error Atomicity Guarantees

- Every `*_into(..., mut dst, ...)` function validates all inputs and checks
  `dst.len` before mutating a single element of `dst`.
- Rejected calls to `Circuit` gate builders, `StateVector.apply_gate`,
  `DensityMatrix.apply_channel`, `Tableau.apply_circuit`, `Layout.apply_swap`,
  `Topology.add_edge`, `NoiseModel` setters, `Decoder.decode` (external
  adapters run on isolated scratch before committing to `dst`), and
  `Backend.submit` (pre-dispatch validation failures and definitive
  `.rejected_not_executed` replies) leave live state unchanged. Uncertain
  transport outcomes (`.outcome_unknown` / I/O errors) deliberately retain
  quota reservations and the idempotency entry until reconciled via
  `release_confirmed_rejected`.
