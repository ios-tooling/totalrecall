#!/bin/sh
# Exercises totalrecall-hook.sh against a stub curl: what it posts, prints and exits with.
#
#   sh client/test-hook.sh
#
# Nothing reaches a real server: curl is replaced by a stub that logs its arguments and stdin.

hook="$(cd "$(dirname "$0")" && pwd)/totalrecall-hook.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/totalrecall-test.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
log="$work/curl.log"
: >"$log"

mkdir "$work/bin"
cat >"$work/bin/curl" <<EOF
#!/bin/sh
{ printf 'ARGS %s\n' "\$*"; cat; printf '\n'; } >>"$log"
exit 0
EOF
chmod +x "$work/bin/curl"

PATH="$work/bin:$PATH"
TOTALRECALL_INGEST_TOKEN=test-token
TOTALRECALL_URL=http://127.0.0.1:9
TOTALRECALL_CONFIG=/nonexistent
export PATH TOTALRECALL_INGEST_TOKEN TOTALRECALL_URL TOTALRECALL_CONFIG

failures=0
pass() { printf 'pass: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; failures=$((failures + 1)); }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

# run <name> <event> <agent> <payload>: leaves $status, and stdout/stderr in $work/<name>.out/.err
run() {
  printf '%s' "$4" | sh "$hook" "$2" "$3" >"$work/$1.out" 2>"$work/$1.err"
  status=$?
}

# wait_for_log <text>: up to about 3 s for a background post to land.
wait_for_log() {
  tries=0
  while [ "$tries" -lt 30 ]; do
    grep -qF "$1" "$log" && return 0
    sleep 0.1
    tries=$((tries + 1))
  done
  return 1
}

payload() { printf '{"session_id":"test-session","cwd":"%s","prompt":"%s"}' "$work" "$1"; }

# a. A plain prompt is posted and the turn context is printed.
run plain UserPromptSubmit claude "$(payload "hello world")"
check "plain prompt exits 0" '[ "$status" -eq 0 ]'
check "plain prompt is silent on stderr" '[ ! -s "$work/plain.err" ]'
check "plain prompt prints additionalContext" 'grep -q "\"additionalContext\":\"Total Recall captured this turn" "$work/plain.out"'
check "plain prompt is posted" 'wait_for_log "hello world"'

# b. A prompt holding a secret is not posted and prints nothing. The values are built here
# from a fixed alphabet, so the file holds no literal key and nothing real can match.
varied() { # varied <length>: many distinct characters, so it does not read as a placeholder
  awk -v n="$1" 'BEGIN { a = "aB3cD5eF7gH9iJ2kL4mN6oP8qR1sT0uVwXyZ"; for (i = 0; i < n; i++) printf "%s", substr(a, (i * 7) % length(a) + 1, 1) }'
}
filler="$(varied 60)"
password="$(varied 20)"
blocked() { # blocked <name> <secret>
  marker="marker-$1-$$"
  run "$1" UserPromptSubmit claude "$(payload "$marker use $2")"
  check "$1 exits 0" '[ "$status" -eq 0 ]'
  check "$1 is silent on stderr" '[ ! -s "$work/$1.err" ]'
  check "$1 prints nothing" '[ ! -s "$work/$1.out" ]'
  sleep 1
  check "$1 is not posted" '! grep -qF "$marker" "$log" && ! grep -qF "$2" "$log"'
}
blocked key "sk-ant-""api03-$filler"
blocked connection "postgres://user:$password@db.prod-host.invalid/app"

# A placeholder key is not a secret, so it goes through.
placeholder="sk-ant-""xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
run placeholder UserPromptSubmit claude "$(payload "placeholder $placeholder")"
check "placeholder exits 0" '[ "$status" -eq 0 ]'
check "placeholder is silent on stderr" '[ ! -s "$work/placeholder.err" ]'
check "placeholder prints additionalContext" 'grep -q "additionalContext" "$work/placeholder.out"'
check "placeholder is posted" 'wait_for_log "$placeholder"'

# c. Codex's Stop still answers with {}.
run stop Stop codex '{"session_id":"test-session","cwd":"'"$work"'"}'
check "codex Stop exits 0" '[ "$status" -eq 0 ]'
check "codex Stop is silent on stderr" '[ ! -s "$work/stop.err" ]'
check "codex Stop prints {}" '[ "$(cat "$work/stop.out")" = "{}" ]'
sleep 0.5

if [ "$failures" -eq 0 ]; then
  printf 'all passed\n'
else
  printf '%s failed\n' "$failures"
  exit 1
fi
