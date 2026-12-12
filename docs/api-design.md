# API Design Standard — `radoxv/quantum`

`radoxv/quantum` adheres strictly to **V6 Design Standard 0.2**:

## 1. Core Conventions

- **Native first & progressive dogfooding:** uses V `[]T`, `string`, `?T`, `!T`,
  `IError`, and lower-layer V6 types (`base.errors`, `base.clock`,
  `base.context as bctx`, `base.resources`, `memory`, `kernels`, `kernels.bits`,
  `kernels.numeric`, `kernels.random`, `kernels.stats`, `codec`, `codec.json`,
  `collections.bitset`, `tensor`, `linalg`, `observe`, `security.secrets`,
  `wire`, `wire.http`) without duplicating primitives or inventing a mandatory
  DSL.
- **Zero `vlib` shadowing:** the V6 `quantum.io` surface lives in
  `quantum.circuitio` (`circuitio/`), avoiding any top-level collision with
  `vlib/io` (matching `tasks.byteio`). All 8 submodule directories (`circuitio`,
  `sim`, `stabilizer`, `compile`, `estimate`, `noise`, `qec`, `provider`) avoid
  `vlib` top-level module names and V keywords.
- **Canonical naming:** English `snake_case` functions/fields, `PascalCase`
  types, `new_<type>` constructors, `preset_*` named presets where helpful,
  `destroy()` for idempotent `-gc none` teardown, `validate() !` on every
  `*Config`, `*Limits`, `*Policy`, `*Profile`, `*Model`, `*Budget`, `*Spec`,
  and `*Options` struct, `is_valid() bool` for diagnostic-free validity checks.
- **No `pub: valid` / `pub: initialized` input fields:** validity is always
  verified through `validate() !` or `is_valid() bool`, never trusted from a
  caller-set boolean field.
- **Fail-closed enums:** every policy, mode, kind, basis, scheme, method,
  profile, and state enum places `.unset` first (`0`) so zero-initialized
  structs fail closed.
- **`*_into` convention:** caller-supplied output buffers use canonical
  parameter name `mut dst` in `(inputs..., mut dst, policy/limits...)` order
  (in methods like `copy_ops_into`, `mut dst` follows the receiver). Validation
  and capacity checks precede all writes so `dst` stays untouched on error.
- **Context alias:** `import base.context as bctx`; remote adapter calls in
  `quantum.provider` accept `mut ctx bctx.Context` as the first parameter after
  the receiver. Pure IR, parsing, simulation, compilation, estimation, noise,
  and QEC functions do not take a context.
- **Callback vtables (`*Ref`):** provider vtables (`qec.DecoderProviderRef`,
  `provider.BackendProviderRef`) place `self voidptr` first.
- **Disjoint error code block (`210000..212999`):** every module owns an
  exclusive 100-code sub-block (`210000..210899` allocated for `0.1.0`),
  constructed via `base.errors.new_literal(code, category, '...')`. Control flow
  inspects numeric codes or `base.errors.category_of(err)`, never message text.

## 2. Public API Review Checklist

- [ ] Every `pub struct`, `pub enum`, `pub type`, and `pub fn` has a concise docstring.
- [ ] Every `*Config`, `*Limits`, `*Policy`, `*Profile`, `*Spec`, and `*Options` exposes `validate() !` and rejects zero values / `.unset`.
- [ ] No input struct exposes `pub: valid` or `pub: initialized` bool fields.
- [ ] All `*_into` APIs use `mut dst` and leave `dst` untouched on rejection.
- [ ] Ownership, borrowing, invalidation, exponential memory caps, and concurrency are documented.
- [ ] No top-level submodule shadows `vlib` (`io`, `log`, `math`, `rand`, `net`, etc.).
- [ ] Non-universal guarantees expose honest epistemic predicates (`has_physical_qubit_hardware() == false`, `is_classical_simulation() == true`, `is_hardware_forecast() == false`, `is_safety_certified() == false`, `has_builtin_remote_transport() == false`).
- [ ] Behavioural changes are captured in `.drift/contracts/quantum-*.toml` and approved by the owner.
