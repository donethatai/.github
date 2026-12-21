#!/usr/bin/env bash
# The security bot's daily pass, run by .github/workflows/security-bot.yml. For each owner, with
# that owner's installation token of the security bot App, on every repo the App is installed
# on except archived ones:
#   1. turns on Dependabot alerts and Dependabot security updates where they are off;
#   2. on public repos, turns on secret scanning and push protection where they are off
#      (private repos would need a paid plan, so they are left alone);
#   3. applies that repo's entries in security/dismissals.yml. An alert is dismissed only while
#      it is open and its package and advisory match the entry; otherwise the entry is skipped
#      with a warning, so a wrong number never dismisses a different alert.
# A failing repo doesn't stop the others. Writes results.json (what changed, was dismissed or
# skipped, and every error) and the step summary, and exits 1 if anything errored.
#
# Environment: OWNERS (space-separated), TOKEN_<OWNER> per owner (upper case; empty when the
# token couldn't be made), DRY_RUN=true to only report what it would change, and optionally
# DISMISSALS (default security/dismissals.yml) and RESULTS (default results.json).
# Needs gh, jq and yq (mikefarah, v4), all on GitHub's runners.
set -uo pipefail

DISMISSALS="${DISMISSALS:-security/dismissals.yml}"
RESULTS="${RESULTS:-results.json}"
DRY_RUN="${DRY_RUN:-false}"

work="$(mktemp -d)"
events="$work/events.jsonl"
: >"$events"

# One JSON line per event; results.json and the summary are built from them.
event() { # kind, then jq --arg pairs
  local kind="$1"; shift
  jq -cn --arg kind "$kind" "$@" '$ARGS.named' >>"$events"
}
error() { # repo, message
  echo "::error::$1: $2"
  event error --arg repo "$1" --arg message "$2"
}
skipped() { # repo, alert, reason
  echo "::warning::$1 alert $2 skipped: $3"
  event skipped --arg repo "$1" --argjson alert "$2" --arg reason "$3"
}

# gh api with the response body on stdout. On failure, the reason is in $work/err.
api() {
  gh api "$@" 2>"$work/err"
}
last_error() { tr '\n' ' ' <"$work/err" | sed 's/^gh: //; s/ *$//'; }

# HTTP status of a GET, for endpoints that answer 204 or 404.
status_of() {
  gh api -i "$1" 2>"$work/err" | head -1 | awk '{print $2}'
}

write() { # method, path, then gh api arguments; does nothing on a dry run
  if [ "$DRY_RUN" = true ]; then
    echo "Dry run, would: $1 $2"
    return 0
  fi
  api -X "$@" >/dev/null
}

changed() { # repo, setting
  echo "$1: $2"
  event changed --arg repo "$1" --arg setting "$2"
}

dependabot_settings() { # repo
  local repo="$1" code enabled
  code="$(status_of "repos/$repo/vulnerability-alerts")"
  case "$code" in
    204) ;;
    404)
      if write PUT "repos/$repo/vulnerability-alerts"; then
        changed "$repo" "Dependabot alerts enabled"
      else
        error "$repo" "couldn't enable Dependabot alerts: $(last_error)"
        return
      fi ;;
    *) error "$repo" "couldn't read whether Dependabot alerts are on: HTTP ${code:-?} $(last_error)"; return ;;
  esac

  # GitHub answers 404 here when security updates (or alerts, on a dry run) are off.
  if ! enabled="$(api "repos/$repo/automated-security-fixes" --jq .enabled)"; then
    if grep -q 'HTTP 404' "$work/err"; then
      enabled=false
    else
      error "$repo" "couldn't read whether Dependabot security updates are on: $(last_error)"
      return
    fi
  fi
  if [ "$enabled" != true ]; then
    if write PUT "repos/$repo/automated-security-fixes"; then
      changed "$repo" "Dependabot security updates enabled"
    else
      error "$repo" "couldn't enable Dependabot security updates: $(last_error)"
    fi
  fi
}

secret_scanning() { # repo
  local repo="$1" sa body
  if ! sa="$(api "repos/$repo" --jq '.security_and_analysis')"; then
    error "$repo" "couldn't read the repo: $(last_error)"
    return
  fi
  if [ -z "$sa" ] || [ "$sa" = null ]; then
    error "$repo" "security_and_analysis not visible; does the App have Administration read?"
    return
  fi
  body="$(jq -c '
    [("secret_scanning", "secret_scanning_push_protection") as $k
      | select(.[$k].status != "enabled") | {($k): {status: "enabled"}}]
    | if length > 0 then {security_and_analysis: add} else empty end' <<<"$sa")"
  [ -n "$body" ] || return 0
  if write PATCH "repos/$repo" --input - <<<"$body"; then
    jq -r '.security_and_analysis | keys[]' <<<"$body" | while IFS= read -r k; do
      case "$k" in
        secret_scanning) changed "$repo" "secret scanning enabled" ;;
        *) changed "$repo" "push protection enabled" ;;
      esac
    done
  else
    error "$repo" "couldn't enable secret scanning and push protection: $(last_error)"
  fi
}

