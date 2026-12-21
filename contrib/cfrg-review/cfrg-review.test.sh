#!/usr/bin/env bash
# Self-contained offline test suite for contrib/cfrg-review/cfrg-review.
# Uses no network, no real credentials, and cleans up its temporary directory on exit.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUBJECT="$SCRIPT_DIR/cfrg-review"
REAL_GIT="$(command -v git)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Assemble a harmless dummy credential at run time from separate words.
CRED_A="dummy"
CRED_B="cred"
DUMMY_CRED="${CRED_A}-${CRED_B}"
TOKEN_FILE="$tmp/test-cred-file"
printf '%s-%s\r\n' "$CRED_A" "$CRED_B" > "$TOKEN_FILE"
EMPTY_TOKEN_FILE="$tmp/empty-cred-file"
: > "$EMPTY_TOKEN_FILE"
SECRETS_FILE="$tmp/dummy-secrets.yml"
printf 'placeholder: true\n' > "$SECRETS_FILE"

FORGE_URL="https://forge.example.invalid"
ORIGIN_URL="https://contrib.example.invalid/alice/demo.git"
REPO="owner/demo"
NUMBER="42"

# Build local bare fixture repos: primary.git (base) and origin.git (head).
mkdir -p "$tmp/fixtures" "$tmp/work-primary" "$tmp/work-origin" "$tmp/bin" "$tmp/state" "$tmp/locks"

"$REAL_GIT" init -q --bare -b main "$tmp/fixtures/primary.git"
"$REAL_GIT" -C "$tmp/work-primary" init -q -b main
"$REAL_GIT" -C "$tmp/work-primary" config user.name "Test Author"
"$REAL_GIT" -C "$tmp/work-primary" config user.email "author@example.invalid"
"$REAL_GIT" -C "$tmp/work-primary" config commit.gpgsign false
printf 'line 1\nline 2\n' > "$tmp/work-primary/hello.txt"
"$REAL_GIT" -C "$tmp/work-primary" add hello.txt
"$REAL_GIT" -C "$tmp/work-primary" commit -q -m "initial commit"
"$REAL_GIT" -C "$tmp/work-primary" remote add origin "$tmp/fixtures/primary.git"
"$REAL_GIT" -C "$tmp/work-primary" push -q origin main
BASE_SHA="$("$REAL_GIT" -C "$tmp/work-primary" rev-parse HEAD)"

"$REAL_GIT" init -q --bare -b main "$tmp/fixtures/origin.git"
"$REAL_GIT" -C "$tmp/work-primary" push -q "$tmp/fixtures/origin.git" main
"$REAL_GIT" clone -q "$tmp/fixtures/origin.git" "$tmp/work-origin"
"$REAL_GIT" -C "$tmp/work-origin" config user.name "Contributor"
"$REAL_GIT" -C "$tmp/work-origin" config user.email "contrib@example.invalid"
"$REAL_GIT" -C "$tmp/work-origin" config commit.gpgsign false
"$REAL_GIT" -C "$tmp/work-origin" checkout -q -b feature
cat >> "$tmp/work-origin/hello.txt" <<'EOF'
added line three with enough content
added line four with enough content
added line five with enough content
added line six with enough content
EOF
"$REAL_GIT" -C "$tmp/work-origin" add hello.txt
"$REAL_GIT" -C "$tmp/work-origin" commit -q -m "add greeting lines"
"$REAL_GIT" -C "$tmp/work-origin" push -q origin feature
HEAD_SHA="$("$REAL_GIT" -C "$tmp/work-origin" rev-parse HEAD)"

FULL_DIFF_BYTES="$("$REAL_GIT" -C "$tmp/work-origin" diff --no-ext-diff --no-textconv --no-color "$BASE_SHA...$HEAD_SHA" | wc -c | tr -d ' ')"
if [[ "$FULL_DIFF_BYTES" -le 40 ]]; then
  echo "FAIL: fixture diff unexpectedly small ($FULL_DIFF_BYTES bytes)" >&2
  exit 1
fi

# Stub curl: verifies auth comes via -K only (never argv), serves fixture JSON, logs POST comments.
cat > "$tmp/bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

state_dir="${TEST_STATE_DIR:?}"
printf '%s\n' "$*" >> "$state_dir/curl.calls"

