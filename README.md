# quantum

[![CI](https://img.shields.io/github/actions/workflow/status/radoxv/quantum/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/radoxv/quantum/actions/workflows/ci.yml)
![V 0.5.3](https://img.shields.io/badge/V-0.5.3-5D87BF?style=flat-square)
[![License: MIT](https://img.shields.io/badge/license-MIT-455A64?style=flat-square)](LICENSE)
[![Sponsor](https://img.shields.io/badge/sponsor-rad--ox-EA4AAA?style=flat-square&logo=githubsponsors)](https://github.com/sponsors/rad-ox)

Quantum circuit IR, OpenQASM/QIR interchange, classical statevector and
Clifford stabilizer simulators, topology-aware compilation, fault-tolerant
resource estimation, CPTP noise channels, QEC decoders, and provider adapters
for V.

- **Bounded classical simulation:** statevector ($2^n$) and density-matrix ($4^n$) runs enforce explicit RAM ceilings and qubit caps; Clifford circuits run in $O(n^2)$ via Aaronson–Gottesman tableaux.
- **Physical & protocol guards:** noise channels check CPTP completeness and $T_2 \le 2 T_1$; remote provider credentials live in `security.secrets.SecretBytes` with TLS/HTTP policy checks.
- **GC and `-gc none`:** owning circuits, simulators, and batches clean up via `destroy()`; Linux CI checks 0 leaks under ASan/LSan/UBSan.

## Installation

Install into `VMODULES` (`v install https://github.com/radoxv/quantum`), or
declare direct dependencies in `v.mod` (exact tested refs including transitive
deps live in [`.github/workflows/ci.yml`](.github/workflows/ci.yml)):

<details>
<summary><code>v.mod</code> dependencies (11 entries)</summary>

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

</details>

For verified multi-module installation from pinned release tarballs, see the
[organization distribution guide](https://github.com/radoxv/.github/blob/main/README.md#ecosystem-bill-of-materials-bom-and-clean-room-smoke-test)
([`ecosystem/versions.json`](https://github.com/radoxv/.github/blob/main/ecosystem/versions.json)
and [`tools/bootstrap_vmodules.py`](https://github.com/radoxv/.github/blob/main/tools/bootstrap_vmodules.py)).

## Quick Start

Build a 2-qubit Bell circuit, sample it on the bounded statevector simulator,
and check a CPTP depolarizing noise channel:

```v
module main

import base.errors
import base.resources
import quantum
import quantum.noise
import quantum.sim

fn run() ! {
	limits := quantum.preset_circuit_limits(16, 256)!
	mut bell := quantum.new_circuit(2, 2, limits)!
	defer {
		bell.destroy()
	}
	q0 := bell.qubit(0)!
	q1 := bell.qubit(1)!
	bell.h(q0)!
	bell.cx(q0, q1)!
	bell.measure(q0, bell.cbit(0)!)!
	bell.measure(q1, bell.cbit(1)!)!
	bell.validate()!

	mut s := sim.new_simulator(sim.SimulatorConfig{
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
	})!
	defer {
		s.destroy()
	}
	mut summary := s.sample(&bell, 256, 42)!
	defer {
		summary.destroy()
	}
	assert summary.count_of(0) + summary.count_of(3) == 256

	ch := noise.depolarizing(0.01)!
	assert ch.verify_cptp(1e-12)! < 1e-12
}

fn main() {
	run() or {
		errors.destroy_error(err)
		eprintln('quantum quick start failed')
		exit(1)
	}
}
```

See [`examples/basic/main.v`](examples/basic/main.v) for OpenQASM 3 export,
Clifford stabilizer sampling, and QEC syndrome decoding (verified leak-free
under `-gc none` with `make lsan`).

## Modules

`quantum.circuitio` avoids colliding with `vlib/io`.

| Module | Import | Summary |
| :--- | :--- | :--- |
| [Quantum](docs/modules/quantum.md) | `import quantum` | Bounded circuit IR, circuit-bound `QubitId`/`ClassicalBitId` handles, gates, validation |
| [CircuitIO](docs/modules/circuitio.md) | `import quantum.circuitio` | OpenQASM 3 and QIR profile serialization/parsing into caller buffers |
| [Sim](docs/modules/sim.md) | `import quantum.sim` | Bounded classical statevector and density-matrix simulator with explicit RAM budgets, opt-in local gate fusion, and Walker–Vose alias sampling |
| [Stabilizer](docs/modules/stabilizer.md) | `import quantum.stabilizer` | Bit-packed Aaronson–Gottesman Clifford tableau simulator (rejects non-Clifford gates) |
| [Compile](docs/modules/compile.md) | `import quantum.compile` | Topology-aware routing, basis gate translation, and cancellation passes |
| [Estimate](docs/modules/estimate.md) | `import quantum.estimate` | Conditional fault-tolerant resource interval estimates under explicit assumptions |
| [Noise](docs/modules/noise.md) | `import quantum.noise` | CPTP noise channels ($\sum_k K_k^\dagger K_k = I$), coherence bounds ($T_2 \le 2T_1$), CIs |
| [QEC](docs/modules/qec.md) | `import quantum.qec` | Repetition and CSS Steane decoders plus reviewed `DecoderProviderRef` adapters |
| [Provider](docs/modules/provider.md) | `import quantum.provider` | Secret-isolated, quota-checked remote backend submission adapters |

## Scope & Limits

- **Classical library, no physical QPU driver:** `quantum.sim` is classical simulation (`is_classical_simulation() == true`), and `quantum.provider` delegates wire transport to caller-provided `BackendProviderRef` implementations.
- **Conditional estimates, not hardware forecasts:** `quantum.estimate` computes intervals from caller-supplied physical assumptions (`is_hardware_forecast() == false`).
- **Not safety-certified:** `quantum.qec` requires explicit review attestation for external decoders and sets `is_safety_certified() == false`.

## Documentation

- [Architecture & Import DAG](docs/architecture.md) · [API Design](docs/api-design.md)
- [Ownership & Lifetime (`-gc none`)](docs/ownership-lifetime.md) · [Mathematical Laws](docs/laws.md)
- [Behaviour Contracts (DRIFT)](docs/contract.md) · [Testing](docs/testing.md) · [Governance](docs/governance.md) · [Evidence](docs/evidence.md) · [Release Checklist](docs/release.md) · [Changelog](CHANGELOG.md)

## Verification & Development

Pins live in [`.v-version`](.v-version), [`tools/v-commit`](tools/v-commit),
[`vlint.toml`](vlint.toml), [`tools/drift/cli-version`](tools/drift/cli-version),
and [`.github/workflows/ci.yml`](.github/workflows/ci.yml) (9 contracts / 106
cases; `quantum-sim` carries 7 new opt-in fusion/alias cases pending owner review).

```sh
V_C_ERROR_BUG_REPORT_DISABLED=1 make check   # full local verification gate
make package                                  # reproducible source archive and SHA256SUMS in .build/dist
```

<details>
<summary>Individual verification targets</summary>

`make check-imports`, `make check-docs`, `make ext-probe`, `make fmt`, `make vet`, `make test`, `make lsan`, `make lint`, `make bridge-provenance`, `make drift-check`, and `make drift-gate`.

</details>

Shared CI in [`radoxv/.github`](https://github.com/radoxv/.github) runs docs
checks, native Linux/Windows tests, Linux ASan/LSan/UBSan checks, `vlint`, and
DRIFT schema validation. The mutation-backed DRIFT gate runs locally and on
protected releases.

## Community & Support

- [Contributing](https://github.com/radoxv/.github/blob/main/CONTRIBUTING.md) · [Code of Conduct](https://github.com/radoxv/.github/blob/main/CODE_OF_CONDUCT.md)
- [Support](https://github.com/radoxv/.github/blob/main/SUPPORT.md) · [Security reporting](.github/SECURITY.md) · [Changelog](CHANGELOG.md)
- Sponsor development on GitHub Sponsors: [rad-ox](https://github.com/sponsors/rad-ox)

## License

MIT — see [`LICENSE`](LICENSE).
