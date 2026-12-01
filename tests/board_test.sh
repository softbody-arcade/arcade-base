#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/repo/scripts"
cp scripts/{board,board.conf} "$tmp/repo/scripts"
cd "$tmp/repo"
git init -qb develop
git add scripts
git add --chmod=+x scripts/board
git -c commit.gpgsign=false -c user.name=Tester -c user.email=tester@users.noreply.github.com commit -qm fixture
git -c commit.gpgsign=false -c user.name=Tester -c user.email=tester@users.noreply.github.com commit --allow-empty -qm head
export LOG="$tmp/log" PATH="$tmp:$PATH" LANE=Next ASSIGNED=- BLOCKERS=0
cat > "$tmp/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ -v LANES ]] || LANES='{}'
[[ -v ISSUES ]] || ISSUES='{}'
[[ -v MS_ISSUES ]] || MS_ISSUES='{}'
line=${*//$'\n'/ }
record_state() { printf '%s\n' "$line" >> "$LOG.state"; }
printf '%s\n' "$line" >> "$LOG"
printf '%s\n' "$line" >> "$LOG.all"
api_response() {
  if [[ ${1:-} == --jq ]]; then jq -r "$2"; else cat; fi
}
case "$*" in
  '--version') echo "gh version ${GH_VERSION:-2.106.0}" ;;
  'api users/'*) echo "${OWNER_TYPE:-Organization}" ;;
  'api graphql '*projectsV2*) printf '9\tSoftbody Arcade\n' ;;
  *'select(.name=="Effort")'*) printf 'SIZEFIELD\tSIZEOPTION\n' ;;
  'api graphql '*issueFields\(first*) printf 'FIELD\tOPTION\n' ;;
  'api graphql '*mutation*) echo '{}' ;;
  'api graphql '*latestRelease*)
    jq -n --arg tag "${RELEASE_TAG-v1.2.3}" --argjson draft "${DRAFT:-false}" --argjson pre "${PRERELEASE:-false}" '
      {data:{repository:{latestRelease:(if $tag == "" then null else {tagName:$tag,isDraft:$draft,isPrerelease:$pre} end)}}}' |
      jq -r "${!#}"
    ;;
  'api graphql '*releaseCards*)
    if [[ " $* " == *' --paginate '* ]]; then cat "$RELEASE_CARDS"; else head -n 1 "$RELEASE_CARDS"; fi
    ;;
  'api graphql '*openLinkedPrs*)
    [[ " $* " == *' --paginate '* && "$*" == *'nodes{url state}'* ]] || exit 9
    jq -n --arg prs "${PRS:-}" --arg merged "${MERGED_PRS:-}" '
      def links($urls; $state): [$urls | split(",")[] | select(. != "" and . != "-") | {url: ., state:$state}];
      {data:{repository:{issue:{closedByPullRequestsReferences:{
        nodes:(links($merged; "MERGED") + links($prs; "OPEN"))}}}}}' | jq -r "${!#}"
    ;;
  'api graphql '*includeClosedPrs:true*)
    case " $* " in
      *' issue=4 '*) nodes='[{"merged":false,"mergeCommit":null},{"merged":true,"mergeCommit":{"oid":"merged-sha"}}]' ;;
      *' issue=2 '*|*' issue=5 '*) nodes='[{"merged":true,"mergeCommit":{"oid":"unreleased-sha"}}]' ;;
      *' issue=6 '*) nodes='[{"merged":false,"mergeCommit":null}]' ;;
      *' issue=13 '*) nodes='[{"merged":true,"mergeCommit":{"oid":"merged-sha"}}]' ;;
      *' issue=15 '*) nodes='[{"merged":true,"mergeCommit":null}]' ;;
      *' issue=17 '*) nodes='[{"merged":true,"mergeCommit":{"oid":"missing-sha"}}]' ;;
      *' issue=18 '*) nodes='[{"merged":true,"mergeCommit":{"oid":"merged-sha"}},{"merged":true,"mergeCommit":{"oid":"unreleased-sha"}}]' ;;
      *) nodes='[]' ;;
    esac
    jq -nc --argjson nodes "$nodes" --arg args " $* " '
      ($nodes[:1], (select($args | contains(" --paginate ")) | $nodes[1:] | select(length > 0))) |
      {data:{repository:{issue:{closedByPullRequestsReferences:{nodes:.}}}}}' | jq -r "${!#}"
    ;;
  'api repos/'*'/compare/'*...missing-sha*) echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
  'api repos/'*'/compare/'*...merged-sha*) echo "${MERGED_COMPARISON:-identical}" ;;
  'api repos/'*'/compare/'*...unreleased-sha*)
    if [[ ${COMPARE_FAIL:-} ]]; then echo 'compare failed' >&2; exit 7; fi
    echo ahead
    ;;
  'api repos/'*'/compare/'*) echo "unexpected compare: $*" >&2; exit 9 ;;
  'api repos/'*'/releases/tags/v2.0.0'*)
    jq -n --argjson draft "${DRAFT:-false}" --argjson pre "${PRERELEASE:-false}" '{draft:$draft, prerelease:$pre}' |
      api_response "${@:3}"
    ;;
  'api repos/'*'/releases/tags/'*) echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
  'api graphql '*projectV2*)
    if [[ -n ${DELAY_RECOVERY:-} && -f $LOG.added && ! -f $LOG.slept ]]; then CARD_COUNT=1; fi
    if [[ ${DELAY_RECOVERY:-} == closed && -f $LOG.added && -f $LOG.slept ]]; then STATE=CLOSED; fi
    status=$LANE
    if [[ -n ${DELAY_INBOX:-} ]]; then
      status=-
      if [[ -f $LOG.slept ]]; then status=Inbox; fi
    fi
    jq -n --arg lane "$status" --arg priority "${FIELD-High}" --arg effort "${SIZE-Low}" \
      --arg type "${TYPE-Feature}" --arg state "${STATE:-OPEN}" --arg label "${TAGS:-}" \
      --arg assigned "$ASSIGNED" --arg prs "${PRS:-}" --arg merged "${MERGED_PRS:-}" --argjson blockers "$BLOCKERS" \
      --arg ms_title "${MS_TITLE-1.0.0}" --arg ms_state "${MS_STATE-OPEN}" --arg ms_none "${MS_NONE:-}" \
      --argjson lanes "$LANES" --arg new_issue "${NEW_ISSUE:-}" \
      --arg created "$(if grep -q 'issue create --title Deferred' "$LOG.all"; then echo yes; fi)" \
      --argjson count "${CARD_COUNT:-1}" --argjson others "${OTHER_COUNT:-0}" --arg otherrepo "${OTHER_REPO:-softbody-arcade/other}" --arg owner "${OWNER_TYPE:-Organization}" '
      def nodes($values; key): {nodes: [$values | split(",")[] | select(. != "" and . != "-") | key]};
      {data: {($owner|ascii_downcase): {projectV2: {items: {nodes: [
        {content: null}, {content: {}},
        ((range(1; $count+$others+1), (select($created == "yes" and $new_issue != "") | $new_issue|tonumber | select(. > $count+$others))) as $n | {
          status: ((if $created == "yes" and $new_issue == ($n|tostring) then "Inbox" else ($lanes[($n|tostring)] // $lane) end) | if . == "-" then null else {name: .} end),
          content: {repository: {nameWithOwner: (if $n > $count and $n <= $count+$others then $otherrepo else "softbody-arcade/arcade-base" end)},
            number: $n, title: "Card", state: $state, milestone: (if $ms_none == "1" then null else {title: $ms_title, state: $ms_state} end),
            issueType: (if $type == "-" then null else {name: $type} end),
            issueFieldValues: {nodes: [
              ({field: {name: "Priority"}, name: $priority}, {field: {name: "Effort"}, name: $effort})
              | select(.name != "-")]},
            labels: nodes($label; {name: .}), assignees: nodes($assigned; {login: .}),
            closedByPullRequestsReferences: {nodes: (nodes($merged; {url: .}).nodes + nodes($prs; {url: .}).nodes)[:20]},
            issueDependenciesSummary: {blockedBy: $blockers}}})]}}}}}' | jq -r "${!#}"
    ;;
  'issue view '*--json\ number*) echo '{"number":1,"title":"Card","issueType":{"name":"Feature"},"milestone":{"title":"v1"},"parent":{"number":3},"subIssues":{"nodes":[{"number":4}]},"blockedBy":{"nodes":[{"number":5}]},"closedByPullRequestsReferences":[{"url":"https://example.com/pr"}],"body":"First\nSecond"}' ;;
  'issue view '*--json\ id*) echo "NODE-${3}" ;;
  'issue view '*--json\ parent*) echo "${PARENT-PARENT}" ;;
  'pr view '*headRefOid*) echo "${HEAD_SHA:?}" ;;
  'api --paginate '*'/comments'*)
    jq -n --arg staged "${STAGED-}" --arg other "${OTHER_STAGED-}" \
      --arg comment "${EXISTING_COMMENT-}" --arg author "${COMMENT_AUTHOR:-me}" '
      [($staged | split(",")[] | select(length > 0) | {user:{login:"me"}, author_association:"OWNER", body:("Staged for playtest (#1): " + .)}),
       ($other | select(length > 0) | {user:{login:"peer"}, author_association:"MEMBER", body:("Staged for playtest (#1): " + .)}),
       ($comment | select(length > 0) | {user:{login:$author}, author_association:"COLLABORATOR", body:.})]' | api_response "${@:4}"
    ;;
  'pr comment '*) echo '{}' ;;
  'api user '*) echo me ;;
  'issue view '*--json\ body*) cat "$READY" ;;
  'api --paginate '*'/milestones?state=all&per_page=100'*)
    [[ -z ${MS_LIST_FAIL:-} ]] || exit 7
    endpoint=${3#repos/}; repo_key=${endpoint%%/milestones*}
    milestones=${MILESTONES:-'{"softbody-arcade/arcade-base":[{"number":1,"title":"1.0.0","state":"open"}]}'}
    jq -Rn --argjson data "$milestones" --arg repo "$repo_key" '
      ($data[$repo] // []) + [inputs | split("\t") | select(.[0] == "milestone" and .[1] == $repo)
        | {title:.[2],state:.[3]}] | to_entries | map(.value + {number:(.value.number // (1000+.key))})' < "$LOG.state" | api_response "${@:4}"
    ;;
  'api --paginate '*'/issues?milestone='*)
    endpoint=${3#repos/}; repo_key=${endpoint%%/issues*}; query=${endpoint#*milestone=}; ms_num=${query%%&*}
    pages=$(jq -c --arg key "$repo_key#$ms_num" '.[$key] // []' <<< "$MS_ISSUES")
    count=$(jq 'length' <<< "$pages")
    for ((page=1; page<=count; page++)); do
      [[ ${LIST_FAIL:-} != "$repo_key#$ms_num:$page" ]] || exit 7
      jq -c ".[ $((page-1)) ]" <<< "$pages" | api_response "${@:4}"
    done
    ;;
  'api -X POST repos/'*'/milestones '*)
    endpoint=${4#repos/}; repo_key=${endpoint%/milestones}
    if [[ ${POST_EXISTS:-} == 1 ]]; then
      if [[ ${RACE_NONE:-} != 1 ]]; then printf 'milestone\t%s\t%s\t%s\n' "$repo_key" "${6#title=}" "${RACE_STATE:-open}" >> "$LOG.state"; fi
      echo '{"message":"Validation Failed","errors":[{"resource":"Milestone","code":"already_exists","field":"title"}]}'; echo 'gh: Validation Failed (HTTP 422)' >&2; exit 1
    fi
    if [[ ${POST_FAIL:-} == 1 ]]; then echo 'POST failed' >&2; exit 1; fi
    printf 'milestone\t%s\t%s\topen\n' "$repo_key" "${6#title=}" >> "$LOG.state"
    echo '{}'
    ;;
  'api --paginate '*'/issues?state='*)
    jq -n --arg existing "${EXISTING:-}" --arg author "${CREATOR:-me}" --arg head "$HEAD_SHA" --arg prs "$PRS" '
      [select($existing != "") | {number: ($existing|tonumber), user:{login:$author}, author_association:"MEMBER"}
       + ({type:{name:"Bug"}, body:"Failed in-game check #1"},
          {type:{name:"In-game check"}, body:("Build: " + $head + " (" + $prs + "), work card #1")})]' | api_response "${@:4}"
    ;;
  'api repos/'*'/issues/'*)
    endpoint=${2#repos/}; repo_key=${endpoint%/issues/*}; id=${2##*/}
    touch "$LOG.state"
    edited=$(sed -n "s|^issue edit $id --milestone \([^ ]*\) --repo $repo_key\$|\1|p; s|^issue edit $id --remove-milestone --repo $repo_key\$|__none__|p" "$LOG.state" | tail -n 1)
    milestones=${MILESTONES:-'{"softbody-arcade/arcade-base":[{"number":1,"title":"1.0.0","state":"open"}]}'}
    reads=$(grep -Ec "^api repos/$repo_key/issues/$id( |\$)" "$LOG" || true)
    race= race_closed=
    if [[ $reads -gt ${RACE_AFTER:-2} && ( -z ${RACE_ID:-} || $id == "$RACE_ID" ) ]]; then race=${RACE_MS:-} race_closed=${RACE_CLOSED:-}; fi
    jq -n --arg race "$race" --arg race_closed "$race_closed" --arg id "$id" --arg repo "$repo_key" --arg state "${ISSUE_STATE:-${STATE:-OPEN}}" \
      --arg title "${MS_TITLE-1.0.0}" --arg msstate "${MS_STATE-OPEN}" --arg none "${MS_NONE:-}" \
      --arg edited "$edited" --argjson issues "$ISSUES" --argjson milestones "$milestones" '
      ({state:($state|ascii_downcase), milestone:(if $none == "1" then null else {title:$title,state:($msstate|ascii_downcase)} end)}
       + ($issues[($repo + "#" + $id)] // {})
       | if $edited == "__none__" then .milestone = null elif $edited != "" then .milestone = ([$milestones[$repo][]? | select(.title == $edited)][0] // {title:$edited,state:"open"}) else . end)
      + {id:123} + (if $id == "33" then {pull_request:{url:"https://example.com/pr"}} else {} end)
      | if $race != "" then .milestone = {title:$race,state:"open"} else . end
      | if $race_closed == "1" then .state = "closed" else . end' | api_response "${@:3}"
    ;;
  'pr view '*--json\ body*) echo "${BODY:-}" ;;
  'issue edit '*--milestone*)
    if [[ -n ${EDIT_FAIL:-} && $3 == "$EDIT_FAIL" ]]; then exit 7; fi
    record_state; echo '{}' ;;
  'api repos/'*) echo 123 ;;
  'issue edit '*) record_state; echo '{}' ;;
  'api -X '*|'label create '*|'issue close '*|'pr edit '*) echo '{}' ;;
  'issue create '*) echo "https://github.com/softbody-arcade/arcade-base/issues/${NEW_ISSUE:-1}" ;;
  'project item-edit '*--value\ Done)
    if [[ ${MOVE_FAIL:-} ]]; then echo 'move failed' >&2; exit 7; fi
    echo '{}'
    ;;
  'project item-add '*/issues/22)
    if [[ -n ${DELAY_RECOVERY:-} ]]; then touch "$LOG.added"; rm -f "$LOG.slept"; fi
    if [[ ${ADD_FAIL:-} ]]; then echo 'add failed' >&2; exit 7; fi
    echo '{}'
    ;;
  'issue comment '*|'project item-add '*|'project item-edit '*) echo '{}' ;;
  *) echo "Unexpected gh $*" >&2; exit 9 ;;
