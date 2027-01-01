#!/usr/bin/env bash
set -euo pipefail

# Sets the merge settings and the required checks of every pontiki-ab repo, and keeps the org
# rulesets that protect their default branches. Personal repos of yama6a use yama6a/repo-settings.

ORG=pontiki-ab
PROPERTY=required-checks

# repo | merge commits | required status check contexts
# Contexts carry spaces and slashes, so fields are pipe-separated, contexts comma-separated.
REPOS='
alerts-api                  | false | go / go
alerts-fe                   | false | node / node
aptus-calendar-sync         | false |
arc-runner                  | false | docker / docker,yaml
bolan-admin-fe              | false | node / node
bolan-api                   | false | go / go
bolan-fe                    | false | node / node,e2e / e2e
claudetainer                | false | go / go,shell,yaml,build-amd64,build-arm64
gha                         | false | yaml,renovate-presets,kubeconform,shell-checks,hadolint,helm-chart-checks
gha-status-exporter         | false | release label,go / go,chart,yaml
gokit                       | false | release label,go / go
gooodlet-admin-fe           | false | node / node
gooodlet-api                | false | go / go
gooodlet-desktop            | false | go,node / node
gooodlet-fe                 | false | node / node
longhorn-replica-affinity   | false | release label,go / go,chart,yaml
offgrid                     | false | ci
offgrid-private             | true  | ci
pgsandbox                   | false | release label,go / go
pi5-k8s-sample-app          | false | go / go
pontiki-website             | false | node / node,links
praxis                      | false | node / node
reactkit                    | false | release label,node / node
smm-api                     | false | go / go
smm-fe                      | false | node / node
sparfyren-admin-fe          | false | node / node
sparfyren-api               | false | go / go
sparfyren-backfill          | false |
sparfyren-fe                | false | node / node,e2e / e2e
tales-corpus                | false | go / go
tales-ingest                | false | ci
talos-raspberry-pi5-cluster | false | shell,yaml
'

MODE=apply
CONTEXTS=()
ROWS=()
NAMES=()
MERGES=()
CHECKS=()

usage() {
  cat << 'EOF2'
usage: scripts/repo-settings.sh [--dry-run | --verify]

  (no flag)   apply the settings in the table at the top of this script
  --dry-run   print every gh api call instead of running the writes
  --verify    read the settings back and print intended vs actual, exit 1 on any mismatch
EOF2
}

trim() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  printf '%s' "$s"
}

split_contexts() {
  local raw=$1 item
  CONTEXTS=()
  while IFS= read -r item; do
    item=$(trim "$item")
    if [[ -n $item ]]; then
      CONTEXTS+=("$item")
    fi
  done <<< "${raw//,/$'\n'}"
}

show() {
  printf 'gh api'
  printf ' %q' "$@"
  printf '\n'
}

api_write() {
  if [[ $MODE == dry-run ]]; then
    show "$@"
    return 0
  fi
  gh api "$@" > /dev/null
}

api_write_json() {
  local json=$1
  shift
  if [[ $MODE == dry-run ]]; then
    show "$@" --input -
    printf '%s\n' "$json"
    return 0
  fi
  printf '%s' "$json" | gh api "$@" --input - > /dev/null
}

cmp_field() {
  if [[ $2 != "$3" ]]; then
    ROWS+=("$(printf '%-36s %-44s %-26s %s' "$REPO" "$1" "$2" "$3")")
  fi
}

