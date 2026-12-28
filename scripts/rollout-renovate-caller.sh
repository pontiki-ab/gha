#!/usr/bin/env bash
set -euo pipefail

ORG=pontiki-ab

# repo | default branch | allowed-commands (chart-lock, or empty)
REPOS='
alerts-api                  | main   |
alerts-fe                   | main   |
arc-runner                  | main   |
bolan-admin-fe              | master |
bolan-api                   | main   |
bolan-fe                    | master |
claudetainer                | main   |
gha-status-exporter         | main   |
gokit                       | main   |
gooodlet-admin-fe           | main   |
gooodlet-api                | main   |
gooodlet-desktop            | main   |
gooodlet-fe                 | main   |
longhorn-replica-affinity   | main   |
offgrid                     | main   | chart-lock
offgrid-private             | main   | chart-lock
pgsandbox                   | main   |
pi5-k8s-sample-app          | main   |
pontiki-website             | main   |
praxis                      | main   |
reactkit                    | main   |
smm-api                     | main   |
smm-fe                      | main   |
sparfyren-admin-fe          | main   |
sparfyren-api               | main   |
sparfyren-fe                | main   |
tales-corpus                | main   |
tales-ingest                | main   |
talos-raspberry-pi5-cluster | main   |
'

MODE=apply
FILE=.github/workflows/renovate.yaml
HEAD_BRANCH=renovate-caller
TITLE='Sync the Renovate workflow with the gha template'
TEMPLATE=$(dirname "$0")/../templates/renovate.yaml

usage() {
  cat << 'EOF2'
usage: scripts/rollout-renovate-caller.sh [--dry-run | --verify]

  (no flag)   open and auto-merge a PR in every repo whose renovate.yaml differs from the template
  --dry-run   print the rendered file and every write instead of running it
  --verify    print intended vs actual, exit 1 on any mismatch
EOF2
}

trim() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  printf '%s' "$s"
}

show() {
  printf 'gh'
  printf ' %q' "$@"
  printf '\n'
}

# The digest of the newest v2.<n>.0 tag and the tag, as a pinned uses: writes them.
newest_pin() {
  git ls-remote --tags "https://github.com/$ORG/gha.git" 'refs/tags/v2.*.*' \
    | sed -nE 's|^([0-9a-f]{40})\trefs/tags/(v2\.[0-9]+\.[0-9]+)$|\1 # \2|p' \
    | sort -t'#' -k2 -V | tail -n 1
}

render() {
  local allowed=$1
  case $allowed in
    '')
      grep -v '__ALLOWED_COMMANDS__' "$TEMPLATE"
      ;;
    chart-lock)
      # This input, not renovate.json5, is what authorizes the postUpgradeTasks command to run.
      sed "s|__ALLOWED_COMMANDS__|allowed-commands: '[\"^find \\\\\\\\. -name Chart\\\\\\\\.lock -exec sed -i \"]'|" "$TEMPLATE"
      ;;
    *)
      printf 'unknown allowed-commands key: %s\n' "$allowed" >&2
      return 1
      ;;
  esac
}

current() {
  local repo=$1 branch=$2
  # A failed gh api still writes the error body to stdout, so drop it rather than parse it.
  # Renovate bumps the pin with each gha tag, so any pinned v2 tag still matches the template.
  gh api "repos/$repo/contents/$FILE?ref=$branch" --jq '.content' 2> /dev/null | base64 -d \
    | sed -E 's|(pontiki-ab/gha/[^ @]+)@[0-9a-f]{40} # v2\.[0-9]+\.[0-9]+$|\1@__GHA_PIN__|' || true
}

# A library repo requires the release label check, and a caller sync releases nothing.
needs_release_label() {
  local repo=$1 branch=$2
  local checks
  checks=$(gh api "repos/$repo/rules/branches/$branch" \
    --jq '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context')
  grep -qx 'release label' <<< "$checks"
}

apply_repo() {
  local repo=$1 branch=$2 allowed=$3 rendered base_sha file_sha
  rendered=$(render "$allowed")
  if [[ $rendered == "$(current "$repo" "$branch")" ]]; then
    printf '%-36s ok\n' "$repo"
    return 0
  fi
  printf '== %s\n' "$repo"
  if [[ $MODE == dry-run ]]; then
    printf '%s\n' "${rendered//__GHA_PIN__/$PIN}"
    show api -X DELETE "repos/$repo/git/refs/heads/$HEAD_BRANCH"
    show api -X POST "repos/$repo/git/refs" -f "ref=refs/heads/$HEAD_BRANCH" -f "sha=<$branch>"
    show api -X PUT "repos/$repo/contents/$FILE" -f "branch=$HEAD_BRANCH" -f "message=$TITLE" -f 'content=<base64>' -f 'sha=<current>'
    show pr create --repo "$repo" --base "$branch" --head "$HEAD_BRANCH" --title "$TITLE" --body ''
    if needs_release_label "$repo" "$branch"; then
      show pr edit --repo "$repo" "$HEAD_BRANCH" --add-label skip-release
    fi
    show pr merge --repo "$repo" "$HEAD_BRANCH" --squash --auto
    return 0
  fi
  gh api -X DELETE "repos/$repo/git/refs/heads/$HEAD_BRANCH" > /dev/null 2>&1 || true
  base_sha=$(gh api "repos/$repo/git/ref/heads/$branch" --jq '.object.sha')
  gh api -X POST "repos/$repo/git/refs" -f "ref=refs/heads/$HEAD_BRANCH" -f "sha=$base_sha" > /dev/null
  file_sha=$(gh api "repos/$repo/contents/$FILE?ref=$branch" --jq '.sha')
  gh api -X PUT "repos/$repo/contents/$FILE" \
    -f "branch=$HEAD_BRANCH" \
    -f "message=$TITLE" \
    -f "content=$(printf '%s\n' "${rendered//__GHA_PIN__/$PIN}" | base64 | tr -d '\n')" \
    -f "sha=$file_sha" > /dev/null
  gh pr create --repo "$repo" --base "$branch" --head "$HEAD_BRANCH" \
    --title "$TITLE" --body ''
  if needs_release_label "$repo" "$branch"; then
    gh pr edit --repo "$repo" "$HEAD_BRANCH" --add-label skip-release > /dev/null
  fi
  gh pr merge --repo "$repo" "$HEAD_BRANCH" --squash --auto
}

verify_repo() {
  local repo=$1 branch=$2 allowed=$3
  if [[ $(render "$allowed") == "$(current "$repo" "$branch")" ]]; then
    printf '%-36s ok\n' "$repo"
    return 0
  fi
  printf '%-36s %s differs from templates/renovate.yaml\n' "$repo" "$FILE"
  return 1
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

PIN=$(newest_pin)
if [[ -z $PIN ]]; then
  echo 'no v2.<n>.<n> tag found in gha' >&2
  exit 1
fi

failed=0
while IFS='|' read -r repo branch allowed; do
  repo=$(trim "$repo")
  if [[ -z $repo ]]; then
    continue
  fi
  repo=$ORG/$repo
  branch=$(trim "$branch")
  allowed=$(trim "${allowed-}")

  if [[ $MODE == verify ]]; then
    verify_repo "$repo" "$branch" "$allowed" || failed=1
  else
    apply_repo "$repo" "$branch" "$allowed"
  fi
done <<< "$REPOS"

exit "$failed"
