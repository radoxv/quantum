# Release Checklist — `radoxv/quantum`

1. **Pin & pre-flight verification:** confirm `.v-version`, `tools/v-commit`,
   `v.mod`, `quantum.v` (`pub const version`), `vlint.toml`, and
   `.github/workflows/{ci,release}.yml` share consistent pins and the exact same
   40-character reusable workflow SHA. Run `make check` (**0 leaks** under LSan,
   **0 diagnostics** under `vlint`, all DRIFT contracts and mutants green) and
   `v -os windows -check`.
2. **Owner approval:** obtain explicit owner approval on `.drift/config.toml`
   and all `.drift/contracts/quantum-*.toml` contracts via `drift approve`.
3. **CI & repository hardening:** verify green CI on both Linux and Windows,
   then apply branch and tag protection with:
   `tools/harden-github-repo.sh --repo radoxv/quantum --ci-check "ci / ci-gate" --topics "vlang,library,gc-none,quantum,circuits,stabilizer,qec,simulation" --discussions`.
4. **Reproducible source packaging:** run `make package` and verify both inner
   and outer `SHA256SUMS` manifests under `.build/dist/`. The archive bundles
   `v.mod`, `quantum.v`, all 8 submodules (`circuitio/`, `sim/`, `stabilizer/`,
   `compile/`, `estimate/`, `noise/`, `qec/`, `provider/`), `examples/`, `docs/`,
   `.v-version`, `vlint.toml`, `tools/v-commit`, `LICENSE`, `README.md`,
   `CHANGELOG.md`, and `.github/SECURITY.md`.
5. **Tagged release & closeout:** note that `v-library-release.yml` performs
   tag/version/changelog checks, deterministic packaging, and SLSA artifact
   provenance — it does **not** re-run the DRIFT behavior/mutant gate or verify
   same-commit CI automatically. The owner must verify exact-SHA green Linux +
   Windows CI and owner-approved release-phase DRIFT gate evidence **before**
   pushing the annotated tag `vX.Y.Z`, then run an
   [Assertide](https://github.com/rad-ox/assertide) evidence-bound closeout
   check against current HEAD, tag proof, and `gh-attestation` receipts.
   Never claim hardware qualification or functional safety certification.
