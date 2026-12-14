#!/usr/bin/env bash
# Tests for scripts/retry.sh and the docker-build, gh-release and helm-chart-release actions. Run from the repo root.
set -euo pipefail

# shellcheck source=scripts/retry.sh
source scripts/retry.sh

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

fail() {
  echo "FAIL: $*"
  failures=$((failures + 1))
}

sleep() { :; }
export -f sleep

docker_patterns="$RETRY_RATE_LIMIT|$RETRY_REGISTRY_5XX"
logs=.github/testdata/retry
while read -r log pattern want; do
  got=no
  if retry_matches "${!pattern}" "$logs/$log"; then got=yes; fi
  if [ "$got" != "$want" ]; then fail "$log against $pattern: want $want, got $got"; fi
done << 'TABLE'
docker-rate-exceeded.log docker_patterns yes
docker-data-limit.log docker_patterns yes
docker-429.log docker_patterns yes
docker-503.log docker_patterns yes
docker-build-error.log docker_patterns no
gh-500.log RETRY_GH_5XX yes
gh-422.log RETRY_GH_5XX no
gh-403.log RETRY_GH_FORBIDDEN yes
gh-422.log RETRY_GH_FORBIDDEN no
gh-graphql.log RETRY_GH_GRAPHQL yes
gh-422.log RETRY_GH_GRAPHQL no
composer-curl.log RETRY_NETWORK yes
composer-502.log RETRY_NETWORK yes
composer-advisory.log RETRY_NETWORK no
docker-build-error.log RETRY_NETWORK no
helm-push-tag.log RETRY_HELM_PUSH yes
docker-429.log RETRY_HELM_PUSH yes
docker-503.log RETRY_HELM_PUSH yes
helm-push-denied.log RETRY_HELM_PUSH no
TABLE

# flaky prints the log $1 to stderr and exits with $2 on the first $3 calls, then succeeds.
flaky() {
  local n
  n=$(($(cat "$work/calls" 2> /dev/null || echo 0) + 1))
  echo "$n" > "$work/calls"
  if [ "$n" -le "$3" ]; then
    cat "$1" >&2
    return "$2"
  fi
  echo built
}

run_case() {
  local name=$1 waits=$2 log=$3 code=$4 fails=$5 want_code=$6 want_calls=$7 out got_code=0
  rm -f "$work/calls"
  out=$(retry_run "$docker_patterns" "$waits" flaky "$logs/$log" "$code" "$fails" 2> /dev/null) || got_code=$?
  if [ "$got_code" != "$want_code" ]; then fail "$name: exit code $got_code, want $want_code"; fi
  if [ "$(cat "$work/calls")" != "$want_calls" ]; then fail "$name: $(cat "$work/calls") tries, want $want_calls"; fi
  if [ "$want_code" = 0 ] && [ "$out" != built ]; then fail "$name: stdout '$out', want 'built'"; fi
}

run_case "rate limit once, then success" 5 docker-rate-exceeded.log 1 1 0 2
run_case "build error fails at once" 5 docker-build-error.log 7 9 7 1
run_case "rate limit on every try" 5 docker-429.log 1 9 1 2
run_case "three tries on 5xx" "5 15" docker-503.log 1 9 1 3

docker_patterns='' run_case "empty pattern retries a build error" "5 15" docker-build-error.log 7 1 0 2
docker_patterns='' run_case "empty pattern gives up after the last try" "5 15" docker-build-error.log 7 9 7 3

# A fake gh for retry_release_download: it records its arguments and fails the first $GH_FAILS calls.
# shellcheck disable=SC2317,SC2329  # retry_run calls it by name
gh() {
  echo "$*" > "$work/gh-args"
  flaky "$logs/gh-422.log" 1 "$GH_FAILS"
}
download_case() {
  local name=$1 want_code=$3 want_calls=$4 got_code=0
  rm -f "$work/calls"
  GH_FAILS=$2 retry_release_download o/tool v1.2.3 "$work/dl" tool.tar.gz checksums.txt > /dev/null 2>&1 || got_code=$?
  if [ "$got_code" != "$want_code" ]; then fail "release download $name: exit code $got_code, want $want_code"; fi
  if [ "$(cat "$work/calls")" != "$want_calls" ]; then fail "release download $name: $(cat "$work/calls") tries, want $want_calls"; fi
}
download_case "success on the third try" 2 0 3
download_case "three failures" 9 1 3
want_args="release download v1.2.3 --repo o/tool --dir $work/dl --clobber --pattern tool.tar.gz --pattern checksums.txt"
if [ "$(cat "$work/gh-args")" != "$want_args" ]; then fail "release download: gh got '$(cat "$work/gh-args")'"; fi
unset -f gh

