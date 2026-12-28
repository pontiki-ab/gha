# gha

Shared GitHub Actions workflows, composite actions and Renovate presets for pontiki-ab and
yama6a repos.
Pin every `uses:` to the digest of the newest `v2.<n>.0` tag, with the tag as a comment, such as
`@5aab2e6... # v2.5.0`. Never write `@v2`. How the repos themselves are set up is in
[ORG_CONVENTIONS.md](ORG_CONVENTIONS.md).

## Versions

Every merge to main gets a tag `v2.<n>.0` through `move-v2.yaml`. A caller pins the digest of that
tag and names the tag in a comment, for example `@5aab2e6... # v2.5.0`. Each later tag reaches the
caller as a digest update in the non-major group, which auto-merges once CI passes. The `v2` tag
also moves to each release, for callers that still name it. Renovate ignores `v2` alone, because the
Renovate preset reads only tags with a minor and a patch.

Get the digest of the newest tag:

```bash
git ls-remote --tags https://github.com/pontiki-ab/gha.git 'refs/tags/v2.*' | sort -t/ -k3 -V | tail -1
```

A change that breaks a caller starts the next major, `v3`. A change breaks a caller when it:

- removes or renames an input, secret, output, workflow, action, script or preset
- adds a required input
- changes a default that a caller relies on

No code in gha keeps an old name or shape working only for old callers. Such code stays forever,
because nothing forces the callers off it. Put the breaking change in the next major instead:

1. Freeze `v2` at its last commit.
2. Let the tag workflow move `v3` instead.
3. Move every repo to a `v3.<n>.0` digest in the same round.

Do not start a major for a change that breaks nothing.

## Reusable workflows

Required-check names follow one rule: the caller's job id is the workflow's short name, the
workflow's job carries the same `name:`, so the context is `go / go`, `node / node`, `php / php`,
`e2e / e2e`.

### `go-ci.yaml`

The `check` mode runs tidy drift, generate drift, `actions/workflow-security`, golangci-lint with
the canonical `.golangci.yaml` from this repo, `actions/validate-renovate-config`, fmt, vet,
`go test -count=1` with coverage, govulncheck, and a cross-compile for amd64 and arm64 with
`-trimpath`. `actions/golangci-lint` pins the golangci-lint version, and Renovate bumps it.

```yaml
jobs:
  go:
    uses: pontiki-ab/gha/.github/workflows/go-ci.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
```

The `check` mode never uses `-race`. Every Go repo runs the race tests weekly through `race.yaml` below. A
failed weekly run alerts through gha-status-exporter.

| input | default |
|---|---|
| `mode` | `check`; `race` and `warm-cache` are for the scheduled workflows below |
| `openapi-required` | `false`. `true` runs `scripts/openapi-required.sh` in the `check` mode |
| `openapi-specs` | empty, which checks every tracked `openapi.yaml`. Else the spec files to check, as paths or globs separated by spaces, such as `api/*.yaml` |
| `runner` | empty, which runs on the GitHub-hosted `ubuntu-26.04-arm`. Else a `runs-on` label, such as a self-hosted runner set |
| `test-command` | empty, which runs `go test`. In the `check` mode, a shell command that runs in its place, such as a coverage gate. It must run every test and write `cover.out` |

The job is named `go` in every mode, so the required context stays `go / go`.

| mode | runs | saves |
|---|---|---|
| `check` | every check above | the Go caches on a miss of the exact key, and the lint cache. Never from a `pull_request` |
| `race` | `go test ./... -race -count=1` only | nothing |
| `warm-cache` | golangci-lint. On a miss of the exact Go cache key also `go mod download`, `go build ./...`, the test packages through `go test -c -cover` without running them, and the cross-compile | the Go caches on a miss, and the lint cache |

A PR run can read only the caches saved on the default branch. GitHub drops an entry after 7 days
without use, and the golangci-lint key changes every 7 days. So the caller runs `check` on
`pull_request` only, and a weekly `warm-cache` run fills both caches:

- The `warm-cache` mode builds test binaries without `-race`, which are the ones PR runs reuse.
- docker-build-release.yaml reads the same cache entries, because its release build uses the
  cross-compile flags.

```yaml
# .github/workflows/warm-cache.yaml
name: warm-cache
on:
  schedule:
    - cron: '23 3 * * 1'  # a different minute in each repo
  workflow_dispatch:
concurrency:
  group: warm-cache
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  go:
    uses: pontiki-ab/gha/.github/workflows/go-ci.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      mode: warm-cache
```

Every Go repo runs the race tests weekly on the default branch:

```yaml
# .github/workflows/race.yaml
name: race
on:
  schedule:
    - cron: '41 3 * * 4'  # a different minute in each repo
  workflow_dispatch:
permissions:
  contents: read
jobs:
  go:
    uses: pontiki-ab/gha/.github/workflows/go-ci.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      mode: race
```

- Pick a minute other than `0`. GitHub delays scheduled runs at the start of an hour, when its load
  peaks.
- Start `warm-cache.yaml` once by hand after adding it, so PRs find a cache before the first
  scheduled run: `gh workflow run warm-cache.yaml`.
- GitHub disables scheduled workflows in a public repo after 60 days without activity.

govulncheck runs through `scripts/govulncheck.sh`, which fails on the same findings plain
govulncheck exits 3 on: a vulnerability your code actually calls. A caller can allowlist an id in
`.govulncheck-ignore`, one OSV id per line with the reason after a `#`:

```
GO-2026-6452  # excelize: the OSV record has no fixed version, but v2.11.0 carries the fix
```

Use it only when no released version clears the finding, which happens when an advisory's OSV
record has no `fixed` event. An id listed there that govulncheck no longer reports produces a
warning, so the entries get cleaned up.

An API sets `openapi-required: true`. `scripts/openapi-required.sh` then reads every tracked
`openapi.yaml`, or the files of `openapi-specs`, and fails when a response schema has a property outside `required`. Example: a bank
response that leaves `listRates` out of `required` fails, because the key must go out as `null`.