report() {
  if [[ ${#ROWS[@]} -eq 0 ]]; then
    printf '%-36s ok\n' "$REPO"
    return 0
  fi
  printf '%s\n' "${ROWS[@]}"
  ROWS=()
  return 1
}

read_table() {
  local repo merge contexts
  while IFS='|' read -r repo merge contexts; do
    repo=$(trim "$repo")
    if [[ -n $repo ]]; then
      NAMES+=("$repo")
      MERGES+=("$(trim "$merge")")
      CHECKS+=("$(trim "$contexts")")
    fi
  done <<< "$REPOS"
}

# Every context in the table, one per line, sorted. Each one gets a property value and a ruleset.
all_contexts() {
  local c
  for c in "${CHECKS[@]}"; do
    split_contexts "$c"
    if [[ ${#CONTEXTS[@]} -gt 0 ]]; then
      printf '%s\n' "${CONTEXTS[@]}"
    fi
  done | LC_ALL=C sort -u
}

merge_commit_repos() {
  local i
  for i in "${!NAMES[@]}"; do
    if [[ ${MERGES[$i]} == true ]]; then
      printf '%s\n' "${NAMES[$i]}"
    fi
  done
}

repo_json() {
  jq -n --argjson merge "$1" '{
    allow_squash_merge: true,
    allow_merge_commit: $merge,
    allow_rebase_merge: false,
    allow_auto_merge: true,
    delete_branch_on_merge: true,
    squash_merge_commit_title: "PR_TITLE",
    squash_merge_commit_message: "BLANK"
  }'
}

property_value_json() {
  jq -n --arg repo "$1" --arg prop "$PROPERTY" --args '{
    repository_names: [$repo],
    properties: [{property_name: $prop, value: (if $ARGS.positional == [] then null else $ARGS.positional end)}]
  }' "${@:2}"
}

schema_json() {
  jq -n --args '{
    value_type: "multi_select",
    required: false,
    description: "Status checks a PR must pass to merge into the default branch. Set by scripts/repo-settings.sh in pontiki-ab/gha.",
    allowed_values: $ARGS.positional,
    values_editable_by: "org_actors"
  }' "$@"
}

# Org admins may bypass, as a classic protection without enforce_admins allowed before.
ruleset_json() {
  local name=$1 conditions=$2 rules=$3
  jq -n --arg name "$name" --argjson cond "$conditions" --argjson rules "$rules" '{
    name: $name,
    target: "branch",
    enforcement: "active",
    bypass_actors: [{actor_id: 1, actor_type: "OrganizationAdmin", bypass_mode: "always"}],
    conditions: ({ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}} + $cond),
    rules: $rules
  }'
}

# One ruleset per line: the base rules for every repo, linear history for every repo without merge
# commits, and one required check per context, for the repos whose property holds it.
desired_rulesets() {
  local context
  ruleset_json 'default branch' \
    '{"repository_name": {"include": ["~ALL"], "exclude": []}}' \
    '[{"type": "deletion"}, {"type": "non_fast_forward"}]' | jq -c .
  ruleset_json 'linear history' \
    "$(merge_commit_repos | jq -R . | jq -s '{repository_name: {include: ["~ALL"], exclude: .}}')" \
    '[{"type": "required_linear_history"}]' | jq -c .
  while IFS= read -r context; do
    ruleset_json "check: $context" \
      "$(jq -n --arg p "$PROPERTY" --arg v "$context" \
        '{repository_property: {include: [{name: $p, property_values: [$v], source: "custom"}], exclude: []}}')" \
      "$(jq -n --arg v "$context" '[{type: "required_status_checks", parameters: {
          strict_required_status_checks_policy: false,
          do_not_enforce_on_create: false,
          required_status_checks: [{context: $v}]}}]')" | jq -c .
  done < <(all_contexts)
}

# The fields a ruleset is compared on. The API adds defaults that the script does not set.
# GitHub stores the OrganizationAdmin bypass with actor_id null, whatever the request sent.
ruleset_shape() {
  jq -S -c '{
    enforcement,
    bypass: [.bypass_actors[] | {actor_type, bypass_mode} + (if .actor_type == "OrganizationAdmin" then {} else {actor_id} end)],
    ref: .conditions.ref_name.include,
    names: (.conditions.repository_name // null | if . then {include, exclude: (.exclude | sort)} else null end),
    property: [.conditions.repository_property.include[]? | {name, property_values}],
    rules: [.rules[] | {type, checks: [.parameters.required_status_checks[]?.context]}]
  }'
}

org_ruleset_ids() {
  gh api --paginate "orgs/$ORG/rulesets" --jq '.[] | [.name, (.id | tostring)] | @tsv'
}

has_classic_protection() {
  gh api "repos/$ORG/$1/branches/$2/protection" --silent > /dev/null 2>&1
}

apply_rulesets() {
  local existing json name id
  existing=$(org_ruleset_ids)
  while IFS= read -r json; do
    name=$(jq -r .name <<< "$json")
    id=$(awk -F'\t' -v n="$name" '$1 == n { print $2 }' <<< "$existing")
    if [[ -n $id ]]; then
      api_write_json "$json" -X PUT "orgs/$ORG/rulesets/$id"
    else
      api_write_json "$json" -X POST "orgs/$ORG/rulesets"
    fi
  done < <(desired_rulesets)
}

# A check that left the table leaves its ruleset behind. Only rulesets named "check: " are the
# script's to delete.
delete_stale_rulesets() {
  local wanted name id
  wanted=$(desired_rulesets | jq -r .name)
  while IFS=$'\t' read -r name id; do
    if [[ $name == 'check: '* ]] && ! grep -qxF "$name" <<< "$wanted"; then
      printf 'stale ruleset %s\n' "$name"
      api_write -X DELETE "orgs/$ORG/rulesets/$id"
    fi
  done < <(org_ruleset_ids)
}

