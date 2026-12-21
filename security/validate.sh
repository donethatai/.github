#!/usr/bin/env bash
# Checks security/dismissals.yml: every entry has exactly the known fields, each valid, and no
# alert is listed twice. Prints one GitHub error annotation per problem and exits 1 if any.
# Needs no credentials: the "dismissals" check runs it on pull requests, and the security bot
# runs it before it applies anything. Uses yq (mikefarah, v4) and jq, both on GitHub's runners.
# Usage: security/validate.sh [file]
set -euo pipefail

file="${1:-security/dismissals.yml}"

# An empty file, or one with only comments, is an empty list.
if ! json="$(yq -o=json '. // []' "$file")"; then
  echo "::error file=$file::not valid YAML"
  exit 1
fi

problems="$(jq -r '
  def where: "entry \(.i + 1)" + (if (.e | type) == "object" and (.e.repo | type) == "string"
    and (.e.alert | type) == "number" then " (\(.e.repo)#\(.e.alert))" else "" end);
  def fields: ["repo", "alert", "package", "advisory", "reason", "comment", "added"];
  def reasons: ["fix_started", "inaccurate", "no_bandwidth", "not_used", "tolerable_risk"];
  def is_date: type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$")
    and ((try (strptime("%Y-%m-%d") | mktime | strftime("%Y-%m-%d")) catch "") == .);
  if type != "array" then "the file must be a list of entries"
  else
    (to_entries[] | {i: .key, e: .value} | where as $w | .e
      | if type != "object" then "\($w): not a mapping"
        else
          ((fields - keys)[] | "\($w): missing \(.)"),
          ((keys - fields)[] | "\($w): unknown field \(.)"),
          (select(has("repo") and ((.repo | type) != "string"
            or (.repo | test("^(donethatai|heychristoph)/[A-Za-z0-9._-]+$") | not)))
            | "\($w): repo must be donethatai/<name> or heychristoph/<name>"),
          (select(has("alert") and ((.alert | type) != "number" or .alert < 1 or .alert != (.alert | floor)))
            | "\($w): alert must be a positive whole number"),
          (select(has("package") and ((.package | type) != "string" or .package == ""))
            | "\($w): package must be the alert'"'"'s package name"),
          (select(has("advisory") and ((.advisory | type) != "string"
            or (.advisory | test("^GHSA(-[23456789cfghjmpqrvwx]{4}){3}$") | not)))
            | "\($w): advisory must be a GHSA id like GHSA-xxxx-xxxx-xxxx"),
          (select(has("reason") and ((.reason | type) != "string" or (.reason | IN(reasons[]) | not)))
            | "\($w): reason must be one of \(reasons | join(", "))"),
          (select(has("comment") and ((.comment | type) != "string" or (.comment | gsub("\\s"; "")) == ""
            or (.comment | length) > 280))
            | "\($w): comment must be text of at most 280 characters"),
          (select(has("added") and (.added | is_date | not))
            | "\($w): added must be a date, YYYY-MM-DD")
        end),
    (map(select(type == "object") | "\(.repo)#\(.alert)") | group_by(.)[]
      | select(length > 1) | "\(.[0]) is listed \(length) times")
  end
' <<<"$json")"

if [ -n "$problems" ]; then
  while IFS= read -r line; do echo "::error file=$file::$line"; done <<<"$problems"
  exit 1
fi
echo "$file: $(jq length <<<"$json") dismissals, all valid."
