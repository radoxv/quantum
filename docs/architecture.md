# Architecture & Import DAG — `radoxv/quantum`

`radoxv/quantum` is a Phase-07 specialist repository in the V6 ecosystem
covering all 9 assigned quantum computing surfaces through **9 one-level V
modules** (root `quantum` + 8 submodules) with zero `vlib` name collisions and
a strictly acyclic 4-layer dependency graph.

## 1. Surface-to-Module Mapping

| Layer | Module | V6 Surface | Priority | Error Range | Rationale |
| --- | --- | --- | --- | --- | --- |
| 0 | `quantum` | `quantum` | P2 | `210000..210099` | Gate-based `Circuit` IR, `Complex` arithmetic, circuit-scoped `QubitId`/`ClassicalBitId`, `RegisterRange`, `Operation`, structural validation |
| 1 | `quantum.circuitio` | `quantum.io` | P2 | `210100..210199` | Bounded OpenQASM 2.0/3.0 reader/writer, `QirProfile` validation, JSON IR manifest export, structured `Diagnostic` (named `circuitio` to avoid `vlib/io` shadowing) |
| 1 | `quantum.noise` | `quantum.noise` | P2 | `210600..210699` | CPTP `Channel` completeness checks, coherence-validated `Calibration`, `NoiseModel`, `ConfidenceInterval`, readout & linear ZNE mitigation |
| 1 | `quantum.stabilizer` | `quantum.stabilizer` | P2 | `210300..210399` | Bit-packed Aaronson–Gottesman CHP Clifford `Tableau`, `PauliFrame`, `Detector`, `Syndrome`, seeded `ShotBatch` |
| 1 | `quantum.compile` | `quantum.compile` | P2 | `210400..210499` | Hardware `Topology`, bijective `Layout`, `BasisGateSet`, `CostModel`, optimization/lowering passes, shortest-path SWAP routing |
| 1 | `quantum.estimate` | `quantum.estimate` | P2 | `210500..210599` | Conditional fault-tolerant `LogicalResources`, `ErrorBudget`, `PhysicalModel`, `Assumptions`, and interval `Estimate` with sensitivity |
| 2 | `quantum.sim` | `quantum.sim` | P2 | `210200..210299` | Classical `StateVector` ($2^n$) and `DensityMatrix` ($4^n$) simulators with explicit RAM budgets, `tensor`/`linalg` export, and fallback policy |
| 2 | `quantum.qec` | `quantum.qec` | P2 | `210700..210799` | Repetition $[[d,1,d]]$ and Steane $[[7,1,3]]$ `CodeSpec`, validated built-in & audited external `DecoderProviderRef` decoders, `LogicalErrorRate` |
| 3 | `quantum.provider` | `quantum.provider` | P2 | `210800..210899` | Remote `Backend`, `Capabilities`, idempotent `JobId`, `JobStatus`, `JobResult`, `SecretBytes` token isolation, `wire` TLS, `bctx.Context` & `Quota` |

## 2. Internal DAG (Strictly Acyclic)

```text
Layer 3:  quantum.provider   ──► quantum, quantum.circuitio, quantum.compile, quantum.noise
Layer 2:  quantum.qec        ──► quantum, quantum.noise, quantum.stabilizer
          quantum.sim        ──► quantum, quantum.noise
Layer 1:  quantum.circuitio  ──► quantum
          quantum.noise      ──► quantum
          quantum.stabilizer ──► quantum
          quantum.compile    ──► quantum
          quantum.estimate   ──► quantum
Layer 0:  quantum            ──► (no internal quantum imports)
```

## 3. Allowed External Runtime Dependencies (Phase-07 DAG)

Direct runtime imports are restricted exclusively to the lower-layer V6
repositories declared in `v.mod`, pinned in `.github/workflows/ci.yml` `v_deps`,
and verified by `python3 tools/check_imports.py`:

- `radoxv/base`: `base.clock` (`Timestamp`), `base.context as bctx` (`Context`), `base.errors` (`new_literal`, `Code`, `code_of`, `category_of`), `base.resources` (`Limit`, `Cost`, `Quota`)
- `radoxv/memory`: `memory` (checked integer arithmetic)
- `radoxv/kernels`: `kernels` (`NanPolicy`, `FpMode`), `kernels.bits` (`popcount_u64`, `crc32c`), `kernels.numeric` (`sum_compensated`), `kernels.random` (`Rng`, `Seed`, `Algorithm`), `kernels.stats` (`Moments`)
- `radoxv/codec`: `codec` (`Limits`), `codec.json` (`Encoder`, `JsonLimits`, `EscapePolicy`)
- `radoxv/collections`: `collections.bitset` (`BitSet`)
- `radoxv/tensor`: `tensor` (`Tensor[f64]`, `Shape`, `MemoryOrder`)
- `radoxv/linalg`: `linalg` (`vector_norm`, `NormKind`)
- `radoxv/observe`: `observe` (`ClockRef`)
- `radoxv/security`: `security.secrets` (`SecretBytes`)
- `radoxv/wire`: `wire` (`Endpoint`, `TlsPolicy`, `parse_endpoint`), `wire.http` (`HttpLimits`)
- Audited `vlib` only: `math`, `strconv`, `sync.stdatomic`

Forbidden in production: `drift_v`, `log` (`vlib/log`), and all lateral or
higher-layer repositories (`ai`, `app`, `compute`, `energy`, `geometry`, `iot`,
`observations`, `query`, `robotics`, `science`, `search`, `simulation`,
`syncdata`).

## 4. Architectural Principles

1. **No mandatory DSL and no hidden global runtime:** circuits are ordinary
   value-validated IR containers manipulated through explicit methods and pure
   functions.
2. **Exponential cost visibility:** statevector ($2^n$) and density-matrix
   ($4^n$) memory footprints are checked with overflow-safe arithmetic against
   explicit `base.resources.Limit` budgets before allocation.
3. **Strict domain separation:** circuit IR, serialization, classical
   simulation, Clifford tableaux, compilation passes, conditional resource
   estimation, noise/QEC models, and remote job execution are separate modules
   with narrow contracts.
4. **Honest epistemic disclosure:** non-hardware status, classical simulation
   limits, conditional estimation assumptions, QEC non-safety-certification, and
   delegated provider transport are exposed as queryable predicates.