if bash -ec 'source scripts/retry.sh; retry_capture "$(mktemp)" false; echo survived' > /dev/null 2>&1; then
  fail "retry_capture: a failed command passed under bash -e without pipefail"
fi

# A fake docker that prints its arguments one per line, to check what build.sh passes.
mkdir -p "$work/bin"
cat > "$work/bin/docker" << 'DOCKER'
#!/usr/bin/env bash
printf '%s\n' "$@"
DOCKER
chmod +x "$work/bin/docker"
builder=https://github.com/o/r/actions/runs/1/attempts/1
build_case() {
  local name=$1 want=$2
  shift 2
  if ! env PATH="$work/bin:$PATH" BUILDER_ID="$builder" "$@" bash .github/actions/docker-build/build.sh \
    | grep -qxF -- "$want"; then
    fail "docker-build $name: no argument $want"
  fi
}
build_case "explicit provenance" "type=provenance,mode=max,builder-id=$builder" PROVENANCE=mode=max
build_case "default provenance, public repo" "type=provenance,mode=max,builder-id=$builder" PRIVATE_REPO=false
build_case "default provenance, private repo" \
  "type=provenance,mode=min,inline-only=true,builder-id=$builder" PRIVATE_REPO=true
build_case "sbom" "type=sbom,disabled=false" SBOM=true
if env PATH="$work/bin:$PATH" LOAD=true bash .github/actions/docker-build/build.sh | grep -q '^type=provenance'; then
  fail "docker-build load: no default provenance with --load"
fi

# A fake gh that keeps its releases in $STATE. SCENARIO picks what the first create does.
cat > "$work/bin/gh" << 'GH'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "$STATE/calls"
case "$1 $2" in
  "release create")
    case "$SCENARIO:$(grep -c '^release create' "$STATE/calls")" in
      draft:1)
        # What a 500 between creating the draft and uploading the first asset leaves behind.
        jq '. + [{"id":101,"draft":true,"name":"7","target_commitish":"abc123","tag_name":"untagged-c1f81ffb6b70202c7e9b"}]' \
          "$STATE/releases" > "$STATE/releases.new"
        mv "$STATE/releases.new" "$STATE/releases"
        echo 'HTTP 500: Internal Server Error (https://api.github.com/repos/o/r/releases)' >&2
        exit 1
        ;;
      published:1 | uploadfail:1)
        touch "$STATE/published"
        echo 'HTTP 502: Bad Gateway (https://uploads.github.com/repos/o/r/releases/1/assets)' >&2
        exit 1
        ;;
      forbidden:1)
        echo 'HTTP 403: Resource not accessible by integration (https://api.github.com/repos/o/r/releases)' >&2
        exit 1
        ;;
      invalid:1)
        echo 'HTTP 422: Validation Failed (https://api.github.com/repos/o/r/releases)' >&2
        exit 1
        ;;
      *) touch "$STATE/published" ;;
    esac
    ;;
  "release view")
    if [ ! -f "$STATE/published" ]; then
      echo 'release not found' >&2
      exit 1
    fi
    ;;
  "release upload")
    if [ "$SCENARIO" = uploadfail ]; then
      echo 'HTTP 422: Validation Failed (https://uploads.github.com/repos/o/r/releases/1/assets)' >&2
      exit 1
    fi
    ;;
  "api --paginate") cat "$STATE/releases" 2> /dev/null || echo '[]' ;;
  "api -X")
    jq --argjson id "${4##*/}" 'map(select(.id != $id))' "$STATE/releases" > "$STATE/releases.new"
    mv "$STATE/releases.new" "$STATE/releases"
    ;;
esac
GH
chmod +x "$work/bin/gh"
touch "$work/app.phar"

