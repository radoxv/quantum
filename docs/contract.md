# DRIFT Behaviour Contract Boundary — `radoxv/quantum`

DRIFT schema `0.3` is the sole authoritative behaviour contract for
`radoxv/quantum`. All 9 modules have dedicated contracts under
[`.drift/contracts/`](../.drift/contracts/) using profile
[`.drift/profiles/quantum-api@1.toml`](../.drift/profiles/quantum-api@1.toml):

| Contract | Module | Focus |
| --- | --- | --- |
| `quantum-core.toml` | `quantum` | Circuit-scoped handles, multi-qubit distinctness, unitary check, clone/copy atomicity |
| `quantum-circuitio.toml` | `quantum.circuitio` | OpenQASM 2/3 round-trip, unsupported control flow vs syntax errors, QIR profile, atomic `*_into` |
| `quantum-sim.toml` | `quantum.sim` | Bell/GHZ oracles, norm/trace/Hermiticity, RAM budget fail-closed & fallback, `tensor` export, opt-in local gate fusion & Walker–Vose alias sampling |
| `quantum-stabilizer.toml` | `quantum.stabilizer` | Symplectic commutation, Clifford Bell/GHZ sampling, PauliFrame, non-Clifford fail-closed |
| `quantum-compile.toml` | `quantum.compile` | Inverse cancellation, rotation merge, basis lowering, SWAP routing adjacency & bijection |
| `quantum-estimate.toml` | `quantum.estimate` | Logical extraction, threshold fail-closed, budget validation, monotonicity & sensitivity intervals |
| `quantum-noise.toml` | `quantum.noise` | CPTP completeness, non-CPTP rejection, $T_2 \le 2T_1$ coherence, Wilson CI, readout/ZNE mitigation |
| `quantum-qec.toml` | `quantum.qec` | Repetition & Steane syndrome decoding, audited provider gate, `LogicalErrorRate` CI & metrics |
| `quantum-provider.toml` | `quantum.provider` | HTTPS/TLS enforcement, `SecretBytes` non-leakage, idempotency, quota rollback, best-effort cancel |

## Assurance Rules

- README and module docs explain behaviour; they never override approved
  contracts.
- Owner review and explicit `drift approve` are mandatory; agents never
  self-approve contracts or modify `[approval]` sections by hand.
- `verified` indicates scoped protocol proof for observed cases, not universal
  correctness. `killed` measures sensitivity to contract mutants, not
  implementation mutation score.
- Error cases declare `writes = []` and assert stable numeric error codes from
  `210000..210899` plus canonical `base.errors.Code` category names rather than
  fragile prose matching.