apply_all() {
  local i repo branch current
  # A repo can only hold allowed values, so the schema gains new values before the repos change,
  # and loses old ones after.
  current=$(gh api "orgs/$ORG/properties/schema/$PROPERTY" --jq '.allowed_values[]' 2> /dev/null || true)
  mapfile -t CONTEXTS < <(printf '%s\n%s\n' "$current" "$(all_contexts)" | grep . | LC_ALL=C sort -u)
  api_write_json "$(schema_json "${CONTEXTS[@]}")" -X PUT "orgs/$ORG/properties/schema/$PROPERTY"

  for i in "${!NAMES[@]}"; do
    repo=${NAMES[$i]}
    printf '== %s\n' "$repo"
    api_write_json "$(repo_json "${MERGES[$i]}")" -X PATCH "repos/$ORG/$repo"
    split_contexts "${CHECKS[$i]}"
    api_write_json "$(property_value_json "$repo" "${CONTEXTS[@]}")" -X PATCH "orgs/$ORG/properties/values"
  done

  apply_rulesets

  # The rulesets replace the classic protection, so it goes only once they exist.
  for repo in "${NAMES[@]}"; do
    branch=$(gh api "repos/$ORG/$repo" --jq .default_branch)
    if has_classic_protection "$repo" "$branch"; then
      printf 'classic protection on %s\n' "$repo"
      api_write -X DELETE "repos/$ORG/$repo/branches/$branch/protection"
    fi
  done

  delete_stale_rulesets
  mapfile -t CONTEXTS < <(all_contexts)
  api_write_json "$(schema_json "${CONTEXTS[@]}")" -X PUT "orgs/$ORG/properties/schema/$PROPERTY"
}

verify_repo() {
  local repo=$1 merge=$2 settings branch
  REPO=$repo
  settings=$(gh api "repos/$ORG/$repo")
  cmp_field allow_squash_merge true "$(jq -r '.allow_squash_merge' <<< "$settings")"
  cmp_field allow_merge_commit "$merge" "$(jq -r '.allow_merge_commit' <<< "$settings")"
  cmp_field allow_rebase_merge false "$(jq -r '.allow_rebase_merge' <<< "$settings")"
  cmp_field allow_auto_merge true "$(jq -r '.allow_auto_merge' <<< "$settings")"
  cmp_field delete_branch_on_merge true "$(jq -r '.delete_branch_on_merge' <<< "$settings")"
  cmp_field squash_merge_commit_title PR_TITLE "$(jq -r '.squash_merge_commit_title' <<< "$settings")"
  cmp_field squash_merge_commit_message BLANK "$(jq -r '.squash_merge_commit_message' <<< "$settings")"
  cmp_field "$PROPERTY" "$(printf '%s\n' "${CONTEXTS[@]}" | grep . | LC_ALL=C sort | paste -sd, - | sed 's/^$/none/')" \
    "$(gh api "repos/$ORG/$repo/properties/values" | jq -r --arg p "$PROPERTY" \
      '[.[] | select(.property_name == $p) | .value // [] | if type == "array" then .[] else . end]
        | sort | join(",") | if . == "" then "none" else . end')"
  branch=$(jq -r .default_branch <<< "$settings")
  if has_classic_protection "$repo" "$branch"; then
    cmp_field 'classic branch protection' none present
  fi
  report
}

verify_org() {
  local existing wanted json name id want got failed=0
  REPO="org $ORG"
  existing=$(org_ruleset_ids)
  wanted=$(desired_rulesets | jq -r .name)
  while IFS= read -r json; do
    name=$(jq -r .name <<< "$json")
    id=$(awk -F'\t' -v n="$name" '$1 == n { print $2 }' <<< "$existing")
    if [[ -z $id ]]; then
      cmp_field "ruleset $name" present missing
      continue
    fi
    want=$(ruleset_shape <<< "$json")
    got=$(gh api "orgs/$ORG/rulesets/$id" | ruleset_shape)
    if [[ $want != "$got" ]]; then
      cmp_field "ruleset $name" "$want" "$got"
    fi
  done < <(desired_rulesets)
  while IFS=$'\t' read -r name id; do
    if [[ $name == 'check: '* ]] && ! grep -qxF "$name" <<< "$wanted"; then
      cmp_field "ruleset $name" absent present
    fi
  done <<< "$existing"
  cmp_field "$PROPERTY allowed values" "$(all_contexts | paste -sd, -)" \
    "$(gh api "orgs/$ORG/properties/schema/$PROPERTY" --jq '.allowed_values | sort | join(",")' 2> /dev/null || echo none)"
  report || failed=1
  return "$failed"
}

case ${1-} in
  --dry-run) MODE=dry-run ;;
  --verify) MODE=verify ;;
  -h | --help)
    usage
    exit 0
    ;;
  '') ;;
  *)
    usage >&2
    exit 2
    ;;
esac

read_table

if [[ $MODE != verify ]]; then
  apply_all
  exit 0
fi

printf '%-36s %-44s %-26s %s\n' repo setting intended actual
failed=0
verify_org || failed=1
for i in "${!NAMES[@]}"; do
  split_contexts "${CHECKS[$i]}"
  verify_repo "${NAMES[$i]}" "${MERGES[$i]}" || failed=1
done
exit "$failed"