dismissals() { # repo
  local repo="$1" entry n package advisory reason comment alert state got_package got_advisory
  while IFS= read -r entry; do
    n="$(jq -r .alert <<<"$entry")"
    package="$(jq -r .package <<<"$entry")"
    advisory="$(jq -r .advisory <<<"$entry")"
    reason="$(jq -r .reason <<<"$entry")"
    comment="$(jq -r .comment <<<"$entry")"
    if ! alert="$(api "repos/$repo/dependabot/alerts/$n")"; then
      if grep -q 'HTTP 404' "$work/err"; then
        skipped "$repo" "$n" "no such alert"
      else
        error "$repo" "couldn't read alert $n: $(last_error)"
      fi
      continue
    fi
    state="$(jq -r .state <<<"$alert")"
    got_package="$(jq -r .dependency.package.name <<<"$alert")"
    got_advisory="$(jq -r .security_advisory.ghsa_id <<<"$alert")"
    if [ "$got_package" != "$package" ] || [ "$got_advisory" != "$advisory" ]; then
      skipped "$repo" "$n" "entry says $package $advisory, alert is $got_package $got_advisory"
      continue
    fi
    case "$state" in
      open)
        if write PATCH "repos/$repo/dependabot/alerts/$n" -f state=dismissed \
          -f dismissed_reason="$reason" -f dismissed_comment="$comment"; then
          echo "$repo: dismissed alert $n ($package $advisory, $reason)"
          event dismissed --arg repo "$repo" --argjson alert "$n" --arg package "$package" \
            --arg advisory "$advisory" --arg reason "$reason"
        else
          error "$repo" "couldn't dismiss alert $n: $(last_error)"
        fi ;;
      dismissed) event already_dismissed --arg repo "$repo" --argjson alert "$n" ;;
      *) skipped "$repo" "$n" "alert is $state; remove the entry" ;;
    esac
  done < <(jq -c --arg repo "$repo" '.[] | select(.repo == $repo)' "$work/dismissals.json")
}

owner_pass() { # owner
  local owner="$1" token_var token repo archived disabled visibility
  token_var="TOKEN_${owner^^}"
  token="${!token_var:-}"
  if [ -z "$token" ]; then
    error "$owner" "no installation token; is the App installed on $owner?"
    return
  fi
  export GH_TOKEN="$token"

  if ! api --paginate installation/repositories \
    --jq '.repositories[] | [.full_name, .archived, .disabled, .visibility] | @tsv' >"$work/repos.tsv"; then
    error "$owner" "couldn't list the App's repos: $(last_error)"
    return
  fi
  : >"$work/seen"
  while IFS=$'\t' read -r repo archived disabled visibility; do
    [ "${repo%%/*}" = "$owner" ] || continue
    echo "$repo" >>"$work/seen"
    if [ "$archived" = true ] || [ "$disabled" = true ]; then
      echo "$repo: archived, skipped"
      continue
    fi
    echo "::group::$repo"
    event checked --arg repo "$repo"
    dependabot_settings "$repo"
    [ "$visibility" = public ] && secret_scanning "$repo"
    dismissals "$repo"
    echo "::endgroup::"
  done <"$work/repos.tsv"

  # Entries for repos the App can't see would otherwise be ignored without a word.
  jq -r --arg owner "$owner" '.[] | select(.repo | startswith($owner + "/")) | .repo' \
    "$work/dismissals.json" | sort -u | while IFS= read -r repo; do
    grep -qxF "$repo" "$work/seen" \
      || error "$repo" "has dismissals, but the App can't see the repo (renamed, deleted, or not installed there)"
  done
}

summary() {
  local md="${GITHUB_STEP_SUMMARY:-/dev/null}"
  jq -s --arg dry_run "$DRY_RUN" --arg run_url "${RUN_URL:-}" '
    def of($k): map(select(.kind == $k) | del(.kind));
    {generated_at: (now | todate), run_url: $run_url, dry_run: ($dry_run == "true"),
     repos_checked: (of("checked") | length),
     changed: of("changed"), dismissed: of("dismissed"),
     already_dismissed: of("already_dismissed"), skipped: of("skipped"), errors: of("error")}
  ' "$events" >"$RESULTS"
  jq -r '
    def table($head; $rows): if ($rows | length) == 0 then empty
      else "", "| \($head | join(" | ")) |", "|\($head | map(" --- |") | join(""))", ($rows[] | "| \(join(" | ")) |") end;
    "## Security bot\(if .dry_run then " (dry run: nothing was changed)" else "" end)", "",
    "\(.repos_checked) repos checked: \(.changed | length) settings changed, \(.dismissed | length) alerts dismissed, \(.already_dismissed | length) already dismissed, \(.skipped | length) skipped, \(.errors | length) errors.",
    table(["Repo", "Changed"]; .changed | map([.repo, .setting])),
    table(["Repo", "Dismissed", "Package", "Advisory", "Reason"]; .dismissed | map([.repo, .alert, .package, .advisory, .reason])),
    table(["Repo", "Skipped alert", "Why"]; .skipped | map([.repo, .alert, .reason])),
    table(["Repo", "Error"]; .errors | map([.repo, .message]))
  ' "$RESULTS" | tee -a "$md"
}

main() {
  if ! yq -o=json '. // []' "$DISMISSALS" >"$work/dismissals.json"; then
    error "$DISMISSALS" "not valid YAML"
  else
    for owner in ${OWNERS:?}; do
      owner_pass "$owner"
    done
  fi
  summary
  ! jq -e '.errors | length > 0' "$RESULTS" >/dev/null
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main
fi