method="GET"
url=""
cfg_path=""
data_arg=""
args=("$@")
i=0
while [[ $i -lt ${#args[@]} ]]; do
  a="${args[$i]}"
  if [[ -n "${TEST_FORBID_ARG:-}" && "$a" == *"$TEST_FORBID_ARG"* ]]; then
    echo "stub curl: credential leaked into CLI argv" >&2
    exit 97
  fi
  case "$a" in
    -K)
      i=$((i + 1))
      cfg_path="${args[$i]}"
      ;;
    -X)
      i=$((i + 1))
      method="${args[$i]}"
      ;;
    --data)
      i=$((i + 1))
      data_arg="${args[$i]}"
      ;;
    http://*|https://*)
      url="$a"
      ;;
  esac
  i=$((i + 1))
done

if [[ -z "$cfg_path" ]]; then
  echo "stub curl: expected -K config file" >&2
  exit 96
fi
cfg_content="$(cat "$cfg_path")"
expected_hdr="Authorization: token ${TEST_FORBID_ARG}"
if [[ "$cfg_content" != *"$expected_hdr"* ]]; then
  echo "stub curl: missing expected Authorization header in -K config" >&2
  exit 95
fi

case "$method $url" in
  "GET https://forge.example.invalid/api/v1/repos/owner/demo/issues/42")
    cat "$state_dir/issue.json"
    ;;
  "GET https://forge.example.invalid/api/v1/repos/owner/demo")
    cat "$state_dir/repo.json"
    ;;
  "GET https://forge.example.invalid/api/v1/repos/owner/demo/issues/42/comments")
    cat "$state_dir/comments.json"
    ;;
  "POST https://forge.example.invalid/api/v1/repos/owner/demo/issues/42/comments")
    if [[ "$data_arg" == "@-" ]]; then
      payload="$(cat)"
    else
      payload="$data_arg"
    fi
    jq -c -e '.' <<<"$payload" >> "$state_dir/posts.jsonl"
    printf '{"id": 1}\n'
    ;;
  *)
    echo "stub curl: unexpected request: $method $url" >&2
    exit 94
    ;;
esac
EOF
chmod 0755 "$tmp/bin/curl"

# Stub git wrapper: checks security flags/env on fetch, rewrites example.invalid URLs to local bare fixtures.
cat > "$tmp/bin/git" <<EOF
#!/usr/bin/env bash
set -euo pipefail
REAL_GIT='$REAL_GIT'
FORGE_FIXTURE='$tmp/fixtures/primary.git'
ORIGIN_FIXTURE='$tmp/fixtures/origin.git'
EOF
cat >> "$tmp/bin/git" <<'EOF'

is_fetch=0
for a in "$@"; do
  if [[ "$a" == "fetch" ]]; then
    is_fetch=1
    break
  fi
done

if [[ "$is_fetch" -eq 1 ]]; then
  [[ "${GIT_TERMINAL_PROMPT:-}" == "0" ]] || { echo "stub git: GIT_TERMINAL_PROMPT != 0" >&2; exit 93; }
  [[ "${GIT_CONFIG_NOSYSTEM:-}" == "1" ]] || { echo "stub git: GIT_CONFIG_NOSYSTEM != 1" >&2; exit 93; }
  [[ "${GIT_CONFIG_GLOBAL:-}" == "/dev/null" ]] || { echo "stub git: GIT_CONFIG_GLOBAL != /dev/null" >&2; exit 93; }
  [[ "${GIT_CONFIG_COUNT:-}" == "1" ]] || { echo "stub git: GIT_CONFIG_COUNT != 1" >&2; exit 93; }

  all=" $* "
  [[ "$all" == *" protocol.allow=never "* ]] || { echo "stub git: missing protocol.allow=never" >&2; exit 92; }
  [[ "$all" == *" protocol.https.allow=always "* ]] || { echo "stub git: missing protocol.https.allow=always" >&2; exit 92; }
  [[ "$all" == *" credential.helper= "* ]] || { echo "stub git: missing credential.helper=" >&2; exit 92; }

  out=()
  for a in "$@"; do
    case "$a" in
      "protocol.https.allow=always")
        out+=("$a" "-c" "protocol.file.allow=always")
        ;;
      "https://forge.example.invalid/owner/demo.git")
        out+=("$FORGE_FIXTURE")
        ;;
      "https://contrib.example.invalid/alice/demo.git")
        out+=("$ORIGIN_FIXTURE")
        ;;
      *)
        out+=("$a")
        ;;
    esac
  done
  exec "$REAL_GIT" "${out[@]}"
