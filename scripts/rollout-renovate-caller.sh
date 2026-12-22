#!/usr/bin/env bash
set -euo pipefail

# owner/repo | default branch | allowed-commands (chart-lock, or empty)
REPOS='
yama6a/airlock                         | main   |
pontiki-ab/alerts-api                  | main   |
pontiki-ab/alerts-fe                   | main   |
pontiki-ab/bolan-admin-fe              | master |
pontiki-ab/bolan-api                   | main   |
pontiki-ab/bolan-fe                    | master |
pontiki-ab/claudetainer                | main   |
yama6a/codarr                          | main   |
pontiki-ab/gha-status-exporter         | main   |
yama6a/go-glyph-ocr                    | main   |
pontiki-ab/gokit                       | main   |
pontiki-ab/gooodlet-admin-fe           | main   |
pontiki-ab/gooodlet-api                | main   |
pontiki-ab/gooodlet-desktop            | main   |
pontiki-ab/gooodlet-fe                 | main   |
pontiki-ab/longhorn-replica-affinity   | main   |
pontiki-ab/offgrid                     | main   | chart-lock
pontiki-ab/offgrid-private             | main   | chart-lock
pontiki-ab/pgsandbox                   | main   |
yama6a/php-glyph-ocr                   | main   |
pontiki-ab/pi5-k8s-sample-app          | main   |
pontiki-ab/pontiki-website             | main   |
pontiki-ab/praxis                      | main   |
pontiki-ab/reactkit                    | main   |
pontiki-ab/smm-api                     | main   |
pontiki-ab/smm-fe                      | main   |
pontiki-ab/sparfyren-admin-fe          | main   |
pontiki-ab/sparfyren-api               | main   |
pontiki-ab/sparfyren-fe                | main   |
yama6a/subtitle-toolbox-go             | main   |
yama6a/subtitle-toolbox-php            | master |
pontiki-ab/tales-ingest                | main   |
yama6a/tagesschau-reader               | main   |
yama6a/talos-raspberry-pi5             | main   |
pontiki-ab/talos-raspberry-pi5-cluster | main   |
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
  gh api "repos/$repo/contents/$FILE?ref=$branch" --jq '.content' 2> /dev/null | base64 -d || true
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
    printf '%s\n' "$rendered"
    show api -X DELETE "repos/$repo/git/refs/heads/$HEAD_BRANCH"
    show api -X POST "repos/$repo/git/refs" -f "ref=refs/heads/$HEAD_BRANCH" -f "sha=<$branch>"
    show api -X PUT "repos/$repo/contents/$FILE" -f "branch=$HEAD_BRANCH" -f "message=$TITLE" -f 'content=<base64>' -f 'sha=<current>'
    show pr create --repo "$repo" --base "$branch" --head "$HEAD_BRANCH" --title "$TITLE" --body ''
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
    -f "content=$(printf '%s\n' "$rendered" | base64 | tr -d '\n')" \
    -f "sha=$file_sha" > /dev/null
  gh pr create --repo "$repo" --base "$branch" --head "$HEAD_BRANCH" \
    --title "$TITLE" --body ''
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

failed=0
while IFS='|' read -r repo branch allowed; do
  repo=$(trim "$repo")
  if [[ -z $repo ]]; then
    continue
  fi
  branch=$(trim "$branch")
  allowed=$(trim "${allowed-}")

  if [[ $MODE == verify ]]; then
    verify_repo "$repo" "$branch" "$allowed" || failed=1
  else
    apply_repo "$repo" "$branch" "$allowed"
  fi
done <<< "$REPOS"

exit "$failed"