- A response schema is any schema reachable from an operation's response or a webhook's request
  body, through `$ref`, `allOf`, `oneOf`, `anyOf`, `items` and `additionalProperties`.
- A schema that only request bodies use is not checked, because a request may leave keys out.
- `make openapi-required` in `templates/Makefile.go` runs the same script. An API adds it to `ci`.

go-ci lints with this repo's `.golangci.yaml` and ignores a `.golangci.yaml` in the caller.
Repo-specific additions go in `.golangci.local.yaml`, merged on top with
`yq eval-all '. as $item ireduce ({}; . *+ $item)'` (`*+` appends to lists, so the local file
holds only its additions). `templates/Makefile.go` runs the same merge locally so `make lint` and
CI agree.

### `node-ci.yaml`

`npm ci`, then the scripts `generate` (followed by `git diff --exit-code`), `lint`,
`format:check`, `typecheck`, `test`, then `actions/workflow-security`,
`npm audit --audit-level=high`, `build`, then `actions/validate-renovate-config`. It runs last
because it pins its own Node on PATH. Node version from `.nvmrc`. Every script must exist;
`"exit 0"` where a project has nothing to do.

The audit runs through `scripts/npm-audit.sh`. It fails on the same findings as
`npm audit --audit-level=high`: a high or critical advisory. A caller can allowlist an id in
`.npm-audit-ignore` next to `package.json`. One GHSA id per line, the reason after a `#`:

```
GHSA-vfj7-8cjw-p6xm  # braces: no patched release, reached only through dev tooling
```

Use it only when no released version clears the advisory. An id listed there that npm audit no
longer reports as high or critical produces a warning, so the entries get cleaned up.

```yaml
jobs:
  node:
    uses: pontiki-ab/gha/.github/workflows/node-ci.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    # with:
    #   working-directory: web
    #   build-env: |
    #     NEXT_PUBLIC_USE_MOCK_DATA=true
```

| input | default |
|---|---|
| `working-directory` | `.` |
| `build-env` | none; newline `KEY=VALUE`, exported for the build step only |
| `upload-build` | none; paths of the build output, one per line and relative to the repo root. A line that starts with `!` excludes a path. When set, the job saves them as one tar to the Actions cache for `playwright-e2e.yaml` |
| `runner` | empty, which runs on the GitHub-hosted `ubuntu-26.04-arm`. Else a `runs-on` label, such as a self-hosted runner set |

The caller runs `node-ci` on `pull_request` only. `node-ci` does not cache the npm store, because
a restore saves under 5 s of `npm ci`.

### `php-ci.yaml`

One job per PHP version: `composer validate --strict`, `composer install`, `composer audit`, then
`composer run-script test`. The first version in `php-versions` also runs
`actions/validate-renovate-config`. The job `php` passes only when every version passed.
It is the required check, `php / php`. The per-version jobs are not required, so the version list
can change freely.

```yaml
jobs:
  php:
    uses: pontiki-ab/gha/.github/workflows/php-ci.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    # with:
    #   php-versions: '["8.4", "8.5"]'
    #   extensions: gd, imagick
```

| input | default |
|---|---|
| `php-versions` | `["8.3", "8.4", "8.5", "8.6"]`; a JSON array |
| `extensions` | none; comma-separated, passed to `shivammathur/setup-php` |

### `playwright-e2e.yaml`

Runs the suite sharded, against the build that `node-ci.yaml` saves to the Actions cache in the
same run. So the caller passes `upload-build` to node-ci, and the e2e job needs the node job.
Both get the same `runner`: a self-hosted runner set may keep an Actions cache of its own, which a
GitHub-hosted shard cannot read.
Required check is the gate job, `e2e / e2e`. Shards are not required, so `shards` can change freely.

```yaml
jobs:
  node:
    uses: pontiki-ab/gha/.github/workflows/node-ci.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      build-env: |
        NEXT_PUBLIC_USE_MOCK_DATA=true
      upload-build: |
        .next
        !.next/cache
        !.next/standalone
  e2e:
    needs: node
    uses: pontiki-ab/gha/.github/workflows/playwright-e2e.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      shards: '[1, 2]'
```

| input | default |
|---|---|
| `shards` | `[1, 2]`; a JSON array, one job per shard |
| `runner` | empty, which runs the shards on the GitHub-hosted `ubuntu-24.04-arm` and the gate on `ubuntu-slim`. Else the `runs-on` label of both, such as a self-hosted runner set |

Each shard unpacks the build in the repo root, at the paths node-ci packed.

Every shard runs `npm ci`. The Chromium of the repo's Playwright version comes from the Actions
cache, keyed by OS, arch and that version, and `npx playwright install chromium` fills a miss.
The shard installs the browser's system libraries through `npx playwright install-deps` only when
`ldd` reports one missing, so a runner image that ships them skips apt.

### `docker-build-release.yaml`