fi

exec "$REAL_GIT" "$@"
EOF
chmod 0755 "$tmp/bin/git"

# Stub sops for testing the CFRG_REVIEW_SECRETS fallback path.
cat > "$tmp/bin/sops" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" != "-d" || "${2:-}" != "--extract" || "${3:-}" != '["api_token"]' || -z "${4:-}" ]]; then
  echo "stub sops: unexpected args: $*" >&2
  exit 91
fi
printf '%s\n' "${TEST_SOPS_OUT:-}"
EOF
chmod 0755 "$tmp/bin/sops"

# Stub headless review CLI.
cat > "$tmp/bin/claude-stub" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

state_dir="${TEST_STATE_DIR:?}"
count=0
if [[ -f "$state_dir/claude.count" ]]; then
  count="$(cat "$state_dir/claude.count")"
fi
count=$((count + 1))
printf '%s\n' "$count" > "$state_dir/claude.count"

: > "$state_dir/claude.argv"
for a in "$@"; do
  printf '<%s>\n' "$a" >> "$state_dir/claude.argv"
done
cat > "$state_dir/claude.stdin"

case "${TEST_CLAUDE_MODE:-ok}" in
  ok)
    printf 'Summary: adds greeting lines to hello.txt.\nRisks: none observed.\nVERDICT: take in\n'
    ;;
  fail)
    echo "simulated failure" >&2
    exit 1
    ;;
  empty)
    exit 0
    ;;
  *)
    echo "unknown TEST_CLAUDE_MODE: ${TEST_CLAUDE_MODE}" >&2
    exit 90
    ;;
esac
EOF
chmod 0755 "$tmp/bin/claude-stub"

export PATH="$tmp/bin:$PATH"
export TEST_STATE_DIR="$tmp/state"
export TEST_FORBID_ARG="$DUMMY_CRED"
export TEST_SOPS_OUT="$DUMMY_CRED"

PASS=0
fail() {
  echo "FAIL: $*" >&2
  exit 1
}
pass() {
  PASS=$((PASS + 1))
  echo "PASS: $*"
}

reset_state() {
  rm -f "$TEST_STATE_DIR/curl.calls" "$TEST_STATE_DIR/posts.jsonl" \
        "$TEST_STATE_DIR/claude.count" "$TEST_STATE_DIR/claude.argv" \
        "$TEST_STATE_DIR/claude.stdin"
  printf '{"default_branch":"main"}\n' > "$TEST_STATE_DIR/repo.json"
  printf '[]\n' > "$TEST_STATE_DIR/comments.json"
}

write_issue() {
  local state="$1"
  local labels_json="$2"
  local body="$3"
  jq -n --arg state "$state" --argjson labels "$labels_json" --arg body "$body" \
    '{state: $state, labels: $labels, body: $body}' > "$TEST_STATE_DIR/issue.json"
}

base_env=(
  "CFRG_REVIEW_FORGE=$FORGE_URL"
  "CFRG_REVIEW_TOKEN_FILE=$TOKEN_FILE"
  "CFRG_REVIEW_LOCK_DIR=$tmp/locks"
  "CFRG_REVIEW_CLAUDE_BIN=$tmp/bin/claude-stub"
)

expect_exit() {
  local want="$1"
  local desc="$2"
  shift 2
  set +e
  "$@" >"$tmp/out" 2>"$tmp/err"
  local got=$?
  set -e
  if [[ "$got" -ne "$want" ]]; then
    echo "--- stdout ---" >&2
    cat "$tmp/out" >&2
    echo "--- stderr ---" >&2
    cat "$tmp/err" >&2
    fail "$desc (expected exit $want, got $got)"
  fi
}

post_count() {
  if [[ -f "$TEST_STATE_DIR/posts.jsonl" ]]; then
    wc -l < "$TEST_STATE_DIR/posts.jsonl" | tr -d ' '
  else
    echo 0
  fi
}

claude_count() {
  if [[ -f "$TEST_STATE_DIR/claude.count" ]]; then
    cat "$TEST_STATE_DIR/claude.count"
  else
    echo 0
  fi
}

