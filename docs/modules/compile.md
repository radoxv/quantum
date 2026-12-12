# Module `quantum.compile`

- **V6 Surface:** `quantum.compile` (P2)
- **Import:** `import quantum.compile`
- **Layer:** 1
- **Allowed runtime imports:** `quantum`, `base.errors`, `math`, `memory`
- **Error code range:** `210400..210499`

## Responsibility

Hardware coupling `Topology` graphs, bijective logical-to-physical `Layout`
mappings, explicit `BasisGateSet` lowering targets, calibrated `CostModel`
evaluation, optimization passes (`cancel_inverses`, `merge_rotations`),
basis decomposition (`decompose_to_basis`), and shortest-path SWAP routing
(`route_swaps`).

## Stable Error Codes

| Constant | Code | Category | Meaning |
| --- | --- | --- | --- |
| `err_invalid_config` | `210401` | `invalid_input` | Invalid `Topology`, `BasisGateSet`, `CostModel`, `CompileConfig`, or `.unset` enum |
| `err_uninitialized` | `210402` | `invalid_input` | Operation on zero-valued or destroyed `Topology`, `Layout`, or `CompileResult` |
| `err_out_of_bounds` | `210403` | `invalid_input` | Physical or logical qubit index out of range |
| `err_invalid_layout` | `210404` | `invalid_input` | Non-bijective logical-to-physical qubit mapping or dimension mismatch |
| `err_disconnected_topology` | `210405` | `conflict` | No routing path between required qubits on `Topology` |
| `err_unsupported_gate_lowering` | `210406` | `unsupported` | Gate cannot be decomposed into the declared `BasisGateSet` |
| `err_limit_exceeded` | `210407` | `limit_exceeded` | Compiled operation count exceeded `max_compiled_ops` |
| `err_invalid_edge` | `210408` | `invalid_input` | Self-loop or duplicate edge in `Topology` |

## Public Types & Functions

- Constant: `max_topology_qubits = 4096`.
- Enums (`.unset` first): `CouplingMode` (`.undirected`, `.directed`), `PassKind` (`.cancel_inverses`, `.merge_rotations`, `.decompose_to_basis`, `.route_swaps`).
- `Topology` (`new_topology`, `line_topology`, `ring_topology`, `is_valid`, `num_qubits`, `mode`, `edge_count`, `add_edge`, `are_connected`, `shortest_path_distance`, `is_connected_graph`, `validate`, `clone`, `destroy`).
- `BasisGateSet` (`allow_id`, `allow_x`, `allow_y`, `allow_z`, `allow_h`, `allow_s`, `allow_sdg`, `allow_t`, `allow_tdg`, `allow_sx`, `allow_rx`, `allow_ry`, `allow_rz`, `allow_phase`, `allow_u3`, `allow_cx`, `allow_cy`, `allow_cz`, `allow_swap`, `allow_ccx`, `validate() !`, `supports(kind quantum.GateKind) bool`, presets `preset_basis_clifford_t()`, `preset_basis_rz_sx_cx()`).
- `Layout` (`new_layout`, `identity_layout`, `is_valid`, `num_qubits`, `physical_of`, `logical_of`, `apply_swap`, `is_bijective`, `validate`, `clone`, `destroy`).
- `CostModel` (`single_qubit_cost`, `two_qubit_cost`, `swap_cost`, `depth_weight`, `validate() !`, `evaluate(c &quantum.Circuit) !CostReport`).
- `CostReport` (`depth`, `single_qubit_gates`, `two_qubit_gates`, `multi_qubit_gates`, `swap_count`, `total_cost`).
- `CompileConfig` (`basis`, `cost_model`, `passes`, `max_compiled_ops`, `validate() !`).
- `CompileResult` (`is_valid`, `op_count`, `physical_of_final`, `clone_circuit`, `take_circuit`, `clone_initial_layout`, `clone_final_layout`, `before_cost`, `after_cost`, `inserted_swaps`, `destroy`).
- `compile_circuit(c &quantum.Circuit, topology &Topology, initial_layout &Layout, cfg CompileConfig) !CompileResult`.

## Invariants & Boundaries

- `Topology` enforces `1 <= num_qubits <= max_topology_qubits` and checked
  `n * n` adjacency allocation before heap allocation.
- `Layout` maintains exact bijectivity (`physical_of(logical_of(p)) == p` and
  `logical_of(physical_of(l)) == l`) across construction and every `apply_swap`.
- `CompileResult` keeps its owned `Circuit` and `Layout` fields private
  (`clone_*()` / invalidating `take_circuit()`) to prevent shallow-copy
  double-free under `-gc none`.
- `cancel_inverses` and `merge_rotations` strictly fence at `barrier`, `reset`,
  and `measure` operations touching affected qubits.
- `route_swaps` routes along valid edges of `Topology`, maps `measure(q, cb)`
  to `measure(physical_of(q), cb)` preserving classical targets, emits `3 CX`
  instead of `SWAP` when `!basis.allow_swap`, and on `CouplingMode.directed`
  requires bidirectional edges for `SWAP` (and synthesizes reversed `CX(v, u)`
  via `H·H·CX(u,v)·H·H` only when `basis.allow_h && basis.allow_cx`, else fails
  closed).
- After the pass pipeline completes, postconditions verify every emitted
  operation against `max_compiled_ops`, `basis` (when `decompose_to_basis` ran),
  and directed/undirected `topology` edges (when `route_swaps` ran).
- Equivalence holds up to global phase and `final_layout` permutation (verified
  in `compile_laws_test.v` against an independent $2^n$ statevector oracle).
- Single owner; call `destroy()` idempotently under `-gc none`.