esac
STUB
cat > "$tmp/sleep" <<'STUB'
#!/usr/bin/env bash
[[ -n ${DELAY_INBOX:-} || -n ${DELAY_RECOVERY:-} ]] || exit 99
touch "$LOG.slept"
STUB
chmod +x "$tmp/gh" "$tmp/sleep"
expect() {
  local code=$1 pattern=$2 rc=0
  shift 2
  : > "$LOG"
  scripts/board "$@" >"$tmp/out" 2>&1 || rc=$?
  if [[ $rc != "$code" ]] || ( [[ -n $pattern ]] && ! grep -Fq -- "$pattern" "$tmp/out" ); then
    cat "$tmp/out" >&2
    echo "Unexpected result ($rc) for $*" >&2
    exit 1
  fi
}
wrote() { grep -Fq -- "$1" "$LOG"; }
nowrites() {
  if grep -E '^(api (-X|--method) (POST|PATCH|PUT|DELETE)( |$)|api graphql .*query=mutation|label create|project item-|issue (edit|create|close|reopen|comment)|pr (edit|comment))' "$LOG"; then exit 1; fi
}
absent() { if grep -F -- "$1" "$LOG"; then exit 1; fi; }
ordered() {
  local a b
  a=$(grep -Fn -m1 -- "$1" "$LOG" | cut -d: -f1) || exit 1
  b=$(grep -Fn -m1 -- "$2" "$LOG" | cut -d: -f1) || exit 1
  [[ $a -lt $b ]] || exit 1
}
wrote_line() { grep -Eq -- "$1" "$LOG" || exit 1; }
fresh() { rm -f "$LOG.added"; : > "$LOG"; : > "$LOG.all"; : > "$LOG.state"; }
# Stub self-checks: failure injection must fire, a failed edit must not change the modelled milestone,
# a removed milestone must read back as none, and one repo's edit must not touch another repo's issue.
fresh
rc=0; EDIT_FAIL=5 gh issue edit 5 --milestone 1.0.0 --repo softbody-arcade/arcade-base >/dev/null 2>&1 || rc=$?
[[ $rc == 7 ]] || { echo 'Stub: EDIT_FAIL did not fire' >&2; exit 1; }
rc=0; EDIT_FAIL=5 gh issue edit 5 --milestone 9.9.9 --repo softbody-arcade/arcade-base >/dev/null 2>&1 || rc=$?
[[ $rc == 7 ]] || { echo 'Stub: failed edit did not fail' >&2; exit 1; }
[[ $(gh api repos/softbody-arcade/arcade-base/issues/5 --jq .milestone.title) == 1.0.0 ]] || { echo 'Stub: a failed edit changed the milestone' >&2; exit 1; }
gh issue edit 5 --milestone 2.0.0 --repo softbody-arcade/other >/dev/null
[[ $(gh api repos/softbody-arcade/arcade-base/issues/5 --jq .milestone.title) == 1.0.0 ]] || { echo 'Stub: another repo edit leaked' >&2; exit 1; }
gh issue edit 5 --remove-milestone --repo softbody-arcade/arcade-base >/dev/null
[[ $(gh api repos/softbody-arcade/arcade-base/issues/5 --jq '.milestone') == null ]] || { echo 'Stub: remove-milestone not modelled' >&2; exit 1; }
fresh
guard() {
  expect 1 "$@"
  [[ $(cat "$tmp/out") == "$1" ]]
  nowrites
}
fresh
MS_NONE=1 gh api repos/softbody-arcade/arcade-base/issues/1 --jq '.milestone == null' | grep -qx true
ISSUES='{"softbody-arcade/arcade-base#22":{"state":"closed","milestone":null}}' gh api repos/softbody-arcade/arcade-base/issues/22 --jq .state | grep -qx closed
MILESTONES='{"softbody-arcade/arcade-base":[{"number":2,"title":"1.2.0","state":"open"}]}' gh api --paginate 'repos/softbody-arcade/arcade-base/milestones?state=all&per_page=100' --jq '.[].title' | grep -qx 1.2.0
MS_ISSUES='{"softbody-arcade/arcade-base#2":[[{"number":7}],[{"number":8}]]}' gh api --paginate 'repos/softbody-arcade/arcade-base/issues?milestone=2&state=open&per_page=100' --jq '.[].number' > "$tmp/pages"
[[ $(cat "$tmp/pages") == $'7\n8' ]]
fresh
export READY="$tmp/ready"
sections=(Goal Why Scope 'Done when' 'Constraints and known facts' 'Open questions' Links)
for missing in "${sections[@]}"; do
  for section in "${sections[@]}"; do
    [[ $section == "$missing" ]] || echo "## $section"
  done > "$READY"
  guard "Missing sections: ## $missing" move 1 next