curl_count() {
  if [[ -f "$TEST_STATE_DIR/curl.calls" ]]; then
    wc -l < "$TEST_STATE_DIR/curl.calls" | tr -d ' '
  else
    echo 0
  fi
}

# 1. Invalid repo or notice number -> exit 2
reset_state
expect_exit 2 "missing args" env "${base_env[@]}" "$SUBJECT"
expect_exit 2 "badrepo" env "${base_env[@]}" "$SUBJECT" "badrepo" "42"
expect_exit 2 "traversal repo" env "${base_env[@]}" "$SUBJECT" "../evil/repo" "42"
expect_exit 2 "non-numeric notice" env "${base_env[@]}" "$SUBJECT" "owner/demo" "abc"
expect_exit 2 "too-long notice number" env "${base_env[@]}" "$SUBJECT" "owner/demo#0123456789"
expect_exit 2 "extra hash in arg" env "${base_env[@]}" "$SUBJECT" "owner/demo#bad#1"
pass "1. invalid repo or notice number exits 2"

# 2. Missing/invalid CFRG_REVIEW_FORGE or missing token source -> exit 2
reset_state
expect_exit 2 "unset forge" env -u CFRG_REVIEW_FORGE \
  CFRG_REVIEW_TOKEN_FILE="$TOKEN_FILE" CFRG_REVIEW_LOCK_DIR="$tmp/locks" \
  "$SUBJECT" "$REPO#$NUMBER"
expect_exit 2 "invalid forge scheme" env \
  CFRG_REVIEW_FORGE="ftp://forge.example.invalid" \
  CFRG_REVIEW_TOKEN_FILE="$TOKEN_FILE" CFRG_REVIEW_LOCK_DIR="$tmp/locks" \
  "$SUBJECT" "$REPO#$NUMBER"
expect_exit 2 "missing token source" env -u CFRG_REVIEW_TOKEN_FILE -u CFRG_REVIEW_SECRETS \
  CFRG_REVIEW_FORGE="$FORGE_URL" CFRG_REVIEW_LOCK_DIR="$tmp/locks" \
  "$SUBJECT" "$REPO#$NUMBER"
grep -q "CFRG_REVIEW_TOKEN_FILE" "$tmp/err" || fail "stderr must mention CFRG_REVIEW_TOKEN_FILE"
grep -q "CFRG_REVIEW_SECRETS" "$tmp/err" || fail "stderr must mention CFRG_REVIEW_SECRETS"
expect_exit 2 "empty token file" env \
  CFRG_REVIEW_FORGE="$FORGE_URL" CFRG_REVIEW_TOKEN_FILE="$EMPTY_TOKEN_FILE" \
  CFRG_REVIEW_LOCK_DIR="$tmp/locks" "$SUBJECT" "$REPO#$NUMBER"
pass "2. missing forge or token source exits 2"

# 3. Closed issue or open issue lacking contribution label -> exit 0, zero comments
reset_state
write_issue "closed" '[{"name":"contribution"}]' "<!-- cfrg-contribution origin=$ORIGIN_URL ref=refs/heads/feature sha=$HEAD_SHA -->"
expect_exit 0 "closed issue" env "${base_env[@]}" "$SUBJECT" "$REPO" "$NUMBER"
[[ "$(post_count)" -eq 0 ]] || fail "closed issue must not post comments"
[[ "$(claude_count)" -eq 0 ]] || fail "closed issue must not invoke reviewer"

reset_state
write_issue "open" '[{"name":"bug"}]' "<!-- cfrg-contribution origin=$ORIGIN_URL ref=refs/heads/feature sha=$HEAD_SHA -->"
expect_exit 0 "missing contribution label" env "${base_env[@]}" "$SUBJECT" "$REPO" "$NUMBER"
[[ "$(post_count)" -eq 0 ]] || fail "unlabelled issue must not post comments"
[[ "$(claude_count)" -eq 0 ]] || fail "unlabelled issue must not invoke reviewer"
pass "3. closed or unlabelled issue exits 0 without posting"