hadolint, next integer version, optional `build-command`, multi-arch image to GHCR with provenance
and SBOM, signed attestation (public repos only), GitHub release.
Outputs `version`. It does not scan the image. [ORG_CONVENTIONS.md](ORG_CONVENTIONS.md#images) says why.

```yaml
permissions:
  contents: write
  packages: write
  id-token: write
  attestations: write

jobs:
  build-push:
    uses: pontiki-ab/gha/.github/workflows/docker-build-release.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      dockerfile: .build/Dockerfile
      app-client-id: ${{ vars.DEPLOY_APP_CLIENT_ID }}
    secrets:
      DEPLOY_APP_PRIVATE_KEY: ${{ secrets.DEPLOY_APP_PRIVATE_KEY }}

  deploy:
    needs: build-push
    permissions: {}
    uses: pontiki-ab/gha/.github/workflows/deploy-gitops.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      tag: ${{ needs.build-push.outputs.version }}
      values-path: argo_apps/workloads/charts/myapp/values.yaml
      app-client-id: ${{ vars.DEPLOY_APP_CLIENT_ID }}
    secrets:
      DEPLOY_APP_PRIVATE_KEY: ${{ secrets.DEPLOY_APP_PRIVATE_KEY }}
```

All four permissions are required; a reusable job gets only what the caller grants.

| input | default |
|---|---|
| `dockerfile` | `Dockerfile` |
| `platforms` | `linux/amd64,linux/arm64` |
| `build-command` | none; runs on the runner before the build, with the tools `toolchain` picks |
| `toolchain` | `node`; Node from `.nvmrc`. `go` gives Go from `go.mod` and go-ci's caches, read-only |
| `runner` | empty, which runs on the GitHub-hosted `ubuntu-latest`. Else a `runs-on` label, such as a self-hosted runner set. A `go` caller passes the `runner` of its go-ci |
| `build-args` | none; newline `KEY=VALUE`. The workflow adds `VERSION=<release version>`, `COMMIT=<full commit sha>`, `BUILD_TIME=<RFC 3339 UTC>` and `BUILD_WEEK=<ISO week>`, such as `2026-W53`, before them, so a line with the same key here wins |
| `version` | none; use this string instead of the integer counter |
| `create-release` | `true`; `false` when the caller publishes more artifacts and tags itself |
| `moving-tags` | `false`; `true` also tags `1.2` and `1` for version `1.2.3` |
| `tag-suffix` | none; `-tesseract` tags `1.2.3-tesseract` and `tesseract`, and with `moving-tags` also `1.2-tesseract` and `1-tesseract` |
| `reuse-layers` | `false`; `true` reuses the unchanged layers of the last release image. See [Reuse layers](#reuse-layers) |
| `app-client-id` | empty, which creates the release with the job token. Else the client ID of the deploy app. See [`actions/gh-release`](#actionsgh-release) |

Every release moves `latest`, or the bare suffix with `tag-suffix`. Call the workflow from one branch only.
Two calls with different `tag-suffix` values publish two images of one release, for example a full and a slim one.

#### Reuse layers

`reuse-layers: true` is for an image with slow stages that rarely change, such as a Python environment or OCR
models. The build reads the cache data stored in the last release image, the one behind the moving tag, and
rebuilds only from the first changed layer on.

- Copy what changes on every release last, such as the app binary. Every layer after a change is rebuilt.
- A cached `apt-get upgrade` never runs again on its own. Declare `ARG BUILD_WEEK` right before it. The first
  release of each ISO week then installs the new OS updates.
- Never use `ARG VERSION`, `COMMIT` or `BUILD_TIME` above a slow layer, because they change on every release.

#### Go binaries built on the runner

With `toolchain: go`, the `build-command` compiles on the runner from go-ci's warm caches. The
Dockerfile only COPYs the binaries. A compile inside the Dockerfile starts from empty cache mounts
on every release.

```yaml
jobs:
  build-push:
    uses: pontiki-ab/gha/.github/workflows/docker-build-release.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      dockerfile: .build/Dockerfile
      runner: ubuntu-26.04-arm
      toolchain: go
      build-command: make dist
```

```dockerfile
FROM gcr.io/distroless/static:nonroot@sha256:<digest>
ARG TARGETARCH
COPY dist/linux-${TARGETARCH}/myapp /myapp
```

- Pass `runner: ubuntu-26.04-arm`, or the `runner` your go-ci gets. The cache key holds the runner
  arch, so the release finds the cache only on the kind of runner go-ci ran on.
- Compile each arch with exactly `CGO_ENABLED=0 GOOS=linux GOARCH=<arch> go build -trimpath`.
  go-ci fills the cache with these flags, and any other compile flag misses it. `-ldflags` only
  changes the link step, so `-ldflags='-s -w'` still hits.
- Write `dist/linux-<arch>/<binary>` for every arch in `platforms`. `make dist` from
  `templates/Makefile.go` does this.
- The cache is read-only here. The caller fills it with go-ci's weekly `warm-cache` mode, as the
  `go-ci.yaml` section shows.
- A Dockerfile whose target stage only COPYs needs no QEMU on the arm runner. On a GitHub-hosted
  runner, a `RUN` in the amd64 stage runs under emulation. On a self-hosted runner it fails, so such
  an image uses `docker-build-release-multiarch.yaml`.

### `docker-build-check.yaml`

The PR check for an image: hadolint, a build for `linux/amd64` and `linux/arm64` without a push,
and an optional smoke test against the image built for the runner. It needs only
`contents: read`, so a PR caller grants nothing more. The context is `docker / docker`.

With `runner` set, the check splits into two jobs. `linux/amd64` builds on that runner and
`linux/arm64` on the GitHub-hosted `ubuntu-24.04-arm`, and each runs the smoke test. The contexts
are then `docker / docker linux/amd64` and `docker / docker linux/arm64`, so the caller's required
checks change with it.

```yaml
jobs:
  docker:
    uses: pontiki-ab/gha/.github/workflows/docker-build-check.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      dockerfile: .build/Dockerfile
      smoke-test: docker run --rm "$IMAGE" --version
```

| input | default |
|---|---|
| `dockerfile` | `Dockerfile` |
| `build-args` | none; newline `KEY=VALUE` |
| `smoke-test` | none; a shell command, `$IMAGE` names the loaded image |
| `runner` | empty, which builds both platforms in one job on the GitHub-hosted `ubuntu-latest`. Else the `runs-on` label of an amd64 runner, and the check splits as above |

### `docker-build-release-multiarch.yaml`

Same result, one native runner per architecture, for a build that cannot run under QEMU. A
self-hosted runner never emulates, so an image with a `RUN` in its target stage uses this
workflow there too. Same caller permissions. It passes `VERSION`, `COMMIT`, `BUILD_TIME` and
`BUILD_WEEK` as build args, like `docker-build-release.yaml`.

With `build-command`, the version job runs the command once, packs `build-output` into a tar and
hands it to both platform builds. The amd64 build reads it from the Actions cache. The arm64 build
on GitHub's runner cannot read the cache of a self-hosted runner set, so it falls back to an
artifact of the same tar, kept 1 day. One build serves both images, so a build with a random ID,
such as `next build`, ships the same ID in both.

```yaml
jobs:
  build-push:
    uses: pontiki-ab/gha/.github/workflows/docker-build-release-multiarch.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      runner: ${{ vars.AMD64_RUNNER }}
      build-command: npm ci && npm run build
      build-output: dist
```

| input | default |
|---|---|
| `runner` | empty, which runs the version and merge jobs on the GitHub-hosted `ubuntu-26.04-arm` and builds `linux/amd64` on `ubuntu-latest`. Else the `runs-on` label of an amd64 runner for all three. `linux/arm64` always builds on the GitHub-hosted `ubuntu-24.04-arm` |
| `dockerfile` | `Dockerfile`; for hadolint and the build |
| `build-command` | none; runs once in the version job, with Node from `.nvmrc`. Needs `build-output` |
| `build-output` | none; the one directory `build-command` writes |
| `build-args` | none; newline `KEY=VALUE`, after the four the workflow adds |
| `version` | none; use this string instead of the integer counter |
| `tag-suffix` | none; as in `docker-build-release.yaml` |
| `create-release` | `true`; `false` when the caller publishes more artifacts and tags itself |
| `registry-cache` | `false`; `true` keeps a layer cache per architecture in the image's GHCR package, under the tag `buildcache<tag-suffix>-<os>-<arch>`. It fails on a self-hosted runner, whose docker driver exports no registry cache |
| `reuse-layers` | `false`; `true` reuses the unchanged layers of the last release image. See [Reuse layers](#reuse-layers) |
| `app-client-id` | empty, which creates the release with the job token. Else the client ID of the deploy app. See [`actions/gh-release`](#actionsgh-release) |

Every release also moves `latest`, or the bare suffix with `tag-suffix`. Two calls with different
`tag-suffix` values can run in one workflow run, because each names its cache entries and
artifacts after its moving tag.

### `semver-release.yaml`

Semver tag and GitHub release on every merge to the default branch, for every semver repo: Go
library, PHP library and Helm-chart repo. An npm library calls it through `npm-release.yaml` below. The notes come from `gh release create --generate-notes`.
The bump comes from the labels of every PR merged since the last release tag: `major`, `minor`,
`patch`, and the strongest one wins. `skip-release` or no label releases nothing, unless another PR
in the same range asks for a release. The first release counts up from `0.0.0`. A rerun finds no new
PR since the tag and does nothing. Outputs `version` and `tag`, both empty when no release is due.

```yaml
on:
  push:
    branches: [main]

concurrency:
  group: release
  cancel-in-progress: false

permissions:
  contents: write

jobs:
  release:
    uses: pontiki-ab/gha/.github/workflows/semver-release.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      tag-prefix: v  # a Go module or a chart; a PHP library leaves it out
```

| input | default |
|---|---|
| `tag-prefix` | none; tags are bare `1.2.3`, which Packagist reads. `v` gives `v1.2.3`, which a Go module needs |
| `create-release` | `true`; `false` only computes `version` and `tag` |
| `app-client-id` | empty, which creates the release with the job token. Else the client ID of the deploy app. See [`actions/gh-release`](#actionsgh-release) |

With `create-release: false` the caller builds its artifacts first and tags last, so a failed
build leaves no release behind. A Helm-chart repo does the same, as the
[`actions/helm-chart-release`](#actionshelm-chart-release) section shows.

```yaml
jobs:
  version:
    uses: pontiki-ab/gha/.github/workflows/semver-release.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      create-release: false

  publish:
    needs: version
    if: needs.version.outputs.tag != ''
    runs-on: ubuntu-26.04-arm
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1  # v7.0.1
      - run: make phar VERSION="${{ needs.version.outputs.version }}"
      - env:
          GH_TOKEN: ${{ github.token }}
          TAG: ${{ needs.version.outputs.tag }}
        run: gh release create "$TAG" --target "$GITHUB_SHA" --title "$TAG" --generate-notes build/app.phar
```

The labels come from the PR, so every PR carries exactly one of them. The `actions/release-label`
check enforces that, and a repo that uses it sets `labels: ["patch"]` in its `renovate.json5`.

### `npm-release.yaml`

Publishes an npm library to npmjs.com on every merge to the default branch. It authenticates
through npm trusted publishing, so no npm token exists.

- The version comes from `semver-release.yaml` with `tag-prefix: v` and `create-release: false`.
  So the labels and the bump work as above, and a first `major` gives `v1.0.0`.
- When a release is due, it runs `npm ci`, `npm run build`, `npm version <version>` without a git
  tag, and `npm publish --access public --provenance`.
- Then `actions/gh-release` creates the tag and the GitHub release with generated notes. A failed
  publish leaves no tag.
- A rerun finds the version on the registry, skips the publish and only tags.
- Node comes from `.nvmrc`. npm 11.5.1 or later is needed, and Node 26 ships it.

The one input is `app-client-id`, as in `semver-release.yaml`. The caller grants both permissions, because a reusable job gets only what the
caller grants:

```yaml
# .github/workflows/release.yaml
name: release

on:
  push:
    branches: [main]

concurrency:
  group: release
  cancel-in-progress: false

permissions:
  contents: write  # create the tag and the GitHub release
  id-token: write  # npm trusted publishing

jobs:
  release:
    uses: pontiki-ab/gha/.github/workflows/npm-release.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
```

The trusted publisher on npmjs.com, under the package's Settings:

| field | value |
|---|---|
| Organization or user | the repo's owner, such as `pontiki-ab` |
| Repository | the repo name, such as `reactkit` |
| Workflow filename | the caller's file name, `release.yaml` above. npm checks the workflow that starts the run, not `npm-release.yaml` |
| Environment name | empty |
| Allowed actions | `npm publish`. A new trusted publisher allows only `npm stage publish` until you select it |

- npm adds a trusted publisher only to a package that exists. Publish `0.0.0` by hand once, then
  add the trusted publisher.
- A new trusted publisher expires unless a publish through it succeeds within 2 days.
- `repository.url` in `package.json` must name the GitHub repo, such as
  `git+https://github.com/pontiki-ab/reactkit.git`. npm rejects the publish otherwise.

### `deploy-gitops.yaml`

Bumps an image tag in a GitOps repo's `values.yaml`, opens a PR, arms auto-merge. GitHub sometimes
leaves an armed PR open after its checks pass, so the job watches the PR for 2 minutes and merges it
outright once it is clean. Caller example above.

The job acts as the GitHub App `pontiki-deploy`. It mints a token for the target repo from the app's
client ID and the secret `DEPLOY_APP_PRIVATE_KEY`. The org variable `DEPLOY_APP_CLIENT_ID` holds the
client ID. A caller without `app-client-id` uses the `DEPLOY_TOKEN` secret instead, a token with
write access to the target repo.

The bump matches `"ghcr.io/<any owner>/<repo name>:<tag>"` and the Renovate comment
`depName=ghcr.io/<any owner>/<repo name>`, and writes the caller's own owner into both. So the first
release after a repo moves from `yama6a` to `pontiki-ab` also moves the image path.

| input | default |
|---|---|
| `tag` | required |
| `values-path` | required; one path per line bumps several charts in one PR |
| `target-repo` | `pontiki-ab/offgrid-private`; the deploy PR targets its `main` branch |
| `runner` | empty, which runs on the GitHub-hosted `ubuntu-26.04-arm`. Else a `runs-on` label, such as a self-hosted runner set |
| `app-client-id` | empty, which deploys with `DEPLOY_TOKEN`. Else the client ID of the deploy app |

### `renovate.yaml`

Self-hosted Renovate with a cross-run cache. It only opens and updates PRs. The caller is
`templates/renovate.yaml`, applied by `scripts/rollout-renovate-caller.sh`.

Two optional inputs change where the job runs:

| input | empty | set |
|---|---|---|
| `runner` | the job runs on the GitHub-hosted `ubuntu-26.04-arm` | the job runs on this runner label, such as a self-hosted runner set |
| `image-mirror` | Docker pulls `ghcr.io/renovatebot/renovate` | Docker pulls `<mirror>/renovatebot/renovate`. The value is the host and port of a ghcr.io pull-through mirror |

The template passes the caller's GitHub variable `AMD64_RUNNER` as `runner`, set on its org or repo.
It passes `RENOVATE_IMAGE_MIRROR` as `image-mirror` only when `AMD64_RUNNER` names an `offgrid-` runner
set, because only those reach the mirror. Unset, both inputs are empty.

```yaml
on:
  schedule:
    - cron: "13 0 * * *"
  workflow_dispatch:
    inputs:
      logLevel: { default: info, type: choice, options: [info, debug] }
      dryRun: { default: false, type: boolean }

jobs:
  renovate:
    uses: pontiki-ab/gha/.github/workflows/renovate.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    permissions:
      contents: read
    with:
      log-level: ${{ inputs.logLevel || 'info' }}
      dry-run: ${{ inputs.dryRun || false }}
      # allowed-commands: '["^find \. -name Chart\.lock -exec sed -i "]'
      runner: ${{ vars.AMD64_RUNNER }}
      image-mirror: ${{ startsWith(vars.AMD64_RUNNER, 'offgrid-') && vars.RENOVATE_IMAGE_MIRROR || '' }}
      app-client-id: ${{ vars.RENOVATE_APP_CLIENT_ID }}
    secrets:
      RENOVATE_APP_PRIVATE_KEY: ${{ secrets.RENOVATE_APP_PRIVATE_KEY }}
```

Renovate acts as the GitHub App `pontiki-renovate`. The job mints a token for all repos of the
caller's owner, from the org variable `RENOVATE_APP_CLIENT_ID` and the secret
`RENOVATE_APP_PRIVATE_KEY`. A caller without `app-client-id` uses the `RENOVATE_TOKEN` secret, a
personal access token. `GITHUB_TOKEN` does not work: a PR it opens triggers no workflows, and a
merge it performs triggers no push workflows either.

Nothing here reviews a `dep-major` or `dep-swap` PR. The weekly `renovate-sweep` session of the
claudetainer chart in offgrid-private researches each one and merges it when nothing this repo
relies on changes.

## Self-hosted runners

The workflows run on GitHub-hosted runners unless the caller passes a `runner` input. gha reads
no GitHub variable and names no runner of its own. A caller that keeps its label in a variable
passes it, for example `runner: ${{ vars.AMD64_RUNNER }}`. Unset, the expression is empty and the
job keeps its GitHub-hosted label.

- `runner` is an amd64 label. A job that must run on arm64, such as the `linux/arm64` build of
  `docker-build-check.yaml` and `docker-build-release-multiarch.yaml`, stays on GitHub's
  `ubuntu-24.04-arm`.
- On a self-hosted runner every `setup-buildx-action` here picks the `docker` driver. That driver
  never emulates another architecture. A multi-platform build and its attestations then need the
  containerd image store, which is the default from Docker 29.
- An image with a `RUN` in its target stage cannot build for the other architecture on such a
  runner. Build it with `docker-build-release-multiarch.yaml`, which builds each platform on a
  native runner. `docker-build/build.sh` prints this hint when a build fails with
  `exec format error`.
- The installs of yq, shellcheck, shfmt, actionlint, kubeconform, hadolint and golangci-lint skip
  the download when the tool on `PATH` reports exactly the pinned version. zizmor and yamllint
  run from `PATH` at the pinned version, else through `pipx run`. A runner image that ships the
  pinned versions saves those downloads.
- A hand-off through the Actions cache needs both jobs on the same kind of runner, because a
  self-hosted runner set may keep a cache of its own. That covers node-ci to playwright-e2e, and
  go-ci to the `go` toolchain of docker-build-release.

## Renovate presets

| preset | extends | contents |
|---|---|---|
| `default.json5` | `github>pontiki-ab/gha:default.json5` | `config:recommended`, dashboard, digest pinning, grouped non-majors on native auto-merge, lock file maintenance on every run, majors labelled `dep-major` and replacements `dep-swap`, neither auto-merged |
| `go.json5` | `github>pontiki-ab/gha:go.json5` | `gomodTidy`, import-path rewrites, `go` directive bumps, strict constraints |
| `node.json5` | `github>pontiki-ab/gha:node.json5` | vite, eslint and node major groups, typescript below 7, `engines` ignored, `allow-remote=all` for npm 12 |
| `php.json5` | `github>pontiki-ab/gha:php.json5` | the `php` constraint in `composer.json` left alone |

```json5
{
  $schema: "https://docs.renovatebot.com/renovate-schema.json",
  extends: ["github>pontiki-ab/gha:default.json5", "github>pontiki-ab/gha:go.json5"],
  packageRules: [],  // only what is specific to this repo
}
```

Spell the filename out; the bare `github>pontiki-ab/gha` form looks for `default.json`. Presets are
not tag-pinned: an edit reaches every repo on its next run, so dry-run a consumer first.

## Composite actions

Each is a step after `actions/checkout`.

### `actions/shell-checks`

Pinned shellcheck and shfmt, from `install.sh`, then `shfmt -d -i 2 -ci -bn -sr`. Policy lives in
the repo's `.shellcheckrc`.

```yaml
- uses: pontiki-ab/gha/.github/actions/shell-checks@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
  # with:
  #   paths: lib/shell/*.sh   # default discovers *.sh and bash-shebang files
```

### `actions/yaml-checks`

Pinned yamllint with this repo's `.yamllint.yml` (a local one wins, and replaces it wholesale),
pinned actionlint, which shellchecks the `run:` blocks with the shellcheck of
`actions/shell-checks`, then `actions/workflow-security`. No inputs.

```yaml
- uses: pontiki-ab/gha/.github/actions/yaml-checks@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
```

### `actions/golangci-lint`

Installs the pinned golangci-lint into `/usr/local/bin` and runs nothing. go-ci uses it. A repo
that cannot use go-ci uses it too, so its lint runs the same version. No inputs.

```yaml
- uses: pontiki-ab/gha/.github/actions/golangci-lint@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
- run: make ci
```

### `actions/hadolint`

Pinned hadolint with this repo's `.hadolint.yaml`. A `.hadolint.yaml` in the caller has no effect.
Every docker workflow already runs it. When the download from GitHub fails three times in about a
minute, the action skips the lint with a warning, so a GitHub outage does not stop a release. A hadolint
finding still fails the step.

```yaml
- uses: pontiki-ab/gha/.github/actions/hadolint@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
  # with:
  #   dockerfiles: .build/Dockerfile   # default discovers Dockerfile* recursively
```

### `actions/workflow-security`

Checks the workflows and composite actions under `.github` for token and credential scope, and the
workflows for emulation on a self-hosted runner. The scope checks only warn. The emulation check
fails. `actions/yaml-checks`, `go-ci.yaml` and `node-ci.yaml` run it, so a repo that uses one of
them needs nothing more. No inputs.

- zizmor, pinned in `ZIZMOR_VERSION` and bumped by Renovate, runs offline with the shared
  `zizmor.yml`. Every finding of its regular persona becomes a warning. Examples are a checkout
  that keeps its credential (`artipacked`) and permissions wider than the job needs
  (`excessive-permissions`).
- `token-scope.sh` warns where `GITHUB_TOKEN` sits in workflow-level or job-level `env:`, or goes
  to the `with:`, `env:` or `secrets:` of a third-party action or reusable workflow. A third-party
  action is one outside `actions/` and `pontiki-ab/`. `docker/login-action` may get it as `password`.
- `no-emulation.sh` fails when a job that may run on a self-hosted runner uses
  `docker/setup-qemu-action`, or uses `docker/setup-buildx-action` without the docker driver. A job
  may run on a self-hosted runner when a `runs-on` label is not a GitHub-hosted `ubuntu-*`,
  `macos-*` or `windows-*` one. An expression counts too, unless it is a `matrix` value whose every
  listed value is GitHub-hosted. The fix is
  `driver: ${{ runner.environment == 'self-hosted' && 'docker' || 'docker-container' }}`.

To silence one zizmor finding, put `# zizmor: ignore[<audit>]` on the flagged line, with the reason
after it. In a `run: |` block a `#` line is shell, not YAML, so the comment goes after `run: |`. The
config is shared and a repo cannot override it.

```yaml
- uses: pontiki-ab/gha/.github/actions/workflow-security@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
```

### `actions/yq`

Installs the pinned mikefarah yq into `/usr/local/bin`. Ubuntu's `yq` package is a different tool.
go-ci and `actions/workflow-security` use it. No inputs.

```yaml
- uses: pontiki-ab/gha/.github/actions/yq@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
```

### `actions/kubeconform`

Pinned kubeconform. With `paths` it validates them; without, it only installs and exports the
resolved flags as `KUBECONFORM_ARGS` for a caller that pipes rendered YAML in.

```yaml
- uses: pontiki-ab/gha/.github/actions/kubeconform@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
  with:
    paths: lib/k8s/*.yaml
```

| input | default |
|---|---|
| `paths` | none; paths and globs, separated by whitespace |
| `strict` | `true` |
| `ignore-missing-schemas` | `true` |
| `crd-catalog` | `true`; adds the datreeio CRDs catalog |
| `parallelism` | kubeconform's default; a whole number |

### `actions/helm-chart-checks`

Per chart: dependency build, `helm lint`, `helm unittest` when `tests/` exists, `helm template`
piped to kubeconform, and an optional `values.schema.json` drift check. `helm template` runs
with `--api-versions monitoring.coreos.com/v1`, so templates gated on the prometheus-operator
CRDs render too.

```yaml
- uses: pontiki-ab/gha/.github/actions/helm-chart-checks@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
  with:
    charts: |
      lib/helm/pg-cluster
      lib/helm/redis-instance
    values: |
      lib/helm/pg-cluster=lib/helm/pg-cluster/ci/values.yaml
```

| input | default |
|---|---|
| `charts` | required; one per line |
| `helm-version` | `v4.3.3` |
| `values` | none; `<chart>=<values file>` lines, for charts that `fail` without values |
| `schema` | `off`; `check` regenerates `values.schema.json` and fails on drift |

### `actions/helm-chart-release`

`helm package` at the release version, then `helm push` to `oci://ghcr.io/<owner>/charts`. A push
that fails on a GHCR missing-manifest error, a rate limit or a 5xx gets up to three tries, 10 s
and 20 s apart. The job needs `packages: write`.

The chart version is `version` without a leading `v`, and `appVersion` is `version` as given. So
`v1.2.3` publishes chart `1.2.3` with `appVersion: v1.2.3`.

A Helm-chart repo releases the image and the chart at one version and tags last. So a tag always
has an image and a chart. The workflow grants the four permissions `docker-build-release.yaml`
needs:

```yaml
jobs:
  version:
    uses: pontiki-ab/gha/.github/workflows/semver-release.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      tag-prefix: v
      create-release: false

  image:
    needs: version
    if: needs.version.outputs.tag != ''
    uses: pontiki-ab/gha/.github/workflows/docker-build-release.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
    with:
      dockerfile: .build/Dockerfile
      version: ${{ needs.version.outputs.tag }}
      create-release: false

  chart:
    needs: [version, image]
    runs-on: ubuntu-26.04-arm
    permissions:
      contents: write  # create the tag and the GitHub release
      packages: write  # push the chart
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1  # v7.0.1
        with:
          persist-credentials: false
      - uses: pontiki-ab/gha/.github/actions/helm-chart-release@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
        with:
          chart: charts/myapp
          version: ${{ needs.version.outputs.tag }}
      - uses: pontiki-ab/gha/.github/actions/gh-release@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
        with:
          tag: ${{ needs.version.outputs.tag }}
          target: ${{ github.sha }}
          generate-notes: 'true'
          notes: 'Image: `ghcr.io/${{ github.repository }}:${{ needs.version.outputs.tag }}`'
```

| input | default |
|---|---|
| `chart` | required; the chart directory |
| `version` | required; the release version, for example `v1.2.3` |

### `actions/docker-build`

`docker buildx build` with the flags `docker/build-push-action` passes for the same inputs. A
registry rate limit or 5xx gets one more try after 5 s, which pulls of public base images need.
Any other error fails at once. Needs `docker/setup-buildx-action` first. The shared docker
workflows build through it.

```yaml
- uses: pontiki-ab/gha/.github/actions/docker-build@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
  with:
    platforms: linux/amd64,linux/arm64
    push: true
    tags: ghcr.io/owner/repo:1
```

| input | default |
|---|---|
| `context` | `.` |
| `file` | none; `Dockerfile` in the context |
| `platforms` | none; the builder's platform |
| `build-args`, `tags`, `outputs` | none; one value per line |
| `push`, `load` | `false` |
| `provenance` | none; like `docker/build-push-action`, `mode=max` in a public repo, `mode=min,inline-only=true` in a private one, none on `load` |
| `sbom` | none; `true` adds an SBOM attestation |
| `hide-path` | none; a workspace path moved out of the build context during the build |

Output `digest`, empty when nothing was pushed. The build summary and the build record artifact
of `docker/build-push-action` do not exist here.

### `actions/gh-release`

`gh release create` with up to three tries on an HTTP 5xx or a 403 "Resource not accessible by integration", 5 s and 15 s apart. A failed create
can leave a draft or even the finished release behind. Before each retry the action deletes the
drafts with the same title and target that did not exist before the first try. When the release
exists after all, it uploads only the missing files. The shared release workflows create their releases through it.
The release goes to the repo the workflow runs in, with the tag as its title.

```yaml
- uses: pontiki-ab/gha/.github/actions/gh-release@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
  with:
    tag: ${{ needs.version.outputs.tag }}
    target: ${{ github.sha }}
    generate-notes: 'true'
    files: |
      app.phar
```

| input | default |
|---|---|
| `tag` | required |
| `target` | required; a commit SHA or branch |
| `notes` | none; with `generate-notes` they come first |
| `generate-notes` | `false` |
| `files` | none; one path per line |
| `app-client-id` | empty, which uses the job token. Else the client ID of a GitHub App with contents and workflows write |
| `app-private-key` | none; the private key of that app |

GitHub refuses the release with a 403 when a later merge changed a file in `.github/workflows` during
the build. The token then needs the workflows permission, which the job token can never get. The
GitHub App `pontiki-deploy` has it. The shared release workflows pass it on when the caller sets both values:

```yaml
    with:
      app-client-id: ${{ vars.DEPLOY_APP_CLIENT_ID }}
    secrets:
      DEPLOY_APP_PRIVATE_KEY: ${{ secrets.DEPLOY_APP_PRIVATE_KEY }}
```

A tag or release made by an app starts workflows that trigger on it. One made by the job token does not.

### `actions/release-label`

Fails a PR that does not carry exactly one of the labels `major`, `minor`, `patch`,
`skip-release`, which `semver-release.yaml` reads. It also fails on any event other than
`pull_request`, because only that event carries the labels. No checkout needed. Keep the job name
`release label`, which is the required context.

The job sits in the repo's PR workflow next to the other checks:

- Add `labeled` and `unlabeled` to the trigger types, so a label change re-runs it.
- Give each label event its own concurrency group. Otherwise a label change cancels the checks
  of the last push.
- A label change re-runs every job of the workflow, not only this one.

```yaml
on:
  pull_request:
    types: [opened, synchronize, reopened, labeled, unlabeled]

concurrency:
  group: ci-${{ github.ref }}-${{ github.event.action == 'synchronize' && 'sync' || github.run_id }}
  cancel-in-progress: true

jobs:
  release-label:
    name: release label
    runs-on: ubuntu-26.04-arm
    steps:
      - uses: pontiki-ab/gha/.github/actions/release-label@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0

  go:
    uses: pontiki-ab/gha/.github/workflows/go-ci.yaml@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
```

### `actions/validate-renovate-config`

Pinned `renovate-config-validator --strict`. go-ci, node-ci and php-ci run it as a step with no
inputs, so a caller needs no `renovate-config` job. On `pull_request` and `push` it first diffs the
changed files and skips the validator (the step, not the job, so the calling job still reports
green) unless a config file changed. Every other event validates.
The diff base is the pull request's base commit, or the push's `before` commit. A push that
creates a branch or tag has no `before`, so it validates.

The action fetches the diff base itself with the job token, so a shallow checkout with
`persist-credentials: false` works, also in a private repo. The job needs `contents: read`.

A job that checks this action out and runs it by local path, as go-ci and php-ci do, must keep
that folder until the job ends. The runner reads the action's `action.yaml` again for the post
step of `actions/setup-node`, and fails the job when the file is gone.

```yaml
- uses: pontiki-ab/gha/.github/actions/validate-renovate-config@5aab2e63c9fa8d52cd93461400c4c547704fd6ba # v2.5.0
  # with:
  #   config-file: renovate.json5   # default auto-discovers, see below
  #   extra-paths: |                # globs that also trigger the validation
  #     .github/renovate/**
```

| input | default |
|---|---|
| `config-file` | none; validator auto-discovery. The change filter then watches `renovate.json{,5}`, `.github/renovate.json{,5}`, `.gitlab/renovate.json{,5}` and `.renovaterc{,.json,.json5}`, not `package.json` |
| `extra-paths` | none; one glob per line |

## Scripts

### `scripts/retry.sh`

Sourced by the shared workflows and actions. `retry_run PATTERN WAITS COMMAND...` tries again
only when the failed command's output matches `PATTERN`, so a real error fails on the first try.

Every tool download from GitHub goes through `retry_release_download REPO TAG DIR ASSET...`. It
runs `gh release download` with the job token in `GH_TOKEN`, and gives any failure three tries in
about a minute. `gh` sends the token to the GitHub API only, not to the host a download redirects
to. `GITHUB_TOKEN` can read public releases of any owner, also with only `contents: read`.

| pattern | matches | used by |
|---|---|---|
| `RETRY_RATE_LIMIT` | `toomanyrequests`, `429 Too Many Requests`, `Rate exceeded` | `actions/docker-build` |
| `RETRY_REGISTRY_5XX` | `500 Internal Server Error` to `504 Gateway Timeout` | `actions/docker-build` |
| `RETRY_GH_5XX` | `HTTP 5xx` from gh | `gh` calls in the release workflows, `actions/gh-release` |
| `RETRY_GH_FORBIDDEN` | `Resource not accessible by integration`, a 403 that GitHub sometimes returns with a valid token | `actions/gh-release` |
| `RETRY_NETWORK` | `curl error`, `HTTP/2 5xx`, a bare 500 to 504, `timed out` | `composer install` and `composer audit` in `php-ci.yaml` |
| `RETRY_HELM_PUSH` | GHCR's `failed to perform "Tag"` and `: not found`, plus all of `RETRY_RATE_LIMIT` and `RETRY_NETWORK` | `actions/helm-chart-release` |

`scripts/retry_test.sh` checks the patterns against the logs in `.github/testdata/retry`. It runs
`actions/gh-release`, `actions/docker-build` and `actions/helm-chart-release` against a fake gh,
docker and helm.

### `scripts/repo-settings.sh`

Applies the merge settings of every pontiki-ab repo from the table at the top of the script. It
also keeps the org rulesets that protect each default branch:

- `default branch`: no deletion and no force push, in every repo.
- `linear history`: in every repo without merge commits.
- `check: <context>`: requires that status check in every repo whose `required-checks` property
  holds it. The script sets the property from the table, so a new check needs no new ruleset by
  hand.

A new repo gets the first two rulesets as soon as it exists. Needs `jq` and `gh` as an org admin.
Personal repos of yama6a are in `yama6a/repo-settings`.

```bash
scripts/repo-settings.sh --dry-run   # print every call
scripts/repo-settings.sh             # apply, idempotent
scripts/repo-settings.sh --verify    # intended vs actual, exit 1 on mismatch
```

### `scripts/rollout-renovate-caller.sh`

Renders `templates/renovate.yaml` per pontiki-ab repo from the table at the top of the script.
Where the repo's `.github/workflows/renovate.yaml` differs, it opens an auto-merged PR with the
rendered file. Same flags as `repo-settings.sh`.

## Templates

`templates/Makefile.go`: the Go Makefile every Go repo copies. `make lint` fetches the canonical
lint config and merges `.golangci.local.yaml` the same way CI does. A repo sets these variables
only where the default does not fit:

| variable | default | used by |
|---|---|---|
| `IMAGE` | `ghcr.io/pontiki-ab/myapp` | `make image` |
| `BINARY` | `myapp` | `make dist`, which writes `dist/linux-<arch>/$(BINARY)` |
| `CMD` | `./cmd/$(BINARY)` | `make dist` |
| `DIST_ARCHES` | `amd64 arm64` | `make dist` |
| `TEST_FLAGS` | empty | `make test` and `make cover`, for flags such as `-p 2 -parallel 2` |

An API adds `openapi-required` to the `ci` target, next to go-ci's `openapi-required: true` input.

`templates/renovate.yaml`: the Renovate caller every repo runs. `__ALLOWED_COMMANDS__` is the line
the rollout script fills in or drops.
