# quantum

[![CI](https://github.com/radoxv/quantum/actions/workflows/ci.yml/badge.svg)](https://github.com/radoxv/quantum/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![9 modules](https://img.shields.io/badge/modules-9-2ea44f.svg)](#modules)
[![GitHub Sponsors](https://img.shields.io/badge/Sponsor-rad--ox-ea4aaa?logo=githubsponsors)](https://github.com/sponsors/rad-ox)

Explicit-policy quantum circuit IR, OpenQASM/QIR profile interchange, bounded
classical statevector and density-matrix simulation, Aaronson–Gottesman Clifford
stabilizer tableau simulation, topology-aware circuit compilation, conditional
fault-tolerant resource estimation, CPTP noise channels and uncertainty
quantification, QEC syndrome decoding, and remote quantum provider adapters for
**V**.

- **Mechanism strictly separated from policy:** zero values and `.unset` enum
  discriminants fail closed across every limit, basis gate set, coupling
  topology, simulator RAM ceiling, error budget, CPTP tolerance, decoder policy,
  and backend submission option. Rejected calls never partially mutate state or
  caller `dst` buffers.
- **Zero `vlib` shadowing:** the V6 `quantum.io` interchange surface lives in
  submodule `quantum.circuitio` (`circuitio/`), matching `tasks.byteio` so
  consumers can import `io` and `quantum.circuitio` side by side without
  shadowing `vlib/io` (verified by `make ext-probe` and `vlint`).
- **Honest scientific & operational boundaries:**
  - `quantum` is a classical IR and simulation library
    (`has_physical_qubit_hardware() == false`).
  - `quantum.sim` is classical simulation with explicit exponential RAM budgets
    ($2^n$ statevector, $4^n$ density matrix; `is_classical_simulation() == true`)
    and explicit fallback policy to `quantum.provider`.
  - `quantum.stabilizer` simulates Clifford circuits in $O(n^2)$ time via
    bit-packed Aaronson–Gottesman tableaux and rejects non-Clifford gates
    fail-closed.
  - `quantum.estimate` computes conditional fault-tolerant resource intervals
    under explicit physical and architectural assumptions
    (`is_hardware_forecast() == false`).
  - `quantum.noise` enforces CPTP completeness ($\sum_k K_k^\dagger K_k = I$)
    and physical coherence bounds ($T_2 \le 2 T_1$), reporting calibrated
    freshness and explicit confidence intervals.
  - `quantum.qec` supports built-in Repetition and CSS Steane decoders plus
    external `DecoderProviderRef` adapters requiring explicit caller review
    attestation (`caller_attests_review == true`) and zero-syndrome conformance
    validation; it is not safety-certified (`is_safety_certified() == false`).
  - `quantum.provider` isolates credentials in `security.secrets.SecretBytes`,
    validates HTTPS/TLS and HTTP policies via `wire` and forwards them alongside
    credentials via `ProviderCallEnv`, enforces canonical-payload idempotent
    submission and shot/cost quotas via `base.resources` (retaining reservations
    on unknown transport outcomes), treats cancellation as best-effort, and
    delegates wire-level enforcement to explicit `BackendProviderRef` adapters
    (`has_builtin_remote_transport() == false`).
- **Dual memory mode (GC default & `-gc none`):** designed and gated for **0
  leaks** under Linux GCC ASan/LSan/UBSan (`make lsan` and `make ext-probe`)
  and **0 diagnostics** under `vlint` (`make lint`).
- **Strictly acyclic Phase-07 DAG:** runtime dependencies are limited
  exclusively to lower-layer V6 repositories declared in [`v.mod`](v.mod) and
  pinned in [`.github/workflows/ci.yml`](.github/workflows/ci.yml) `v_deps`,
  audited by [`tools/check_imports.py`](tools/check_imports.py).

## Installation

Toolchain, linter, and DRIFT baselines are pinned in [`.v-version`](.v-version),
[`tools/v-commit`](tools/v-commit), [`vlint.toml`](vlint.toml),
[`tools/drift/cli-version`](tools/drift/cli-version), and
[`.github/workflows/ci.yml`](.github/workflows/ci.yml). Add `radoxv/quantum`
and its direct dependencies to your `v.mod`:

```v
Module {
	name: 'my_app'
	version: '0.1.0'
	dependencies: [
		'https://github.com/radoxv/quantum',
		'https://github.com/radoxv/base',
		'https://github.com/radoxv/memory',
		'https://github.com/radoxv/kernels',
		'https://github.com/radoxv/codec',
		'https://github.com/radoxv/collections',
		'https://github.com/radoxv/tensor',
		'https://github.com/radoxv/linalg',
		'https://github.com/radoxv/observe',
		'https://github.com/radoxv/security',
		'https://github.com/radoxv/wire',
	]
}
```

## Quick Start

Construct a 2-qubit Bell circuit with circuit-bound `QubitId` handles, serialize
it to OpenQASM 3 into a caller buffer, sample with both the bounded classical
statevector simulator and the bit-packed Clifford stabilizer simulator, verify a
CPTP depolarizing channel, and compute a repetition-code QEC syndrome under
`-gc none`.

```v
module main

import base.resources
import collections.bitset
import kernels.random
import quantum
import quantum.circuitio
import quantum.compile
import quantum.estimate
import quantum.noise
import quantum.qec
import quantum.sim
import quantum.stabilizer

fn main() {
	run_tour() or { panic(err) }
}

fn run_tour() ! {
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
	empty_detectors := []stabilizer.Detector{}
	mut batch := stabilizer.sample_circuit(&bell, empty_detectors, 128, 42, random.Algorithm.xoshiro256ss_v1,
		stab_limits)!
	defer {
		batch.destroy()
	}
	assert batch.shots() == 128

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
	assert syn.weight() == 2

	_ = compile.PassKind.cancel_inverses
	_ = estimate.is_hardware_forecast()
}
```

Once Phase 4 implementation lands, run the full multi-module test suite and
example from the repository checkout:

```sh
V_C_ERROR_BUG_REPORT_DISABLED=1 make test
```

## Modules

| Module | V6 Surface | Error Range | Specification |
| --- | --- | --- | --- |
| `quantum` | `quantum` | `210000..210099` | [docs/modules/quantum.md](docs/modules/quantum.md) |
| `quantum.circuitio` | `quantum.io` | `210100..210199` | [docs/modules/circuitio.md](docs/modules/circuitio.md) |
| `quantum.sim` | `quantum.sim` | `210200..210299` | [docs/modules/sim.md](docs/modules/sim.md) |
| `quantum.stabilizer` | `quantum.stabilizer` | `210300..210399` | [docs/modules/stabilizer.md](docs/modules/stabilizer.md) |
| `quantum.compile` | `quantum.compile` | `210400..210499` | [docs/modules/compile.md](docs/modules/compile.md) |
| `quantum.estimate` | `quantum.estimate` | `210500..210599` | [docs/modules/estimate.md](docs/modules/estimate.md) |
| `quantum.noise` | `quantum.noise` | `210600..210699` | [docs/modules/noise.md](docs/modules/noise.md) |
| `quantum.qec` | `quantum.qec` | `210700..210799` | [docs/modules/qec.md](docs/modules/qec.md) |
| `quantum.provider` | `quantum.provider` | `210800..210899` | [docs/modules/provider.md](docs/modules/provider.md) |

## Documentation

- [Architecture & Import DAG](docs/architecture.md) · [API Design Standard](docs/api-design.md)
- [Ownership, Lifetime (`-gc none`) & Error Atomicity](docs/ownership-lifetime.md) · [Mathematical Laws & Oracles](docs/laws.md)
- [DRIFT Contract Boundary](docs/contract.md) · [Verification Strategy](docs/testing.md) · [Evidence & Reproducibility](docs/evidence.md)
- [DRIFT Governance](docs/governance.md) · [Release Checklist](docs/release.md) · [Changelog](CHANGELOG.md)

## Verification & Development

Native CI invokes the shared `radoxv/.github` workflow pinned in
[`.github/workflows/ci.yml`](.github/workflows/ci.yml). Once implementation and
tests are in place, run the full local gate (9 contracts / 99 cases in
`.drift/contracts/`):

```sh
make check
```

Individual targets include `make check-imports`, `make check-docs`,
`make ext-probe`, `make fmt`, `make vet`, `make test`, `make lsan`,
`make lint`, `make bridge-provenance`, `make drift-check`, `make drift-gate`,
and reproducible source packaging via `make package`. Preview repository
hardening rulesets with
`tools/harden-github-repo.sh --repo radoxv/quantum --dry-run`.

## Community & Support

- [Contributing](https://github.com/radoxv/.github/blob/main/CONTRIBUTING.md) · [Code of Conduct](https://github.com/radoxv/.github/blob/main/CODE_OF_CONDUCT.md)
- [Support](https://github.com/radoxv/.github/blob/main/SUPPORT.md) · [Security reporting](.github/SECURITY.md) · [Changelog](CHANGELOG.md)
- Sponsor development on GitHub Sponsors: [rad-ox](https://github.com/sponsors/rad-ox)

## License

MIT License ([`LICENSE`](LICENSE)).