# 4. Bad marker cases -> refusal comment, exit 0, reviewer not invoked
bad_bodies=(
  "Just a regular contribution notice with no marker."
  "<!-- cfrg-contribution origin=http://contrib.example.invalid/alice/demo.git ref=refs/heads/feature sha=$HEAD_SHA -->"
  "<!-- cfrg-contribution origin=file:///tmp/local.git ref=refs/heads/feature sha=$HEAD_SHA -->"
  "<!-- cfrg-contribution origin=$ORIGIN_URL ref=heads/feature sha=$HEAD_SHA -->"
  $'<!-- cfrg-contribution origin='"$ORIGIN_URL"$' ref=refs/heads/feature sha='"$HEAD_SHA"$' -->\nTrailing text after marker'
)
for body in "${bad_bodies[@]}"; do
  reset_state
  write_issue "open" '[{"name":"contribution"}]' "$body"
  expect_exit 0 "bad marker" env "${base_env[@]}" "$SUBJECT" "$REPO#$NUMBER"
  [[ "$(post_count)" -eq 1 ]] || fail "bad marker must post exactly one refusal comment"
  [[ "$(claude_count)" -eq 0 ]] || fail "bad marker must not invoke reviewer"
  msg="$(jq -r '.body' "$TEST_STATE_DIR/posts.jsonl")"
  [[ "$msg" == *"Review not run:"* ]] || fail "unexpected refusal comment: $msg"
done
pass "4. missing, non-https, bad-ref, or non-trailing markers post refusal and exit 0"

# 5. Happy path (also verifies trailing slash stripping on CFRG_REVIEW_FORGE)
reset_state
write_issue "open" '[{"name":"contribution"}]' \
  $'Please review this change.\n\n<!-- cfrg-contribution origin='"$ORIGIN_URL"$' ref=refs/heads/feature sha='"$HEAD_SHA"$' -->\n\n'
expect_exit 0 "happy path" env \
  "CFRG_REVIEW_FORGE=$FORGE_URL/" \
  "CFRG_REVIEW_TOKEN_FILE=$TOKEN_FILE" \
  "CFRG_REVIEW_LOCK_DIR=$tmp/locks" \
  "CFRG_REVIEW_CLAUDE_BIN=$tmp/bin/claude-stub" \
  "$SUBJECT" "$REPO#$NUMBER"
[[ "$(claude_count)" -eq 1 ]] || fail "happy path must invoke reviewer once"
grep -Fxq '<--tools>' "$TEST_STATE_DIR/claude.argv" || fail "reviewer missing --tools flag"
grep -A1 -Fx '<--tools>' "$TEST_STATE_DIR/claude.argv" | tail -n 1 | grep -Fxq '<>' \
  || fail "reviewer must receive empty string after --tools"
for section in "COMMITS" "FILES" "DIFF" "added line three with enough content"; do
  grep -Fq "$section" "$TEST_STATE_DIR/claude.stdin" || fail "reviewer stdin missing: $section"
done
[[ "$(post_count)" -eq 1 ]] || fail "happy path must post one comment"
posted="$(jq -r '.body' "$TEST_STATE_DIR/posts.jsonl")"
[[ "$posted" == *"<!-- cfrg-review head=$HEAD_SHA -->"* ]] || fail "posted comment missing head marker"
[[ "$posted" == *"VERDICT: take in"* ]] || fail "posted comment missing review report"
[[ "$posted" == *"cfrg take-in $REPO#$NUMBER"* ]] || fail "posted comment missing take-in command"
pass "5. happy path fetches bare repo, reviews diff-only, and posts report"

# 5b. CFRG_REVIEW_SECRETS fallback via stub sops
reset_state
write_issue "open" '[{"name":"contribution"}]' \
  "<!-- cfrg-contribution origin=$ORIGIN_URL ref=refs/heads/feature sha=$HEAD_SHA -->"
expect_exit 0 "sops fallback" env -u CFRG_REVIEW_TOKEN_FILE \
  "CFRG_REVIEW_FORGE=$FORGE_URL" \
  "CFRG_REVIEW_SECRETS=$SECRETS_FILE" \
  "CFRG_REVIEW_LOCK_DIR=$tmp/locks" \
  "CFRG_REVIEW_CLAUDE_BIN=$tmp/bin/claude-stub" \
  "$SUBJECT" "$REPO" "$NUMBER"
[[ "$(post_count)" -eq 1 ]] || fail "sops fallback must post one comment"
pass "5b. CFRG_REVIEW_SECRETS fallback loads token via sops"

