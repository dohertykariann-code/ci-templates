#!/usr/bin/env bash
# Runs the workflow's own decision block against a fake `gh`, so the logic under
# test is the text that ships, not a copy of it.
set -uo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
WORKFLOW="${WORKFLOW:-.github/workflows/already-tested.yml}"
awk '/^        run: \|$/{on=1;next} on{sub(/^          /,"");print}' "$WORKFLOW" > "$work/block.sh"
[ -s "$work/block.sh" ] || { echo "could not extract block"; exit 1; }
mkdir "$work/bin"
cat > "$work/bin/gh" <<'G'
#!/usr/bin/env bash
# Serves fixtures through real jq so the --jq filters are exercised too.
url=""; filter=""; name=""
while [ $# -gt 0 ]; do case "$1" in
  api|--method) [ "$1" = --method ] && shift;; --jq) shift; filter=$1;;
  -f) shift; case "$1" in check_name=*) name=${1#check_name=};; esac;;
  *) url=$1;; esac; shift; done
[ "${FAKE_FAIL:-}" != "" ] && case "$url" in *"$FAKE_FAIL"*) exit 1;; esac
case "$url" in
  */pulls) printf '%s' "$PULLS";;
  */git/commits/HEAD1) printf '{"tree":{"sha":"%s"}}' "$HEAD_TREE";;
  */git/commits/MAIN1) printf '{"tree":{"sha":"%s"}}' "$MAIN_TREE";;
  */check-runs) printf '%s' "$CHECKS" | jq -c --arg n "$name" '{check_runs:[.[]|select(.name==$n)]}';;
  *) exit 1;;
esac | jq -r "$filter"
G
chmod +x "$work/bin/gh"
pass=0; fail=0
t() { # name expected ; env set by caller
  : > "$work/out"
  PATH="$work/bin:$PATH" GITHUB_OUTPUT="$work/out" REPO=o/r SHA=MAIN1 bash -e "$work/block.sh" > "$work/log" 2>&1
  got=$(cat "$work/out")
  if [ "$got" = "should_run=$2" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1: got '$got'"; cat "$work/log"; fi
}
base() { export PULLS='[{"merged_at":"x","merge_commit_sha":"MAIN1","head":{"sha":"HEAD1"}}]' HEAD_TREE=T1 MAIN_TREE=T1 REQUIRED_CHECKS=test FAKE_FAIL=""
  export CHECKS='[{"name":"test","app":{"slug":"github-actions"},"started_at":"1","conclusion":"success"},{"name":"guard","app":{"slug":"github-actions"},"started_at":"1","conclusion":"success"}]'; }
base; t "identical tree, check passed -> skip" false
base; REQUIRED_CHECKS=$'test\nguard\n'; t "two checks both passed -> skip" false
base; MAIN_TREE=T2; t "merged code differs -> run" true
base; PULLS='[]'; t "direct push -> run" true
base; PULLS='[{"merged_at":null,"merge_commit_sha":"MAIN1","head":{"sha":"HEAD1"}}]'; t "PR not merged -> run" true
base; PULLS='[{"merged_at":"x","merge_commit_sha":"OTHER","head":{"sha":"HEAD1"}}]'; t "commit only contained in a PR -> run" true
base; CHECKS='[{"name":"test","app":{"slug":"github-actions"},"started_at":"1","conclusion":"failure"},{"name":"test","app":{"slug":"other-app"},"started_at":"2","conclusion":"success"}]'; t "later success from another app ignored -> run" true
base; CHECKS='[{"name":"test","app":{"slug":"github-actions"},"started_at":"1","conclusion":"failure"}]'; t "check failed -> run" true
base; CHECKS='[{"name":"test","app":{"slug":"github-actions"},"started_at":"1","conclusion":"success"},{"name":"test","app":{"slug":"github-actions"},"started_at":"2","conclusion":"failure"}]'; t "latest attempt failed -> run" true
base; CHECKS='[{"name":"test","app":{"slug":"github-actions"},"started_at":"1","conclusion":"skipped"}]'; t "check skipped -> run" true
base; CHECKS='[{"name":"test","app":{"slug":"github-actions"},"started_at":"1","conclusion":null}]'; t "check unfinished -> run" true
base; CHECKS='[]'; t "check never ran -> run" true
base; REQUIRED_CHECKS=$'test\nguard'; CHECKS='[{"name":"test","app":{"slug":"github-actions"},"started_at":"1","conclusion":"success"}]'; t "second check missing -> run" true
base; REQUIRED_CHECKS=" "; t "no checks named -> run" true
for u in pulls git/commits/HEAD1 git/commits/MAIN1 check-runs; do base; FAKE_FAIL=$u; t "API error on $u -> run" true; done
echo "$pass passed, $fail failed"; [ "$fail" = 0 ]