release_case() {
  local scenario=$1 want_code=$2 got_code=0
  export STATE="$work/$scenario" SCENARIO=$scenario
  mkdir -p "$STATE"
  PATH="$work/bin:$PATH" GH_REPO=o/r TAG=7 TARGET=abc123 FILES="$work/app.phar" \
    bash .github/actions/gh-release/release.sh > /dev/null 2>&1 || got_code=$?
  if [ "$got_code" != "$want_code" ]; then fail "gh-release $scenario: exit code $got_code, want $want_code"; fi
}

# Draft 33 has the same title and target, but existed before the first try.
mkdir -p "$work/draft"
echo '[{"id":33,"draft":true,"name":"7","target_commitish":"abc123","tag_name":"untagged-2"},
       {"id":55,"draft":true,"name":"draft by hand","target_commitish":"abc123","tag_name":"untagged-1"}]' \
  > "$work/draft/releases"
release_case draft 0
if [ "$(grep -c '^release create' "$work/draft/calls")" != 2 ]; then fail "gh-release draft: want a second create"; fi
if [ "$(jq -c 'map(.id)' "$work/draft/releases")" != '[33,55]' ]; then
  fail "gh-release draft: want only draft 101 deleted, left $(jq -c 'map(.id)' "$work/draft/releases")"
fi

release_case published 0
if [ "$(grep -c '^release create' "$work/published/calls")" != 1 ]; then fail "gh-release published: created twice"; fi
if ! grep -qx "release upload 7 $work/app.phar --clobber" "$work/published/calls"; then
  fail "gh-release published: the missing asset was not uploaded"
fi

release_case uploadfail 1

release_case forbidden 0
if [ "$(grep -c '^release create' "$work/forbidden/calls")" != 2 ]; then fail "gh-release forbidden: want a second create"; fi

release_case invalid 1
if [ "$(grep -c '^release create' "$work/invalid/calls")" != 1 ]; then fail "gh-release invalid: a 422 must not be retried"; fi

# A fake helm that records its calls in $STATE. HELM_SCENARIO picks what the first push does.
cat > "$work/bin/helm" << 'HELM'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "$STATE/calls"
case "$1" in
  package) touch "${!#}/demo-1.2.3.tgz" ;;
  push)
    if [ "$(grep -c '^push' "$STATE/calls")" = 1 ]; then
      case "$HELM_SCENARIO" in
        tag) cat .github/testdata/retry/helm-push-tag.log >&2; exit 1 ;;
        denied) cat .github/testdata/retry/helm-push-denied.log >&2; exit 1 ;;
      esac
    fi
    ;;
esac
HELM
chmod +x "$work/bin/helm"

chart_case() {
  local scenario=$1 want_code=$2 want_pushes=$3 got_code=0
  export STATE="$work/helm-$scenario" HELM_SCENARIO=$scenario
  mkdir -p "$STATE"
  PATH="$work/bin:$PATH" CHART=charts/demo VERSION=v1.2.3 OWNER=o ACTOR=bot GH_TOKEN=t \
    bash .github/actions/helm-chart-release/push.sh > /dev/null 2>&1 || got_code=$?
  if [ "$got_code" != "$want_code" ]; then fail "helm-chart-release $scenario: exit code $got_code, want $want_code"; fi
  if [ "$(grep -c '^push' "$STATE/calls")" != "$want_pushes" ]; then
    fail "helm-chart-release $scenario: $(grep -c '^push' "$STATE/calls") pushes, want $want_pushes"
  fi
}

chart_case ok 0 1
if ! grep -qx 'registry login ghcr.io -u bot --password-stdin' "$work/helm-ok/calls"; then
  fail "helm-chart-release: no login to ghcr.io"
fi
if ! grep -q '^package charts/demo --version 1.2.3 --app-version v1.2.3 --destination ' "$work/helm-ok/calls"; then
  fail "helm-chart-release: package got '$(grep '^package' "$work/helm-ok/calls")'"
fi
if ! grep -q '^push .*/demo-1.2.3.tgz oci://ghcr.io/o/charts$' "$work/helm-ok/calls"; then
  fail "helm-chart-release: push got '$(grep '^push' "$work/helm-ok/calls")'"
fi
chart_case tag 0 2
chart_case denied 1 1

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all retry tests passed"
