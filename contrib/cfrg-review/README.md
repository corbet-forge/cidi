# cfrg-review

Runs one headless, read-only code review for a Forgejo contribution notice.

The notice is an open issue labelled `contribution` whose **last non-blank line** is:

```markdown
<!-- cfrg-contribution origin=<https git url> ref=<ref at the origin> sha=<head the relay saw> -->
```

The script fetches the primary repository's default branch and the contributor's commit into a scratch bare repository without checking out or executing any imported code, builds a bounded diff against the default branch, runs the configured review CLI with `--tools ""` (diff only, no tools), and posts the report back on the notice with the `cfrg take-in <owner/repo>#<number>` command.

A comment containing `<!-- cfrg-review head=<sha> -->` makes later runs for that same commit exit cleanly without re-running the review.

## Usage

```sh
cfrg-review <owner/repo> <notice-number>
cfrg-review <owner/repo>#<notice-number>
```

The repository name must match `^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$` and the notice number must be 1 to 9 digits.

## Environment variables

| Variable | Required | Default | Description |
|---|---|---|---|
| `CFRG_REVIEW_FORGE` | Yes | — | Base URL of the Forgejo instance (trailing slashes are stripped; must match `http(s)://...`). |
| `CFRG_REVIEW_TOKEN_FILE` | One of token sources | — | Path to a readable file containing the forge API token (trailing CR/LF stripped). |
| `CFRG_REVIEW_SECRETS` | One of token sources | — | Path to a `sops`-encrypted YAML/JSON file containing `["api_token"]`, decrypted via `sops -d --extract '["api_token"]'`. |
| `CFRG_REVIEW_MAX_BYTES` | No | `60000` | Maximum diff size in bytes passed to the review CLI; larger diffs are truncated with a notice in the posted comment. |
| `CFRG_REVIEW_LOCK_DIR` | No | `${XDG_RUNTIME_DIR:-/tmp}` | Directory for the per-notice `flock` lock file. |
| `CFRG_REVIEW_CLAUDE_BIN` | No | `claude` | Executable used for the headless review. |

If `CFRG_REVIEW_TOKEN_FILE` is set, it takes precedence over `CFRG_REVIEW_SECRETS`. If neither is set, or the resulting token is empty, the script exits `2`.

## Tests

Run the self-contained offline test suite (no network, no real secrets, no external services):

```sh
bash contrib/cfrg-review/cfrg-review.test.sh
```