done
printf '## %s  \n' "${sections[@]}" > "$READY"
expect 0 '' move 1 next
wrote '--field Status --value Next'
LANE=Review guard 'Requires --staged SHA' move 1 playtest
BLOCKERS=1 guard 'Issue is blocked' start 1 build
ASSIGNED=someone guard 'Already assigned to someone' start 1 design
LANE=Backlog guard 'Start requires Next' start 1 build
guard 'Use start from Next to enter Design or Build' move 1 build
TYPE=- guard 'Set type and priority first' move 1 review
LANE=Playtest guard 'Use board release to move Accepted cards to Done' move 1 done
LANE=Review expect 0 '' move 1 accepted
wrote '--field Status --value Accepted'
LANE=Accepted expect 0 '#1 Card' list accepted
grep -Fxq Accepted "$tmp/out"
STATE=CLOSED LANE=Done TYPE=- FIELD=- SIZE=- expect 0 '' check
[[ ! -s $tmp/out ]]
STATE=CLOSED LANE=Next CARD_COUNT=6 BLOCKERS=1 expect 0 '' check
[[ ! -s $tmp/out ]]
LANE=Accepted TYPE=- FIELD=- SIZE=- expect 0 '' check
[[ ! -s $tmp/out ]]
guard 'Result requires Playtest' result 1 pass
expect 2 'Unknown lane: elsewhere' move 1 elsewhere
expect 0 Card list next
expect 0 '' list backlog
[[ ! -s $tmp/out ]]
LANE=Paused expect 0 Other list
grep -Fxq Other "$tmp/out"
grep -Fq '#1 Card' "$tmp/out"
LANE=- expect 0 Other list
expect 0 '' list
wrote 'milestone{title state}'
expect 0 Card list
wrote 'items(first:50,after:$endCursor)'
wrote 'pageInfo{hasNextPage endCursor}'
expect 0 'Usage:' --help
for route in 'Review or Playtest' 'reopen the issue' 're-stage' 'In-game check' 'Playtest to Backlog' 'move N done'; do
  grep -Fiq -- "$route" "$tmp/out"
done
expect 0 'Usage:' -h
GH_VERSION=2.105.9 expect 2 'requires gh' list
OWNER_TYPE=User expect 0 Card list --all
wrote 'user(login:$owner)'
LANE=Accepted STATE=CLOSED guard 'To rework merged work, reopen #1: the board returns it to Inbox, then triage it again' move 1 build
LANE=Accepted guard '#1 is already open: move it to Inbox with board move 1 inbox, then triage it again' move 1 build
LANE=Accepted MS_NONE=1 expect 0 '' move 1 inbox
wrote '--field Status --value Inbox'
LANE=Inbox guard 'Use start from Next to enter Design or Build' move 1 build
LANE=Review expect 0 '' move 1 build
wrote '--field Status --value Build'
ASSIGNED=peer,me,another expect 0 '' start 1 build
wrote '--field Status --value Build'
ASSIGNED=peer,someone guard 'Already assigned to peer,someone' start 1 build
LANE=Next guard 'Use start to leave Next for active work' move 1 review
LANE=Backlog guard 'Move ready work to Next first' move 1 review
for source in Design Accepted Done; do
  LANE=$source guard 'Final review starts from Build' move 1 review
done
for source in Build Review; do
  LANE=$source expect 0 '' move 1 review
  wrote '--field Status --value Review'
done
LANE=Inbox guard 'Use triage to leave Inbox' move 1 next
TAGS=needs-decision expect 0 '[needs-decision]' waiting --all
LANE=Playtest expect 0 '[awaiting playtest]' waiting
STATE=CLOSED LANE=Playtest TAGS=needs-decision expect 0 '' waiting
[[ ! -s $tmp/out ]]
CARD_COUNT=6 expect 1 'Next holds 6 cards' check
CARD_COUNT=5 OTHER_COUNT=1 expect 1 'Next holds 6 cards' check
CARD_COUNT=5 expect 0 '' check
[[ ! -s $tmp/out ]]
LANE=- guard 'Issue #1 has no board status' start 1 build
expect 2 'Unexpected --staged' move 1 review --staged bad
expect 1 'did not enter Inbox' new feature High Card
! wrote '--field Status' || exit 1
DELAY_INBOX=1 expect 0 '' new feature High Card
diff -u - "$tmp/out" <<'URL'
https://github.com/softbody-arcade/arcade-base/issues/1
Version: 1.0.0 (defaulted)
URL
[[ -f $LOG.slept ]]
order() { [[ $(sed -n 's/.*--field \([^ ]*\) --value .*/\1/p' "$LOG") == Status ]]; }
order
wrote 'issue create --title Card --type Feature'
LANE=Inbox expect 0 '' triage 1 bug Medium
[[ $(cat "$tmp/out") == 'Version: 1.0.0 (kept)' ]]
wrote 'issue edit 1 --type Bug'
wrote 'setIssueFieldValue'
order
LANE=Inbox TYPE=- FIELD=- expect 0 '' check
[[ ! -s $tmp/out ]]
TYPE=- FIELD=- BLOCKERS=1 expect 1 'missing type' check
grep -q 'missing priority' "$tmp/out"
grep -q 'blocked in Next' "$tmp/out"
expect 0 '' start 1 design
wrote '--add-assignee me'
wrote '--field Status --value Design'
LANE=Design expect 0 '' move 1 build
wrote '--field Status --value Build'
expect 0 '' new in-game-check Card
wrote '--type In-game check'
! wrote 'setIssueFieldValue' || exit 1
for source in Backlog Next Design Build Review Playtest Accepted; do
  LANE=$source TYPE=- SIZE=- expect 0 '' triage 1 bug High
  wrote 'issue edit 1 --type Bug'
  wrote 'select(.name=="High")'
  wrote 'select(.name=="Medium")'
  ! wrote 'project item-edit' || exit 1
done
open_versions() {
  jq -nc --args '{"softbody-arcade/arcade-base": ($ARGS.positional | to_entries | map({number:(.key+1),title:.value,state:"open"}))}' -- "$@"
}
earliest_version() {
  fresh
  local expected=$1
  shift
  LANE=Inbox MS_NONE=1 MILESTONES=$(open_versions "$@") expect 0 "Version: $expected (defaulted)" triage 1 task High
  ordered "issue edit 1 --milestone $expected" 'issue edit 1 --type'
}
earliest_version 1.3.0 1.4.0 1.3.0
earliest_version 0.9.0 0.10.0 0.9.0
earliest_version 1.10.0 1.20.0 1.10.0
earliest_version 1.0.0 99999999999999999999.0.0 1.0.0
earliest_version 1.3.0 "\$(touch \"$tmp/pwned\")" Later 1.3.0
earliest_version 1.3.0 0.9 1.3.0
earliest_version 2.0.0 18446744073709551617.0.0 2.0.0
[[ ! -e $tmp/pwned ]]
fresh
LANE=Inbox MS_TITLE=Later MILESTONES=$(open_versions Later 1.3.0) expect 0 'Version: 1.3.0 (defaulted)' triage 1 task High
# A maintainer sets a version between the script's first and second read: an implicit choice never overwrites it,
# an explicit --milestone does, and a card closed meanwhile is left alone.
fresh
LANE=Inbox MS_NONE=1 RACE_MS=1.4.0 MILESTONES=$(open_versions 1.3.0 1.4.0) expect 0 'Version: 1.4.0 (kept)' triage 1 task High
absent 'issue edit 1 --milestone'
fresh
LANE=Inbox MS_NONE=1 RACE_MS=1.4.0 MILESTONES=$(open_versions 1.3.0 1.4.0) expect 0 'Version: 1.3.0 (given)' triage 1 task High --milestone 1.3.0
wrote 'issue edit 1 --milestone 1.3.0'
fresh
LANE=Inbox MS_NONE=1 RACE_CLOSED=1 MILESTONES=$(open_versions 1.3.0) expect 0 '' triage 1 task High
absent 'issue edit 1 --milestone'
if grep -q '^Version:' "$tmp/out"; then echo 'Unexpected Version line for a card closed meanwhile' >&2; exit 1; fi
fresh
LANE=Inbox MS_NONE=1 RACE_CLOSED=1 MILESTONES=$(open_versions 1.3.0) guard 'A closed issue takes no version' triage 1 task High --milestone 1.3.0
fresh
versions=$(open_versions 1.3.0 1.4.0)
MS_TITLE=1.4.0 MILESTONES=$versions expect 0 'Version: 1.4.0 (kept)' triage 1 task High
absent 'issue edit 1 --milestone'
absent 'api -X POST'
MS_TITLE=1.4.0 MILESTONES=$versions expect 0 'Version: 1.9.0 (given)' triage 1 task High Low --milestone 1.9.0
ordered 'api -X POST repos/softbody-arcade/arcade-base/milestones' 'issue edit 1 --milestone 1.9.0'
ordered 'issue edit 1 --milestone 1.9.0' 'issue edit 1 --type'
closed='{"softbody-arcade/arcade-base":[{"number":1,"title":"1.3.0","state":"closed"}]}'
for source in Inbox Backlog; do
  fresh
  LANE=$source MS_TITLE=1.2.0 MS_STATE=CLOSED MILESTONES=$versions expect 0 'Version: 1.3.0 (defaulted)' triage 1 task High
  wrote 'issue edit 1 --milestone 1.3.0'
