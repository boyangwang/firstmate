#!/usr/bin/env bash
# Pins the model-independent PR merge auto-arm decision core (fm-classify-lib.sh:
# status_reported_pr_url + pr_autoarm_url).
#
# The hole this closes: a home detects a PR merge only if its watcher has an
# armed merge poll, which historically existed ONLY when firstmate remembered to
# run fm-pr-check.sh. A harness that never runs it (a secondmate) was
# structurally blind to merges - its clone went stale and stale PRs piled up.
# These pure functions let the watcher arm any reported-but-unarmed PR itself,
# self-healing over already-open PRs, with no reliance on the model.
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(cd "$SCRIPT_DIR/.." && pwd)
# shellcheck source=bin/fm-classify-lib.sh
. "$REPO/bin/fm-classify-lib.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; }
ck()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

URL=https://github.com/my-org/repo.name/pull/37

# --- status_reported_pr_url --------------------------------------------------
printf 'working: implementing\ndone: PR %s checks green\n' "$URL" > "$T/a.status"
ck "extracts the PR URL from a done: PR line" "$(status_reported_pr_url "$T/a.status")" "$URL"

printf 'PR ready for review: %s\n' "$URL" > "$T/b.status"
ck "extracts the PR URL from a PR ready line" "$(status_reported_pr_url "$T/b.status")" "$URL"

printf 'working: nothing to see here\nblocked: waiting on a decision\n' > "$T/c.status"
ck "no PR URL -> empty" "$(status_reported_pr_url "$T/c.status")" ""

ck "missing status file -> empty" "$(status_reported_pr_url "$T/none.status")" ""

# The first reported PR wins (a task reports one PR; guard against a trailing
# reference confusing the arm).
printf 'done: PR %s\nnote: superseded https://github.com/o/r/pull/99\n' "$URL" > "$T/d.status"
ck "first reported PR URL wins" "$(status_reported_pr_url "$T/d.status")" "$URL"

# A pull/0 or non-canonical path is not a PR URL.
printf 'done: PR https://github.com/o/r/pull/0\n' > "$T/e.status"
ck "pull/0 is not accepted" "$(status_reported_pr_url "$T/e.status")" ""

# --- pr_autoarm_url ----------------------------------------------------------
printf 'done: PR %s checks green\n' "$URL" > "$T/s.status"
printf 'window=fm-t\nkind=ship\n' > "$T/s.meta"      # no pr= recorded, no check.sh

ck "reported PR, unarmed -> returns the URL" "$(pr_autoarm_url "$T/s.status" "$T/s.meta" "$T/s.check.sh")" "$URL"

# Already armed via a recorded pr= in meta.
printf 'window=fm-t\nkind=ship\npr=%s\n' "$URL" > "$T/armed-meta.meta"
ck "recorded pr= in meta -> already armed, empty" \
   "$(pr_autoarm_url "$T/s.status" "$T/armed-meta.meta" "$T/s.check.sh")" ""

# Already armed via an existing check.sh (even if meta lacks pr=).
: > "$T/existing.check.sh"
ck "existing check.sh -> already armed, empty" \
   "$(pr_autoarm_url "$T/s.status" "$T/s.meta" "$T/existing.check.sh")" ""

# No PR reported -> nothing to arm.
printf 'working: still going\n' > "$T/nopr.status"
ck "no PR reported -> empty" \
   "$(pr_autoarm_url "$T/nopr.status" "$T/s.meta" "$T/s.check.sh")" ""

# Return code contract: 0 when it prints a URL, 1 otherwise.
pr_autoarm_url "$T/s.status" "$T/s.meta" "$T/s.check.sh" >/dev/null; ck "rc 0 when arming needed" "$?" 0
pr_autoarm_url "$T/nopr.status" "$T/s.meta" "$T/s.check.sh" >/dev/null; ck "rc 1 when nothing to arm" "$?" 1

printf -- '---\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