# 6. Idempotency: existing comment with head marker stops rerun
reset_state
write_issue "open" '[{"name":"contribution"}]' \
  "<!-- cfrg-contribution origin=$ORIGIN_URL ref=refs/heads/feature sha=$HEAD_SHA -->"
jq -n --arg body "<!-- cfrg-review head=$HEAD_SHA -->"$'\nAlready reviewed.' '[{body: $body}]' \
  > "$TEST_STATE_DIR/comments.json"
expect_exit 0 "idempotency" env "${base_env[@]}" "$SUBJECT" "$REPO#$NUMBER"
[[ "$(claude_count)" -eq 0 ]] || fail "idempotent run must not invoke reviewer"
[[ "$(post_count)" -eq 0 ]] || fail "idempotent run must not post a comment"
pass "6. already-reviewed commit exits 0 without invoking reviewer"

# 7. Truncation: CFRG_REVIEW_MAX_BYTES caps diff and notes cut/total sizes
reset_state
write_issue "open" '[{"name":"contribution"}]' \
  "<!-- cfrg-contribution origin=$ORIGIN_URL ref=refs/heads/feature sha=$HEAD_SHA -->"
expect_exit 0 "truncation" env "${base_env[@]}" CFRG_REVIEW_MAX_BYTES=20 "$SUBJECT" "$REPO#$NUMBER"
[[ "$(claude_count)" -eq 1 ]] || fail "truncation run must invoke reviewer once"
diff_bytes="$(awk 'found{printf "%s", (n++ ? "\n" : "") $0} /^DIFF$/{found=1}' "$TEST_STATE_DIR/claude.stdin" | wc -c | tr -d ' ')"
[[ "$diff_bytes" -eq 20 ]] || fail "expected truncated diff of 20 bytes, got $diff_bytes"
posted="$(jq -r '.body' "$TEST_STATE_DIR/posts.jsonl")"
expected_cut="The diff was cut at 20 of $FULL_DIFF_BYTES bytes; the rest was NOT reviewed."
[[ "$posted" == *"$expected_cut"* ]] || fail "posted comment missing truncation notice: $expected_cut"
grep -Fq "$expected_cut" "$TEST_STATE_DIR/claude.stdin" || fail "reviewer stdin missing truncation notice"
pass "7. truncation caps diff bytes and reports cut and total sizes"

# 8. Reviewer failure: non-zero exit and empty stdout
for mode in fail empty; do
  reset_state
  write_issue "open" '[{"name":"contribution"}]' \
    "<!-- cfrg-contribution origin=$ORIGIN_URL ref=refs/heads/feature sha=$HEAD_SHA -->"
  expect_exit 1 "reviewer $mode" env "${base_env[@]}" TEST_CLAUDE_MODE="$mode" "$SUBJECT" "$REPO#$NUMBER"
  [[ "$(post_count)" -eq 1 ]] || fail "reviewer $mode must post failure notice"
  posted="$(jq -r '.body' "$TEST_STATE_DIR/posts.jsonl")"
  if [[ "$mode" == "fail" ]]; then
    want_exit="exit 1"
  else
    want_exit="exit 0"
  fi
  [[ "$posted" == *"The automated review failed ($want_exit) for commit \`$HEAD_SHA\`."* ]] \
    || fail "unexpected failure comment for $mode: $posted"
done
pass "8. reviewer non-zero exit and empty output post failure notice and exit 1"

# 9. Lock contention: held flock causes second run to exit 0 without curl or reviewer
reset_state
write_issue "open" '[{"name":"contribution"}]' \
  "<!-- cfrg-contribution origin=$ORIGIN_URL ref=refs/heads/feature sha=$HEAD_SHA -->"
lock_file="$tmp/locks/cfrg-review-owner_demo-42.lock"
exec 8>"$lock_file"
flock -x -n 8 || fail "could not acquire test lock"
expect_exit 0 "lock contention" env "${base_env[@]}" "$SUBJECT" "$REPO#$NUMBER"
exec 8>&-
[[ "$(curl_count)" -eq 0 ]] || fail "locked run must not invoke curl"
[[ "$(claude_count)" -eq 0 ]] || fail "locked run must not invoke reviewer"
[[ "$(post_count)" -eq 0 ]] || fail "locked run must not post comments"
pass "9. lock contention exits 0 without calling curl or reviewer"

echo "OK: $PASS test groups passed"