done
fresh
expect 2 'Invalid version: 01.0.0' triage 1 task High --milestone 01.0.0
nowrites
MILESTONES=$closed guard 'Milestone 1.3.0 is already released' triage 1 task High --milestone 1.3.0
MS_NONE=1 MILESTONES=$closed guard 'No open version milestone: pass --milestone x.y.z or run board milestone 1 x.y.z' triage 1 task High
for source in Accepted Inbox; do
  STATE=CLOSED LANE=$source MS_NONE=1 MILESTONES=$closed expect 0 '' triage 1 task High Low
  [[ ! -s $tmp/out ]]
  wrote 'issue edit 1 --type Task'
  wrote '-f field=FIELD -f option=OPTION'
  wrote '-f field=SIZEFIELD -f option=SIZEOPTION'
  absent 'issue edit 1 --milestone'
  absent 'api -X POST'
  if [[ $source == Inbox ]]; then wrote '--field Status --value Backlog'; else absent 'project item-edit'; fi
done
expect 2 'Unexpected --body-file' triage 1 task High --body-file "$READY"
nowrites
LANE=Inbox MS_STATE=CLOSED guard 'Use triage to leave Inbox' move 1 backlog
LANE=Done MS_NONE=1 guard 'Cannot triage a Done card' triage 1 task High --milestone 1.9.0
STATE=CLOSED LANE=Accepted MS_NONE=1 guard 'A closed issue takes no version' triage 1 task High --milestone 1.9.0
fresh
OWNER_TYPE=Bogus expect 0 '' milestone 1 1.2.0
wrote 'issue edit 1 --milestone 1.2.0'
fresh
for first in body milestone; do
  fresh
  if [[ $first == body ]]; then opts=(--body-file "$READY" --milestone 1.3.0)
  else opts=(--milestone 1.3.0 --body-file "$READY"); fi
  LANE=Inbox expect 0 'Version: 1.3.0 (given)' new task High Medium T "${opts[@]}"
  wrote_line 'issue create.*--title T.*--milestone 1[.]3[.]0'
  wrote "issue create --title T --type Task --body-file $READY"
  ordered 'api -X POST repos/softbody-arcade/arcade-base/milestones' 'issue create'
done
fresh
for option in --milestone --body-file; do
  val=1.3.0
  if [[ $option == --body-file ]]; then val=$READY; fi
  if [[ $option == --body-file ]]; then missing='Expected --body-file F'; else missing='Expected --milestone x.y.z'; fi
  expect 2 "Duplicate $option" new task T "$option" "$val" "$option" "$val"
  nowrites
  expect 2 "$missing" new task T "$option"
  nowrites
  expect 2 'Unexpected argument: T' new task High "$option" "$val" T
  nowrites
  expect 2 "$missing" new task "$option"
  nowrites
done
expect 2 'Invalid version: 01.0.0' new task T --milestone 01.0.0
nowrites
MILESTONES=$closed guard 'Milestone 1.3.0 is already released' new task T --milestone 1.3.0
LANE=Inbox MILESTONES=$versions expect 0 'Version: 1.3.0 (defaulted)' new task High T
wrote_line 'issue create.*--title T.*--milestone 1[.]3[.]0'
MILESTONES=$closed guard 'No open version milestone: pass --milestone x.y.z' new task High T
absent 'issue create'
MILESTONES=$closed expect 0 '' new task T
absent '--milestone'
[[ $(cat "$tmp/out") == 'https://github.com/softbody-arcade/arcade-base/issues/1' ]]
expect 0 'Version: 1.3.0 (given)' new task T --milestone 1.3.0
wrote_line 'issue create.*--title T.*--milestone 1[.]3[.]0'
expect 0 'triage N TYPE PRIORITY [EFFORT] [--milestone x.y.z]' --help
expect 0 'new TYPE [PRIORITY [EFFORT]] TITLE [--body-file F] [--milestone x.y.z]' --help
version_gate='Set a valid open version first: board milestone 1 x.y.z'
for condition in missing released invalid; do
  (
    case $condition in
      missing) export MS_NONE=1 ;;
      released) export MS_STATE=CLOSED ;;
      invalid) export MS_TITLE=Later ;;
    esac
    LANE=Backlog guard "$version_gate" move 1 next
    LANE=Next guard "$version_gate" start 1 build
    LANE=Build guard "$version_gate" move 1 review
    LANE=Playtest guard "$version_gate" move 1 build
    LANE=Playtest guard "$version_gate" move 1 playtest --staged "$(git rev-parse HEAD)"
  )
done
LANE=Backlog expect 0 '' move 1 next
wrote '--field Status --value Next'
LANE=Next expect 0 '' start 1 build
wrote '--add-assignee me'
LANE=Build expect 0 '' move 1 review
wrote '--field Status --value Review'
STATE=CLOSED MS_NONE=1 LANE=Build expect 0 '' move 1 review
wrote '--field Status --value Review'
LANE=Done guard 'Cannot triage a Done card' triage 1 bug High
LANE=Inbox expect 0 '' new task High Medium 'Low'
wrote 'issue create --title Low --type Task'
wrote 'select(.name=="Effort")'
wrote 'select(.name=="Medium")'
wrote '-f field=SIZEFIELD -f option=SIZEOPTION'
expect 2 'Invalid type: Chore' new Chore Card
! wrote 'issue create' || exit 1
expect 0 '' new bug Card --body-file "$READY"
wrote "issue create --title Card --type Bug --body-file $READY"
expect 2 'Invalid effort: Urgent' new task High Urgent Card
! wrote 'issue create' || exit 1
LANE=Inbox expect 0 '' triage 1 task High Low
wrote '-f field=SIZEFIELD -f option=SIZEOPTION'
LANE=Inbox SIZE=- expect 0 '' triage 1 task Low
wrote 'select(.name=="Medium")'
LANE=Inbox expect 2 'Invalid effort: Urgent' triage 1 task High Urgent
! wrote 'issue edit' || exit 1
MS_NONE=1 expect 0 '' priority 1 High
wrote 'select(.name=="High")'
expect 0 '' priority 1 Urgent
[[ ! -s $tmp/out ]]
wrote 'select(.name=="Priority")'
wrote 'select(.name=="Urgent")'
wrote '-f issue=NODE-1 -f field=FIELD -f option=OPTION'
expect 2 'Invalid priority: Later' priority 1 Later
! wrote 'setIssueFieldValue' || exit 1
MS_NONE=1 expect 0 '' effort 1 Low
wrote 'select(.name=="Low")'
expect 0 '' effort 1 High
wrote 'select(.name=="Effort")'
wrote 'select(.name=="High")'
wrote '-f issue=NODE-1 -f field=SIZEFIELD -f option=SIZEOPTION'
expect 2 'Invalid effort: Urgent' effort 1 Urgent
! wrote 'setIssueFieldValue' || exit 1
SIZE=- guard 'Set effort first' move 1 review
LANE=Inbox SIZE=High expect 0 '' triage 1 task Low
wrote 'select(.name=="High")'
expect 0 '' new task High
wrote 'issue create --title High --type Task'
! wrote 'setIssueFieldValue' || exit 1
SIZE=- expect 1 '#1 missing effort' check
LANE=Inbox SIZE=- expect 0 '' check
[[ ! -s $tmp/out ]]
expect 0 'Card | Feature | High | Low |' list
wrote 'select(.field.name=="Effort")'
expect 0 '#1 Card' show 1
diff -u - "$tmp/out" <<'SHOW'
#1 Card
Type: Feature
Priority: High
Effort: Low
Lane: Next
Milestone: v1
Parent: #3
Sub-issues: #4
Blocked by: #5
Linked PRs: https://example.com/pr

