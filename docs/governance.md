# DRIFT Governance — Owner Activation

Upstream reference is pinned in [`tools/drift/revision`](../tools/drift/revision)
and CLI baseline in [`tools/drift/cli-version`](../tools/drift/cli-version).
Vendored bridge files live in `tools/drift/bridges/drift_v/` and are verified
by [`PROVENANCE.sha256`](../tools/drift/bridges/drift_v/PROVENANCE.sha256).

## Owner-Controlled Perimeter

1. **Contract approval:** only the repository owner (`Lukasz Radkiewicz`)
   reviews contract proposals and seals `.drift/config.toml` and
   `.drift/contracts/quantum-*.toml` via `drift approve`. Agents never run
   `drift approve` or hand-edit `[approval]` blocks.
2. **CLI authentication:** for `tools/drift/run-drift.sh`, the owner pins the
   authenticated DRIFT executable SHA-256 digest in `tools/drift/cli.sha256`
   (platform-specific, never derived from an unverified download).
3. **Repository hardening:** apply branch and tag protection rulesets via
   `tools/harden-github-repo.sh --repo radoxv/quantum --ci-check "ci / ci-gate"`
   before tagging releases.
4. **Trusted release verification:** PR code is never executed with signing
   secrets. Release publication runs via the pinned reusable workflow
   `radoxv/.github/.github/workflows/v-library-release.yml` with SLSA
   provenance attestations.
5. **Adversarial regressions:** treat deleted tests, weakened assertions,
   unapproved contract edits, missing observations, or policy downgrades as
   hard gate failures.
