# cidi

<!-- ccid:security:begin (rendered by ccid render; do not edit by hand) -->
**Security and dependencies:** watched by Renovate (with OSV vulnerability alerts); an update is merged only when its tests pass. See the [security policy](SECURITY.md).
<!-- ccid:security:end -->

The interchange letter of the forge family `cid`: issue and proposal sync with other forges, and taking contributions in.

The packages of this letter are crates of one Cargo workspace.

| Package | Kind | What |
|---|---|---|
| `cfrgi` | library | The issue relay of cfrg: issues, comments and contributions kept in step across forges. |
| `cfrg-relay` | library | The issue relay as a library with the live forge drivers: apply one event, sweep. |
| `cfrgbridge` | library | The one-shot, opt-in contribution import: read GitLab merge requests and import one into Forgejo without executing imported code. |
| `contrib/cfrg-review` | script | Headless, read-only review of a contribution notice from a scratch bare repository. |

All three crates moved here from the cfrg repository with their history. They take the forge contract `cfrgf` and the forge
adapters from the [cidf](https://git.corbet.ch/corbet-forge/cidf) repository, the write gate `cfrgg` from cidg, the
placement `cfrgp` from cidp and the shared primitives `cfrgl` from the [cidl](https://git.corbet.ch/corbet-forge/cidl)
repository, each by git from its main.

CI is declared once, in `.ci/ccid.toml`: `verify` runs both the Rust workspace checks (formatting, Clippy with warnings
denied and `cargo test --workspace`) and `contrib/cfrg-review/cfrg-review.test.sh` (no network, no credentials).

Releases are declared in `.ci/release.toml` and cut on demand as a Forgejo release (`v<version>`, forge release only, no external registry), containing source archives for `cfrgi`, `cfrg-relay` and `cfrgbridge` and the `cfrg-review` script bundle.

## Licence

LGPL-3.0-only WITH LGPL-3.0-linking-exception (see `LICENSE` and `LICENSES/`).