First
Second
SHOW
wrote 'subIssues,blockedBy,closedByPullRequestsReferences'
MS_NONE=1 expect 0 '' parent 1 2
wrote 'addSubIssue'
wrote '-f child=NODE-1 -f par=NODE-2'
PARENT='' guard 'Issue has no parent' unparent 1
MS_NONE=1 expect 0 '' unparent 1
wrote 'removeSubIssue'
expect 2 'Expected x.y.z or none' milestone 1 01.2.3
nowrites
expect 2 'Expected x.y.z or none' milestone 1 Later
nowrites
fresh
MILESTONES='{"softbody-arcade/arcade-base":[]}' expect 0 '' milestone 1 1.2.0
wrote 'api -X POST repos/softbody-arcade/arcade-base/milestones'
wrote 'issue edit 1 --milestone 1.2.0'
ordered 'api -X POST repos/softbody-arcade/arcade-base/milestones' 'issue edit 1 --milestone'
fresh
MILESTONES='{"softbody-arcade/arcade-base":[{"number":1,"title":"1.2.0","state":"closed"}]}' guard 'Milestone 1.2.0 is already released' milestone 1 1.2.0
expect 0 '' milestone 1 1.0.0
absent 'api -X POST'
wrote 'issue edit 1 --milestone 1.0.0'
EDIT_FAIL=1 expect 2 '' milestone 1 1.0.0
fresh
POST_EXISTS=1 MILESTONES='{"softbody-arcade/arcade-base":[]}' expect 0 '' milestone 1 1.2.0
wrote 'issue edit 1 --milestone 1.2.0'
fresh
POST_EXISTS=1 RACE_STATE=closed MILESTONES='{"softbody-arcade/arcade-base":[]}' expect 1 'Milestone 1.2.0 is already released' milestone 1 1.2.0
absent 'issue edit'
fresh
POST_FAIL=1 MILESTONES='{"softbody-arcade/arcade-base":[]}' expect 2 'POST failed' milestone 1 1.2.0
absent 'issue edit'
POST_EXISTS=1 RACE_NONE=1 MILESTONES='{"softbody-arcade/arcade-base":[]}' expect 2 'already_exists' milestone 1 1.2.0
absent 'issue edit'
expect 0 'milestone N x.y.z|none' --help
LANE=Backlog guard 'An open issue outside Inbox needs a version' milestone 1 none
LANE=- guard 'An open issue outside Inbox needs a version' milestone 1 none
CARD_COUNT=0 guard 'An open issue outside Inbox needs a version' milestone 1 none
ISSUE_STATE=closed LANE=Backlog expect 0 '' milestone 1 none
wrote 'issue edit 1 --remove-milestone'
CARD_COUNT=0 STATE=CLOSED expect 0 '' milestone 1 none
wrote 'issue edit 1 --remove-milestone'
LANE=Inbox expect 0 '' milestone 1 none
wrote 'issue edit 1 --remove-milestone'
STATE=CLOSED expect 0 '' milestone 1 none
wrote 'issue edit 1 --remove-milestone'
MS_NONE=1 expect 0 '' block 1 --by 2
wrote 'POST repos/softbody-arcade/arcade-base/issues/1/dependencies/blocked_by -F issue_id=123'
MS_NONE=1 expect 0 '' unblock 1 --by 2
wrote 'DELETE repos/softbody-arcade/arcade-base/issues/1/dependencies/blocked_by/123'
expect 0 '' labels
[[ $(grep -c '^label create ' "$LOG") == 5 ]]
wrote 'label create good first issue --repo softbody-arcade/arcade-base --force --color 7057ff --description Good for newcomers'
wrote 'label create help wanted --repo softbody-arcade/arcade-base --force --color 008672 --description Extra attention is needed'
wrote 'label create accessibility --repo softbody-arcade/arcade-base --force --color f143ab --description Barrier affecting people with disabilities'
wrote 'label create needs-decision --repo softbody-arcade/arcade-base --force --color D93F0B --description Waiting on a maintainer decision'
wrote 'label create needs-playtest --repo softbody-arcade/arcade-base --force --color 5319E7 --description PR changes something a player sees, hears or feels'
printf 'Low: Observe.\nHigh: Keep it.\n' > "$tmp/note"
MS_NONE=1 expect 0 '' decide 1 --file "$tmp/note"
wrote "**Decision ($(date +%F)):**"
export LANE=Review
export PRS=https://github.com/softbody-arcade/arcade-base/pull/42
HEAD_SHA=$(git rev-parse HEAD)
export HEAD_SHA STAGED=$HEAD_SHA
PRS=- guard 'Requires one linked open PR in this repository' move 1 playtest --staged "$HEAD_SHA"
expect 2 'Expected full local commit SHA' move 1 playtest --staged bad
expect 2 'Expected full local commit SHA' move 1 playtest --staged 0000000000000000000000000000000000000000
TYPE='In-game check' expect 2 'Unexpected --staged' move 1 playtest --staged "$HEAD_SHA"
guard 'Staged SHA differs from PR head' move 1 playtest --staged "$(git rev-parse HEAD^)"
expect 0 '' move 1 playtest --staged "$HEAD_SHA"
wrote "Staged for playtest (#1): $HEAD_SHA"
merged_history=$(for id in {1..20}; do printf '%s/%s,' "${PRS%/*}" "$id"; done)
MERGED_PRS=$merged_history expect 0 '' move 1 playtest --staged "$HEAD_SHA"
wrote "pr comment 42 --body Staged for playtest (#1): $HEAD_SHA"
MERGED_PRS=$PRS PRS= guard 'Requires one linked open PR in this repository' move 1 playtest --staged "$HEAD_SHA"
recovery='Use board move 1 build for rework, or board move 1 playtest --staged <full sha> after staging the current linked PR head.'
LANE=Build expect 0 '' move 1 playtest --staged "$HEAD_SHA"
wrote "pr comment 42 --body Staged for playtest (#1): $HEAD_SHA"
LANE=Playtest expect 0 '' result 1 pass --review
ordered "issue comment 1 --body Playtest pass" '/issues/1 --field Status --value Review'
NEW_ISSUE=22 LANE=Playtest expect 0 '' result 1 defer --review --checks-file "$tmp/note"
wrote '/issues/22 --field Status --value Playtest'
ordered "issue comment 1 --body Playtest defer" '/issues/1 --field Status --value Review'
STAGED=other LANE=Playtest guard "PR head differs from staged SHA. $recovery" result 1 pass --review
TYPE='In-game check' LANE=Playtest expect 2 'Review requires a pass or defer on a work card' result 1 pass --review
LANE=Playtest expect 2 'Review requires a pass or defer on a work card' result 1 fail --review
STAGED="$HEAD_SHA,other" LANE=Playtest guard "PR head differs from staged SHA. $recovery" result 1 pass
NEW_ISSUE=22 STAGED="other,$HEAD_SHA" MERGED_PRS=${PRS%/*}/41 LANE=Playtest expect 0 '' result 1 defer --checks-file "$tmp/note"
wrote "Build: $HEAD_SHA ($PRS), work card #1"
STAGED=other LANE=Playtest guard "PR head differs from staged SHA. $recovery" result 1 pass
STAGED= LANE=Playtest guard "No staged comment from me. $recovery" result 1 pass
STAGED= OTHER_STAGED=$HEAD_SHA LANE=Playtest guard "No staged comment from me. $recovery" result 1 pass
OTHER_STAGED=other LANE=Playtest expect 0 '' result 1 pass
wrote "pr comment 42 --body Playtest pass"
for links in '' "$PRS,${PRS%/*}/43"; do
  PRS=$links LANE=Playtest guard "Requires one linked open PR in this repository. $recovery" result 1 pass
  PRS=$links LANE=Playtest expect 0 '' move 1 build
  wrote '--field Status --value Build'
done
LANE=Playtest expect 0 '' move 1 playtest --staged "$HEAD_SHA"
wrote "pr comment 42 --body Staged for playtest (#1): $HEAD_SHA"
MS_NONE=1 LANE=Backlog expect 1 '#1 missing version' check
MS_STATE=CLOSED LANE=Backlog expect 1 '#1 version 1.0.0 is already released' check
for title in '1.0.0; touch pwned' "\$(touch \"$tmp/pwned\")" -; do
  MS_TITLE="$title" LANE=Backlog expect 1 "#1 version \"$title\" is not x.y.z" check
  [[ ! -e pwned && ! -e $tmp/pwned ]]
done
MS_TITLE=Later MS_STATE=CLOSED LANE=Backlog expect 1 '#1 version "Later" is not x.y.z' check
MS_TITLE=$'bogus\nx' MS_STATE=CLOSED LANE=Backlog expect 1 '#1 version "bogus／x" is not x.y.z' check
MS_NONE=1 LANE=Accepted expect 1 '#1 missing version' check
MS_STATE=CLOSED LANE=Inbox expect 0 '' check
MS_NONE=1 STATE=CLOSED LANE=Backlog expect 0 '' check
for source in Inbox Backlog Next; do
  fresh
  TYPE='In-game check' SIZE=- LANE=$source MS_NONE=1 expect 0 '' move 1 playtest
  ordered 'issue edit 1 --milestone' 'setIssueFieldValue'
  ordered 'setIssueFieldValue' '--field Status --value Playtest'
  fresh
  TYPE='In-game check' SIZE=- LANE=$source MS_NONE=1 MILESTONES='{"softbody-arcade/arcade-base":[]}' guard 'No open version milestone: pass --milestone x.y.z or run board milestone 1 x.y.z' move 1 playtest
done
for source in Inbox Backlog Next; do
  fresh
  TYPE='In-game check' STATE=CLOSED LANE=$source MS_NONE=1 MILESTONES='{"softbody-arcade/arcade-base":[]}' expect 0 '' move 1 playtest
  wrote '--field Status --value Playtest'
  absent 'issue edit 1 --milestone'
done
fresh
TYPE='In-game check' SIZE=Low LANE=Backlog MS_NONE=1 expect 0 '' move 1 playtest
ordered 'issue edit 1 --milestone' '--field Status --value Playtest'
LANE=Playtest TYPE='In-game check' expect 0 '' move 1 backlog
wrote '--field Status --value Backlog'
LANE=Playtest expect 1 'Playtest' move 1 backlog
for source in Inbox Backlog Next; do
  TYPE='In-game check' SIZE=- LANE=$source READY=/dev/null expect 0 '' move 1 playtest
  wrote '--field Status --value Playtest'
  wrote 'select(.name=="Medium")'
  ! wrote '--json body' || exit 1
  TYPE='In-game check' FIELD=- LANE=$source guard 'Set type and priority first' move 1 playtest
done
TYPE='In-game check' expect 0 '' move 1 playtest
wrote '--field Status --value Playtest'
export LANE=Playtest
fresh
MS_NONE=1 expect 0 '' result 1 pass
wrote "pr comment 42 --body Playtest pass for #1 at $HEAD_SHA"
failed_version='Set a valid open version before a failed playtest: board milestone 1 x.y.z'
MS_NONE=1 guard "$failed_version" result 1 fail
MS_STATE=CLOSED guard "$failed_version" result 1 fail
MS_TITLE=Later guard "$failed_version" result 1 fail
expect 0 '' result 1 fail
wrote 'pr edit 42'
wrote '--field Status --value Build'
BODY="- [ ] Playtest fail for #1 at $HEAD_SHA" expect 0 '' result 1 fail
! wrote 'pr edit 42' || exit 1
printf 'High: proper line\nmissing priority\n' > "$tmp/invalid"
expect 2 'Expected priority-prefixed check' result 1 defer --checks-file "$tmp/invalid"
! wrote 'issue create' || exit 1
expect 2 'Defer requires --checks-file F' result 1 defer
fresh
CARD_COUNT=22 LANES='{"22":"Inbox"}' SIZE=- EXISTING=22 expect 0 '' result 1 defer --checks-file "$tmp/note"
wrote '-f issue=NODE-22 -f field=SIZEFIELD -f option=SIZEOPTION'
wrote 'select(.name=="Medium")'
! wrote 'issue create' || exit 1
fresh
NEW_ISSUE=22 MILESTONES=$(open_versions 0.9.0 1.0.0) expect 0 'Version: 1.0.0 (kept)' result 1 defer --checks-file "$tmp/note"
wrote_line 'issue create --title Deferred.*--milestone 1[.]0[.]0( |$)'
wrote '--type In-game check'
wrote '-f issue=NODE-22 -f field=FIELD -f option=OPTION'
wrote '- [ ] High: Keep it.'
wrote 'select(.name=="High")'
deferred_report="Playtest defer for #1 at $HEAD_SHA. Deferred to #22"
wrote "pr comment 42 --body $deferred_report"
wrote "issue comment 1 --body $deferred_report"
fresh
NEW_ISSUE=22 MS_NONE=1 MILESTONES=$versions expect 0 'Version: 1.3.0 (defaulted)' result 1 defer --checks-file "$tmp/note"
wrote_line 'issue create --title Deferred.*--milestone 1[.]3[.]0( |$)'
fresh
NEW_ISSUE=22 MS_TITLE=1.4.0 expect 0 '' result 1 defer --checks-file "$tmp/note"
ordered 'api -X POST repos/softbody-arcade/arcade-base/milestones' 'issue create --title Deferred'
wrote_line 'issue create --title Deferred.*--milestone 1[.]4[.]0( |$)'
fresh
no_version='No open version milestone: pass --milestone x.y.z or run board milestone 1 x.y.z'
NEW_ISSUE=22 MS_NONE=1 MILESTONES=$closed guard "$no_version" result 1 defer --checks-file "$tmp/note"
absent 'issue create'

recovered_check() {
  local lane=$1 record=$2
  shift 2
  CARD_COUNT=22 LANES="{\"1\":\"Playtest\",\"22\":\"$lane\"}" \
    ISSUES="{\"softbody-arcade/arcade-base#22\":$record}" EXISTING=22 "$@" result 1 defer --checks-file "$tmp/note"
}
missing='{"state":"open","milestone":null}'
recovery_versions=$(open_versions 0.8.0 1.0.0)
for lane in Playtest Inbox Backlog; do
  for ms in null '{"title":"0.9.0","state":"closed"}' '{"title":"Later","state":"open"}'; do
    fresh
    MILESTONES=$recovery_versions recovered_check "$lane" "{\"state\":\"open\",\"milestone\":$ms}" expect 0 ''
    ordered 'issue edit 22 --milestone 1.0.0' "pr comment 42 --body $deferred_report"
    ordered 'issue edit 22 --milestone 1.0.0' "issue comment 1 --body $deferred_report"
    absent 'issue edit 1 --milestone'
    absent 'issue create'
    if [[ $lane == Playtest ]]; then
      absent 'project item-edit'
    else
      ordered 'issue edit 22 --milestone' '/issues/22 --field Status --value Playtest'
    fi
    if [[ $lane == Backlog || $lane == Inbox ]]; then absent 'setIssueFieldValue'; fi
  done
done
fresh
MS_TITLE=1.4.0 MS_LIST_FAIL=1 recovered_check Playtest '{"state":"open","milestone":{"title":"1.3.0","state":"open"}}' expect 0 ''
absent 'issue edit'
absent 'project item-edit'
wrote "issue comment 1 --body $deferred_report"
fresh
MS_NONE=1 MILESTONES=$closed recovered_check Backlog "$missing" guard "$no_version"
EDIT_FAIL=22 recovered_check Backlog "$missing" expect 2 ''
absent 'pr comment'
absent 'issue comment'
absent 'project item-edit'
fresh
MS_NONE=1 MILESTONES=$closed recovered_check Backlog '{"state":"closed","milestone":null}' expect 0 ''
absent '/milestones'
absent 'issue edit'
absent 'issue create'
absent 'project item-'
absent 'setIssueFieldValue'
wrote "issue comment 1 --body $deferred_report"
valid_check='{"state":"open","milestone":{"title":"1.0.0","state":"open"}}'
fresh
MS_NONE=1 MILESTONES=$closed recovered_check Backlog "$valid_check" expect 0 ''
absent 'issue edit'
absent '/milestones'
wrote '/issues/22 --field Status --value Playtest'
for lane in Inbox Backlog; do
  fresh
  FIELD=- recovered_check "$lane" "$valid_check" expect 0 ''
  wrote '-f issue=NODE-22 -f field=FIELD -f option=OPTION'
  ordered 'setIssueFieldValue' '/issues/22 --field Status --value Playtest'
done
fresh
DELAY_RECOVERY=1 FIELD=Urgent SIZE=High recovered_check Inbox "$valid_check" expect 0 ''
absent 'setIssueFieldValue'
wrote '/issues/22 --field Status --value Playtest'
fresh
DELAY_RECOVERY=closed FIELD=- SIZE=- recovered_check Accepted "$valid_check" expect 0 ''
absent 'setIssueFieldValue'
absent '/issues/22 --field Status'
wrote "issue comment 1 --body $deferred_report"
fresh
EXISTING_COMMENT="$deferred_report"$'\n'"$(<"$tmp/note")" recovered_check Playtest "$valid_check" expect 0 ''
absent 'issue edit'
absent 'project item-edit'
absent 'pr comment'
absent 'issue comment'
fresh
RACE_ID=22 RACE_AFTER=1 RACE_CLOSED=1 MILESTONES=$recovery_versions recovered_check Accepted "$missing" expect 0 ''
absent 'issue edit 22'
absent 'project item-add'
absent '/issues/22 --field Status'
absent 'setIssueFieldValue'
wrote "issue comment 1 --body $deferred_report"
fresh
TYPE='In-game check' STATE=OPEN ISSUE_STATE=closed LANE=Backlog MS_NONE=1 MILESTONES='{"softbody-arcade/arcade-base":[]}' expect 0 '' move 1 playtest
absent 'issue edit 1 --milestone'
wrote '--field Status --value Playtest'
fresh
TYPE='In-game check' STATE=CLOSED ISSUE_STATE=open LANE=Backlog MS_NONE=1 expect 0 '' move 1 playtest
wrote 'issue edit 1 --milestone'
fresh
STATE=CLOSED MS_NONE=1 expect 0 '' result 1 fail
wrote 'pr edit 42'
EXISTING_COMMENT=$'Playtest fail\n' EXISTING=22 TYPE='In-game check' expect 0 '' result 1 fail
! wrote 'issue create' || exit 1
grep -Fxq -- 'project item-add 9 --owner softbody-arcade --url https://github.com/softbody-arcade/arcade-base/issues/22' "$LOG" || exit 1
! wrote 'issue comment' || exit 1
ADD_FAIL=1 EXISTING_COMMENT=$'Playtest fail\n' EXISTING=22 TYPE='In-game check' expect 2 'add failed' result 1 fail
grep -Fxq -- 'project item-add 9 --owner softbody-arcade --url https://github.com/softbody-arcade/arcade-base/issues/22' "$LOG" || exit 1
! wrote 'issue close' || exit 1
EXISTING_COMMENT="Playtest fail for #1 at $HEAD_SHA"$'\n' expect 0 '' result 1 fail
! wrote 'pr comment' || exit 1
! wrote 'issue comment' || exit 1
CREATOR=peer EXISTING=22 COMMENT_AUTHOR=peer EXISTING_COMMENT=$'Playtest fail\n' TYPE='In-game check' expect 0 '' result 1 fail
wrote 'issue create --title Failed check:'
wrote 'issue comment 1 --body Playtest fail'
for result in pass fail; do
  MS_NONE=1 TYPE='In-game check' expect 0 '' result 1 "$result"
  wrote "issue close 1 --repo"
  wrote "issue comment 1 --body Playtest $result"
  if [[ $result == fail ]]; then
    wrote 'issue create --title Failed check:'
    absent '--milestone'
  fi
done
MS_TITLE=1.4.0 NEW_ISSUE=22 TYPE='In-game check' expect 0 '' result 1 fail
wrote_line 'issue create --title Failed check:.*--type Bug .*--milestone 1[.]4[.]0( |$)'
wrote 'project item-add 9 --owner softbody-arcade --url https://github.com/softbody-arcade/arcade-base/issues/22'
absent 'project item-edit'
MS_STATE=CLOSED TYPE='In-game check' expect 0 '' result 1 fail
wrote 'issue create --title Failed check:'
absent '--milestone'
MS_TITLE=Later TYPE='In-game check' expect 0 '' result 1 fail
wrote 'issue create --title Failed check:'
absent '--milestone'
TYPE='In-game check' guard 'Check already deferred' result 1 defer
guard '#33 is a pull request' show 33
guard '#33 is a pull request' decide 33 --file "$tmp/note"
guard '#33 is a pull request' effort 33 Low
guard '#33 is a pull request' priority 33 Low
guard '#33 is a pull request' milestone 33 none
guard '#33 is a pull request' triage 33 Bug High
guard '#33 is a pull request' start 33 build
guard '#33 is a pull request' move 33 review
guard '#33 is a pull request' result 33 pass
guard '#33 is a pull request' parent 33 1
guard '#33 is a pull request' unparent 33
guard '#33 is a pull request' block 33 --by 1
guard '#33 is a pull request' unblock 33 --by 1
guard '#33 is a pull request' parent 1 33
guard '#33 is a pull request' block 1 --by 33
guard '#33 is a pull request' unblock 1 --by 33
export RELEASE_CARDS="$tmp/release-cards"
jq -nc '
  def card($number; $lane; $reason; $type):
    {id: "ITEM-\($number)", updatedAt: "2000-01-01T00:00:00Z", isArchived: false, status: {name: $lane},
     content: {number: $number, state: "CLOSED", stateReason: $reason, issueType: {name: $type},
       updatedAt: "2000-01-01T00:00:00Z", repository: {nameWithOwner: "softbody-arcade/arcade-base"}}};
  {data:{organization:{projectV2:{id:"PROJECT",items:{nodes:[
    card(1; "Accepted"; "NOT_PLANNED"; "Feature"),
    card(2; "Accepted"; "COMPLETED"; "In-game check"),
    card(3; "Accepted"; "COMPLETED"; "Task"),
    card(17; "Accepted"; "COMPLETED"; "Task"),
    card(4; "Accepted"; "COMPLETED"; "Bug"),
    card(5; "Accepted"; "COMPLETED"; "Bug"),
    card(6; "Accepted"; "COMPLETED"; "Task"),
    (card(7; "Done"; "COMPLETED"; "Task") | .updatedAt = (now - 14*86400 - 1 | todateiso8601) | .content.updatedAt = .updatedAt),
    (card(8; "Done"; "COMPLETED"; "Task") | .updatedAt = (now - 13*86400 | todateiso8601)),
    (card(9; "Done"; "COMPLETED"; "Task") | .content.updatedAt = (now - 13*86400 | todateiso8601)),
    (card(10; "Accepted"; "DUPLICATE"; "Task") | .content.repository.nameWithOwner = "softbody-arcade/other"),
    card(11; "Accepted"; "DUPLICATE"; "Task"),
    (card(12; "Done"; "COMPLETED"; "Task") | .isArchived = true),
    (card(13; "Accepted"; null; "Task") | .content.state = "OPEN"),
    (card(14; "Done"; null; "Task") | .content.state = "OPEN"),
    card(15; "Accepted"; "COMPLETED"; "Task"),
    card(16; "Accepted"; null; "Task"),
    card(18; "Accepted"; "COMPLETED"; "Task"),
    {id:"DRAFT", status:{name:"Accepted"}, content:{}},
    {id:"REDACTED", status:{name:"Accepted"}, content:null}
  ]}}}}} | (.data.organization.projectV2.items.nodes |= .[:4]), (.data.organization.projectV2.items.nodes |= .[4:])' > "$RELEASE_CARDS"
expect 0 '#1 moved to Done' release
diff -u - "$tmp/out" <<'RELEASE'
#1 moved to Done
#2 moved to Done
#3 moved to Done
#17 waiting for a release
#4 moved to Done
#5 waiting for a release
#6 has no merged PR
#7 archived
#11 moved to Done
#13 is still open
#15 waiting for a release
#16 has no completion reason or linked PR
#18 waiting for a release
RELEASE
cp "$tmp/out" "$tmp/release-output"
[[ $(grep -c 'project item-edit .* --field Status --value Done' "$LOG") == 5 ]]
wrote 'item=ITEM-7'
[[ $(grep -c 'archiveProjectV2Item' "$LOG") == 1 ]]
wrote '/compare/v1.2.3...merged-sha'
expect 0 '#1 would move to Done' release --dry-run
sed -e 's/ moved to Done$/ would move to Done/' -e 's/ archived$/ would archive/' "$tmp/release-output" > "$tmp/expected-dry-run"
diff -u "$tmp/expected-dry-run" "$tmp/out"
! wrote 'project item-edit' || exit 1
! wrote 'archiveProjectV2Item' || exit 1
MERGED_COMPARISON=behind expect 0 '#4 would move to Done' release v2.0.0 --dry-run
wrote '/compare/v2.0.0...merged-sha'
! wrote 'latestRelease' || exit 1
expect 2 'HTTP 404' release v9.9.9
! wrote 'project item-edit' || exit 1
for flag in DRAFT PRERELEASE; do
  export "$flag=true"
  expect 1 'draft or prerelease' release v2.0.0
  ! wrote 'project item-edit' || exit 1
  ! wrote 'archiveProjectV2Item' || exit 1
  expect 0 'No published release yet' release --dry-run
  grep -qx '#4 waiting for a release' "$tmp/out"
  ! wrote '/compare/' || exit 1
  unset "$flag"
done
RELEASE_TAG= expect 0 'No published release yet' release --dry-run
grep -qx '#1 would move to Done' "$tmp/out"
grep -qx '#4 waiting for a release' "$tmp/out"
! wrote '/compare/' || exit 1
COMPARE_FAIL=1 expect 2 'compare failed' release
! wrote 'project item-edit' || exit 1
! wrote 'archiveProjectV2Item' || exit 1
MOVE_FAIL=1 expect 2 'move failed' release
[[ $(grep -c '^project item-edit ' "$LOG") == 1 ]]
! wrote 'archiveProjectV2Item' || exit 1
(
  repo=softbody-arcade/arcade-base
  export OTHER_REPO=softbody-arcade/other RELEASE_TAG=v1.0.0 MS_STATE=CLOSED
  jq -sc '.[0] as $project | [.[].data.organization.projectV2.items.nodes[]] as $cards |
    $project | .data.organization.projectV2.items.nodes = [
      ($cards[] | select(.content.number == 1)),
      ($cards[] | select(.content.number == 12) | .isArchived = false),
      ($cards[] | select(.content.number == 7 or .content.number == 8) | .content.state = "OPEN" |
        .status.name = (if .content.number == 7 then "Backlog" else "Inbox" end) |
        .content.stateReason = (if .content.number == 8 then "REOPENED" else null end)),
      ($cards[] | select(.content.number == 10) | .content.number = 7)]' "$RELEASE_CARDS" > "$tmp/rollover-cards"
  export RELEASE_CARDS="$tmp/rollover-cards"
  export MILESTONES='{"softbody-arcade/arcade-base":[
    {"number":1,"title":"1.0.0","state":"closed"},{"number":2,"title":"1.2.0","state":"open"},
    {"number":3,"title":"1.10.0","state":"open"},{"number":4,"title":"1.1.0","state":"open"},
    {"number":5,"title":"01.0.1","state":"open"},{"number":6,"title":"Later","state":"closed"},
    {"number":9,"title":"0.8.0","state":"closed","open_issues":0},
    {"number":7,"title":"0.9.0","state":"closed","open_issues":1},{"number":8,"title":"0.10.0","state":"open"}],
    "softbody-arcade/other":[{"number":1,"title":"1.0.0","state":"closed"},{"number":4,"title":"1.1.0","state":"open"}]}'
  export MS_ISSUES='{"softbody-arcade/arcade-base#1":[[{"number":7},{"number":33,"pull_request":{}}],[{"number":8},{"number":9},{"number":10},{"number":11},{"number":15}]],
    "softbody-arcade/arcade-base#6":[[{"number":13}]],"softbody-arcade/arcade-base#7":[[{"number":14}]],
    "softbody-arcade/arcade-base#4":[[{"number":20}]],
    "softbody-arcade/other#1":[[{"number":7},{"number":8},{"number":9}]]}'
  export ISSUES='{"softbody-arcade/arcade-base#10":{"state":"closed"},
    "softbody-arcade/arcade-base#11":{"milestone":{"title":"1.2.0","state":"open"}},
    "softbody-arcade/arcade-base#15":{"milestone":{"title":"1.0.0\n","state":"open"}},
    "softbody-arcade/arcade-base#20":{"milestone":{"title":"1.1.0","state":"open"}},
    "softbody-arcade/arcade-base#14":{"milestone":{"title":"0.9.0","state":"closed"}}}'
  fresh
  expect 0 '#7 moved to 1.1.0' release
  for n in 7 8 9; do grep -Fxq "#$n moved to 1.1.0" "$tmp/out"; done
  grep -Fxq '#14 moved to 0.10.0' "$tmp/out"
  diff -u <(printf 'issue edit %s --milestone 1.1.0 --repo %s\n' 7 "$repo" 8 "$repo" 9 "$repo"
            echo "issue edit 14 --milestone 0.10.0 --repo $repo") <(grep '^issue edit ' "$LOG")
  absent 'api -X POST'
  absent "repos/$OTHER_REPO/"
  absent 'issues?milestone=6&'
  absent 'issues?milestone=9&'
  absent 'issue edit 20'
  ordered 'issues?milestone=7&state=open&per_page=100' 'issue edit 7'
  ordered 'archiveProjectV2Item' 'issue edit 7'
  ordered 'issue edit 7' "api repos/$repo/issues/8"
  fresh
  ISSUES='{"softbody-arcade/arcade-base#7":{"milestone":{"title":"1.0.0","state":"open"}}}' expect 0 '' release
  absent 'issue edit 7 '
  fresh
  RELEASE_TAG= expect 0 '#7 moved to 1.1.0' release
  fresh
  MILESTONES='{"softbody-arcade/arcade-base":[{"number":1,"title":"1.0.0","state":"closed"}]}' MS_ISSUES='{}' expect 0 '' release
  absent 'api -X POST'
  absent 'issue edit'
  fresh
  MS_LIST_FAIL=1 expect 2 '' release
  nowrites
  for failed_page in "$repo#1:2" "$repo#7:1"; do
    LIST_FAIL="$failed_page" expect 2 '' release
    nowrites
  done

  export MILESTONES='{"softbody-arcade/arcade-base":[{"number":1,"title":"1.0.0","state":"closed"},
    {"number":7,"title":"0.9.0","state":"closed"},{"number":2,"title":"0.8.0","state":"open"}]}'
  export MS_ISSUES='{"softbody-arcade/arcade-base#1":[[{"number":7},{"number":8}]],
    "softbody-arcade/arcade-base#7":[[{"number":14}]]}'
  fresh
  expect 0 'Milestone 1.1.0 would be created' release --dry-run
  for n in 7 8 14; do grep -Fxq "#$n would move to 1.1.0" "$tmp/out"; done
  nowrites
  post="api -X POST repos/$repo/milestones"
  EDIT_FAIL=8 expect 2 '#7 moved to 1.1.0' release
  [[ $(grep -Fxc 'Milestone 1.1.0 created' "$tmp/out") == 1 ]]
  [[ $(grep -Fc "$post" "$LOG") == 1 ]]
  ordered 'archiveProjectV2Item' "$post"
  ordered "$post" 'issue edit 7'
  expect 0 '#8 moved to 1.1.0' release
  grep -Fxq '#14 moved to 1.1.0' "$tmp/out"
  absent 'issue edit 7 '
  absent "$post"
  expect 0 '' release
  absent 'issue edit '
  absent "$post"
  fresh
  POST_EXISTS=1 expect 0 '#7 moved to 1.1.0' release
  [[ $(grep -Fc "$post" "$LOG") == 1 ]]
  awk -v post="$post" '/^api --paginate .*milestones[?]state=all/ && attempted {reread=1}
    index($0, post)==1 {attempted=1} /^issue edit / && !reread {exit 1} END {if (!reread) exit 1}' "$LOG"
  for n in 7 8 14; do grep -Fxq "issue edit $n --milestone 1.1.0 --repo $repo" "$LOG"; done
  export MS_ISSUES='{"softbody-arcade/arcade-base#1":[[{"number":7}]]}'
  for pair in '99999999999999999999.9.0 99999999999999999999.10.0' '1.99999999999999999999.0 1.100000000000000000000.0'; do
    read -r highest target <<< "$pair"
    fresh
    MILESTONES=$(jq -nc --arg repo "$repo" --arg highest "$highest" '{($repo):[
      {number:1,title:"1.0.0",state:"closed"},{number:2,title:$highest,state:"closed",open_issues:0}]}')
    expect 0 "Milestone $target created" release
    grep -Fxq "issue edit 7 --milestone $target --repo $repo" "$LOG"
  done
  expect 0 'rolls' --help
)
other="$tmp/other"
git init -qb develop "$other"
if (cd "$other" && "$tmp/repo/scripts/board" labels) >"$tmp/out" 2>&1; then exit 1; else rc=$?; fi
[[ $rc == 1 && $(cat "$tmp/out") == 'Run the board script from its own checkout' ]]
git switch -qc feature/test
guard 'Board writes require the develop branch' labels
guard 'Board writes require the develop branch' release
expect 0 '#1 would move to Done' release --dry-run
guard 'Board writes require the develop branch' effort 1 High
guard 'Board writes require the develop branch' priority 1 Low
git switch -q develop
touch untracked
expect 0 '' labels
echo >> scripts/board
guard 'Board writes require a clean checkout' labels
guard 'Board writes require a clean checkout' release
git checkout -q scripts/board
rm -f untracked
game="$tmp/game"
git init -qb develop --separate-git-dir="$tmp/game-admin" "$game"
mkdir -p "$game/scripts"
printf 'repo=softbody-arcade/test-game\nowner=softbody-arcade\ntitle=Softbody Arcade\n' > "$game/scripts/board.conf"
git -C "$game" -c protocol.file.allow=always submodule add -q "$tmp/repo" base
git -C "$game" add scripts
git -C "$game" -c commit.gpgsign=false -c user.name=Tester -c user.email=tester@users.noreply.github.com commit -qm game
: > "$LOG"
(cd "$game" && base/scripts/board labels) >"$tmp/out" 2>&1
grep -q -- 'label create .* --repo softbody-arcade/test-game ' "$LOG" || { cat "$tmp/out" >&2; exit 1; }
! grep -q -- '--repo softbody-arcade/arcade-base' "$LOG" || exit 1
: > "$LOG"
(cd "$tmp/repo" && scripts/board labels) >"$tmp/out" 2>&1
grep -q -- 'label create .* --repo softbody-arcade/arcade-base ' "$LOG" || { cat "$tmp/out" >&2; exit 1; }
git -C "$game/base" -c commit.gpgsign=false -c user.name=Tester -c user.email=tester@users.noreply.github.com commit -q --allow-empty -m moved
if (cd "$game" && base/scripts/board labels) >"$tmp/out" 2>&1; then exit 1; fi
grep -qx 'Board writes require a clean checkout' "$tmp/out" || grep -qx 'Board writes require base/ at its pinned commit' "$tmp/out" || { cat "$tmp/out" >&2; exit 1; }
git -C "$game/base" reset -q --hard HEAD^
echo edit >> "$game/base/scripts/board.conf"
if (cd "$game" && base/scripts/board labels) >"$tmp/out" 2>&1; then exit 1; fi
grep -qx 'Board writes require base/ at its pinned commit' "$tmp/out" || { cat "$tmp/out" >&2; exit 1; }
git -C "$game/base" checkout -q scripts/board.conf
: > "$LOG"
(cd "$game" && OTHER_COUNT=1 OTHER_REPO=softbody-arcade/test-game base/scripts/board list) >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; exit 1; }
grep -q 'softbody-arcade/arcade-base#' "$tmp/out" && { cat "$tmp/out" >&2; exit 1; }
grep -q 'softbody-arcade/test-game#2' "$tmp/out" || { cat "$tmp/out" >&2; exit 1; }
(cd "$tmp/repo" && scripts/board list) >"$tmp/out" 2>&1
grep -q 'softbody-arcade/arcade-base#' "$tmp/out" || { cat "$tmp/out" >&2; exit 1; }
game_writes_to() {
  : > "$LOG"
  (cd "$1" && "$2" labels) >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; return 1; }
  grep -q -- "label create .* --repo $3 " "$LOG" || { cat "$tmp/out" >&2; return 1; }
  ! grep -q -- "--repo softbody-arcade/arcade-base" "$LOG"
}
game_writes_to "$game/scripts" ../base/scripts/board softbody-arcade/test-game
game_writes_to "$game/base" scripts/board softbody-arcade/test-game
ln -s ../base/scripts/board "$game/scripts/board"
git -C "$game" add scripts/board
git -C "$game" -c commit.gpgsign=false -c user.name=Tester -c user.email=tester@users.noreply.github.com commit -qm link
game_writes_to "$game" scripts/board softbody-arcade/test-game
(
  cd "$game"
  fresh
  export MS_STATE=CLOSED
  export MILESTONES='{"softbody-arcade/test-game":[{"number":1,"title":"1.0.0","state":"closed"},{"number":2,"title":"1.1.0","state":"open"}],
    "softbody-arcade/arcade-base":[{"number":1,"title":"1.0.0","state":"closed"},{"number":2,"title":"1.1.0","state":"open"}]}'
  export MS_ISSUES='{"softbody-arcade/test-game#1":[[{"number":7}]],"softbody-arcade/arcade-base#1":[[{"number":7}]]}'
  expect 0 '#7 moved to 1.1.0' release
  grep -Fxq 'issue edit 7 --milestone 1.1.0 --repo softbody-arcade/test-game' "$LOG"
  absent 'repos/softbody-arcade/arcade-base/'
  absent '--repo softbody-arcade/arcade-base'
)
git -C "$game/base" -c commit.gpgsign=false -c user.name=Tester -c user.email=tester@users.noreply.github.com commit -q --allow-empty -m moved
if (cd "$game" && scripts/board labels) >"$tmp/out" 2>&1; then exit 1; fi
grep -qx 'Board writes require base/ at its pinned commit' "$tmp/out" || grep -qx 'Board writes require a clean checkout' "$tmp/out" || { cat "$tmp/out" >&2; exit 1; }
git -C "$game/base" reset -q --hard HEAD^
printf 'repo=softbody-arcade/elsewhere\nowner=softbody-arcade\ntitle=Softbody Arcade\n' > "$game/scripts/board.conf"
git -C "$game" update-index --assume-unchanged scripts/board.conf
game_writes_to "$game" base/scripts/board softbody-arcade/test-game
git -C "$game" update-index --no-assume-unchanged scripts/board.conf
git -C "$game" checkout -q scripts/board.conf
loose="$tmp/loose"
git init -qb develop "$loose"
mkdir -p "$loose/scripts"
cp "$game/scripts/board.conf" "$loose/scripts/board.conf"
git -C "$loose" -c protocol.file.allow=always submodule add -q "$tmp/repo" base
git -C "$loose" -c commit.gpgsign=false -c user.name=Tester -c user.email=tester@users.noreply.github.com commit -qm loose
if (cd "$loose" && base/scripts/board list) >"$tmp/out" 2>&1; then exit 1; fi
grep -qx 'The game has no committed scripts/board.conf' "$tmp/out" || { cat "$tmp/out" >&2; exit 1; }
unrelated="$tmp/unrelated"
git init -qb develop "$unrelated"
if (cd "$unrelated" && "$game/base/scripts/board" list) >"$tmp/out" 2>&1; then exit 1; fi
grep -qx "Run the board script from inside the game's checkout" "$tmp/out" || { cat "$tmp/out" >&2; exit 1; }
(cd "$game" && CDPATH=. base/scripts/board list) >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; exit 1; }
(cd "$tmp/repo" && CDPATH=. scripts/board list) >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; exit 1; }
git -C "$game" add --chmod=+x scripts/board.conf
git -C "$game" -c commit.gpgsign=false -c user.name=Tester -c user.email=tester@users.noreply.github.com commit -qm exec
(cd "$game" && base/scripts/board list) >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; exit 1; }
git -C "$game" switch -qc no-base
git -C "$game" rm -q --cached base
git -C "$game" -c commit.gpgsign=false -c user.name=Tester -c user.email=tester@users.noreply.github.com commit -qm "no base"
if (cd "$game/base" && scripts/board show 1) >"$tmp/out" 2>&1; then exit 1; fi
grep -qx "This base/ isn't part of a game checkout any more; run the board script from arcade-base or from a game whose branch pins base/" "$tmp/out" || { cat "$tmp/out" >&2; exit 1; }
base_git_dir=$(git -C "$game/base" rev-parse --absolute-git-dir)
mv "$base_git_dir" "$tmp/separate-base.git"
printf 'gitdir: %s\n' "$tmp/separate-base.git" > "$game/base/.git"
git config --file "$tmp/separate-base.git/config" core.worktree "$game/base"
git -C "$game" config diff.ignoreSubmodules all
: > "$LOG"
if (cd "$game/base" && scripts/board labels) >"$tmp/out" 2>&1; then exit 1; fi
grep -q "isn't part of a game checkout" "$tmp/out" || { cat "$tmp/out" >&2; exit 1; }
[[ ! -s $LOG ]] || exit 1
git clone -q "$tmp/repo" "$tmp/modules/standalone"
(cd "$tmp/modules/standalone" && scripts/board list) >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; exit 1; }
modules=$(git -C "$tmp/repo" rev-parse --path-format=absolute --git-path modules)
git clone -q "$tmp/repo" "$modules/standalone"
(cd "$modules/standalone" && scripts/board list) >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; exit 1; }
git clone -q "$tmp/repo" "$unrelated/base"
(cd "$unrelated/base" && scripts/board list) >"$tmp/out" 2>&1 || { cat "$tmp/out" >&2; exit 1; }
