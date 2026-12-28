# Conventions for pontiki-ab and yama6a repos

gha holds the shared workflows, composite actions and Renovate presets. The current major is `v2`.
Every `uses:` pins the digest of the newest `v2.<n>.0` tag and names the tag in a comment, such as
`@5aab2e6... # v2.5.0`. Never write `@v2`. Renovate bumps the digest with each new tag.

## Every repo

| thing | rule |
|---|---|
| default branch | left as is, `main` or `master`; nothing in gha reads it |
| `renovate.json5` | extends `github>pontiki-ab/gha:default.json5`, plus `go.json5`, `node.json5` or `php.json5` |
| CI | go-ci, node-ci and php-ci validate the Renovate config as a step. Every other repo validates it inside its `yaml` job |
| `.yamllint.yml` | absent, unless the repo extends `ignore:` |
| `.dockerignore` | next to every Dockerfile |
| `.editorconfig` | none |
| LICENSE | MIT, `Copyright (c) 2026 yama6a`, in every public repo; praxis carries a proprietary notice |
| merges | squash only, offgrid-private also merge commits; squash title `PR_TITLE`, body `BLANK`; head branch deleted on merge |
| auto-merge | on. The org rulesets require the checks below, `strict: false`, no reviews |
| branch protection | org rulesets on the default branch: no deletion, no force push, linear history except in offgrid-private, and the checks of the repo's `required-checks` property |
| Dependabot | off. Renovate is the update path |
| secret scanning | on with push protection in every public repo. A private repo needs a paid licence |
| commits | signed, one-line subject |
| workflows | `GITHUB_TOKEN` in the `env:` of the step that uses it, never in workflow or job `env:`. `actions/checkout` with `persist-credentials: false`, unless a later step pushes with git. Checked by `actions/workflow-security` |

Applied by `scripts/repo-settings.sh`, not by hand. The org security configurations `Public repos` and `Private repos` set Dependabot and secret scanning. Personal repos of yama6a get the same settings from `yama6a/repo-settings`.

## Required-check names

- caller job id = the reusable workflow's short name.
- the reusable workflow's job carries `name:` with that same word.
- GitHub names the context `<caller job id> / <reusable job name>`, so both halves match.

| stack | required contexts |
|---|---|
| Go | `go / go` |
| Node | `node / node` |
| PHP | `php / php` |
| label-driven semver release | `release label` |
| Playwright | `e2e / e2e` |
| shell and config repos | `shell`, `yaml` |
| offgrid, offgrid-private | `ci` |

Never require a conditional job, a single matrix shard, or a job from a push-only workflow: none of
them report on a PR, so the PR sits pending forever.

## CI runs and caches

- CI runs on PRs against the default branch only. A merge to main runs only the build or release workflow.
- A PR reads Actions caches only from its own branch and from main. So main saves them through a weekly
  `warm-cache.yaml` (go-ci `mode: warm-cache`). gooodlet-desktop does the same inside its own `ci.yaml`.
- The Go warm run is on Thursday, shortly after 00:00 UTC. The golangci-lint cache key holds the number of
  7-day periods since 1970-01-01, so it changes every Thursday at 00:00 UTC. A Monday run would leave PRs
  without a lint cache from Thursday on. A lint hit takes 3 to 4 s and a miss takes 25 to 85 s.
- PHP is not cached. A Composer cache saves about 1 s and costs about as much to restore.
- node-ci and docker-build-release do not cache the npm store. A restore saves under 5 s of `npm ci`,
  and a large store restores slower than `npm ci` runs.
- playwright-e2e does not cache the npm store. Measured on 2026-12-06 in bolan-fe, the npm restore took 22 to
  26 s and saved about 2 s of `npm ci`.
- playwright-e2e caches the Playwright browser per version. On GitHub's runners that saved 0 to 3 s in the
  same measurement, because the apt packages install either way. On a runner image that ships the browser's
  system libraries, the shard skips apt and the cache saves the whole install.
- The race detector runs weekly in `race.yaml`, not in PR CI, because it costs too much.
- go-ci runs `go test -count=1`, so Go's test result cache is off. A result is reused only when the test
  binary is identical, and main changes too often for that. A week-old cache saved 2 to 5 s per PR run.
- offgrid-private and offgrid save the Helm chart dependency cache on a push to main that changes a chart.
  The key changes with each chart bump, so a weekly run would miss it. The cache saves about 47 s per PR run.

| question | answer |
|---|---|
| Why not save on every merge? | A workflow cannot skip a run by itself. A merge trigger bills at least 1 minute per merge, even when it only checks for the cache. |
| Why not monthly? | A Go version bump makes the build cache useless until the next warm run. GitHub deletes a cache that no run used for 7 days. |
| Why warm at all, and why is a week-old cache enough? | Measured on 2026-12-06: a fresh cache cuts a PR run by more than half (smm-api 7 to 3 min, bolan-api 6.5 to 2 min). Real PR runs over a week average about 4.3 min, because a dependency bump such as gokit invalidates most of the build cache. The net saving is still about 90 to 300 billed minutes per repo per month, after the warm runs' own 13 to 17. |

## Runners

`AMD64_RUNNER` is an org variable that names the self-hosted amd64 runner set. A repo variable of the same
name overrides it, for example with `ubuntu-26.04-arm` to send one repo back to GitHub's runners. Unset,
every expression below falls back to the GitHub-hosted label.

- A caller of a gha workflow passes `runner: ${{ vars.AMD64_RUNNER }}`.
- A Go `build-push.yaml` passes `runner: ${{ vars.AMD64_RUNNER || 'ubuntu-26.04-arm' }}` to
  docker-build-release, so the release reads the Go cache go-ci saved on the same kind of runner.
- A job the repo defines itself writes `runs-on: ${{ vars.AMD64_RUNNER || '<the label it had>' }}`.
- Such a job's `docker/setup-buildx-action` adds
  `driver: ${{ runner.environment == 'self-hosted' && 'docker' || 'docker-container' }}`.
- A job that may run on a self-hosted runner never uses `docker/setup-qemu-action` or a
  `docker-container` builder. Both emulate another architecture, which our runners must not do.
  `actions/workflow-security` fails such a job.
- The Renovate template passes the registry mirror only when `AMD64_RUNNER` starts with `offgrid-`,
  because only our runner sets reach the mirror.
- `pontiki-ab/arc-runner` builds the runner image. It ships the tool versions that gha pins, so the gha
  installs find them on `PATH` and skip the download. A gha pin bump needs the same bump there.

## Releases

- every semver repo releases through `semver-release.yaml` on each merge to the default branch:
  a Go library, a PHP library and a Helm-chart repo alike. An npm library calls it through
  `npm-release.yaml`. No repo copies the version logic.
- one label vocabulary: every PR carries exactly one of `major`, `minor`, `patch`, `skip-release`.
  The strongest label among the PRs merged since the last tag sets the bump.
- the PR workflow runs `actions/release-label`, required as `release label`, which enforces the
  labels.
- `renovate.json5` sets `labels: ["patch"]`, so Renovate PRs pass the label check.

## Go

- Go 1.27 in `go.mod`, and in the Dockerfile when it compiles. Renovate bumps the `go` directive.
- `uses: pontiki-ab/gha/.github/workflows/go-ci.yaml` on `pull_request` only. PR runs never race.
- go-ci runs: `go mod tidy` drift, `go generate` drift, fmt, golangci-lint with the canonical
  config, vet, `go test -count=1` with coverage, govulncheck, cross-compile amd64 and
  arm64 with `-trimpath`. The `check` mode never uses `-race`.
- `.github/workflows/warm-cache.yaml` calls go-ci with `mode: warm-cache`, weekly on a schedule
  and on `workflow_dispatch`. It fills the caches that PRs and releases read.
- every Go repo has `.github/workflows/race.yaml`, which calls go-ci with `mode: race` weekly on a
  schedule. A failed weekly run alerts through gha-status-exporter.
- each scheduled workflow picks its own minute, never `0`.
- no local `.golangci.yaml`. A repo-specific delta goes in `.golangci.local.yaml`, merged on top.
- a govulncheck finding no released version can clear goes in `.govulncheck-ignore`, one OSV id
  per line, reason after a `#`.
- an API with an `openapi.yaml` sets go-ci's `openapi-required: true` and adds `openapi-required`
  to `make ci`. The check fails on a response property outside `required`.
- tool dependencies: Go 1.24 `tool` directives in `go.mod`. No `tools.go`.
- logging: zap, typed fields. The logger is an unexported struct field or the last constructor
  param, never a package global. `zap.NewNop()` in tests.
- tests: testify, and `github.com/pontiki-ab/pgsandbox` for anything that talks to Postgres: one
  container per test process, a migrated template database, a clone per test.
- image: `.build/Dockerfile`, `gcr.io/distroless/static:nonroot`. A binary that needs an OS
  (shelling out, glibc, CA tooling) uses debian-slim or alpine, digest-pinned.
- a service image compiles on the runner: `docker-build-release.yaml` with `toolchain: go` and
  `runner: ubuntu-26.04-arm`, a `build-command` that writes `dist/linux-<arch>/<binary>` with
  `CGO_ENABLED=0 GOOS=linux GOARCH=<arch> go build -trimpath`, and a Dockerfile that only COPYs
  it. The README section on `docker-build-release.yaml` says why.

- Makefile: a copy of `templates/Makefile.go` from gha, repo extras added below it; `ci` runs
  the same checks as go-ci. A repo sets `BINARY`, and `CMD`, `DIST_ARCHES` or `TEST_FLAGS` only
  where the template default does not fit. `make image` depends on `make dist`.
- a library releases through `semver-release.yaml` with `tag-prefix: v`, as Releases above says.
- a major bump to v2 or higher also changes the module path: the module path ends in `/vN` for
  major `N`, for example `github.com/pontiki-ab/gokit/v3` for `v3.0.0`. The PR with the `major` label
  changes `go.mod` and every import. Without that, Go refuses the new tag.

## PHP

- the `php` constraint in `composer.json` `require` is the support floor: the oldest PHP version
  that still gets security patches on php.net. Renovate has no notion of that date, so `php.json5`
  keeps it off the constraint.
- `config.platform.php` in `composer.json` holds the floor too, so `composer.lock` resolves for
  the oldest supported version.
- `composer.lock` committed, refreshed on every run by Renovate's lock file maintenance.
- a `test` composer script, and every other check CI runs is a composer script too.
- `uses: pontiki-ab/gha/.github/workflows/php-ci.yaml`. Its default PHP versions are every
  version that still gets security patches, now 8.3 to 8.6. A repo with a higher floor passes
  `php-versions`.
- a library releases through `semver-release.yaml` without a `tag-prefix`, as Releases above
  says. Its bare `1.2.3` tags are what Packagist reads.

## Frontend

- npm only, `package-lock.json` committed.
- `.nvmrc` holds `26` and is the only place the Node version is written: no `engines.node`, no
  `node-version` workflow input.
- these scripts all exist, set to `"exit 0"` where the repo has nothing to do:
  `generate`, `lint`, `format:check`, `typecheck`, `test`, `build`.
- prettier, with this `.prettierrc.json` in every repo, and `eslint-config-prettier` last in the
  eslint config so it can turn off the rules that fight it:

```json
{
  "printWidth": 100,
  "singleQuote": true,
  "overrides": [
    { "files": ["*.html", "*.css", "*.json", "*.json5", "*.yaml", "*.yml"], "options": { "singleQuote": false } }
  ]
}
```

- `.prettierignore` lists `package-lock.json` and every generated output dir; prettier reformats
  generated files otherwise and the `generate` drift check then fails on every run.
- API types are generated from the committed spec, and CI fails if the committed output drifts.
- an eslint or TypeScript version hold lives in the repo that has the blocker, with the blocker
  named next to it. Never in the shared Renovate preset.
- `uses: pontiki-ab/gha/.github/workflows/node-ci.yaml` on `pull_request` only.
- a high or critical npm audit advisory no released version can clear goes in
  `.npm-audit-ignore`, one GHSA id per line, reason after a `#`.
- Playwright through `playwright-e2e.yaml`.
- The e2e job runs on the node job's build. The node job passes `upload-build`, and the e2e job
  has `needs: node`.
- serving image and framework are per project.
- React code that more than one frontend uses lives in `@yama6a/reactkit`, from the repo
  pontiki-ab/reactkit. It releases through `npm-release.yaml`.

## Shell

- `#!/usr/bin/env bash` and `set -euo pipefail`.
- `.shellcheckrc` per repo owns the disable policy, one disabled code per line with its reason.
- shfmt `-i 2 -ci -bn -sr`.
- CI: `pontiki-ab/gha/.github/actions/shell-checks`.

## Images

- hadolint with the canonical `.hadolint.yaml`: DL3008 and DL3018 (pinned apt and apk package
  versions) ignored because distros drop old versions from the archive and the digest-pinned base
  image is where reproducibility comes from; DL3006 (untagged `FROM`) ignored because the
  image-builder repos take the base as a build arg on purpose.
- every image goes through `docker-build-release.yaml`, or the multiarch variant when the build
  cannot run under QEMU: hadolint, build with provenance and SBOM, signed attestation (public repos
  only; private needs Enterprise Cloud), GitHub release.
- no container image scanning in CI. Every scan failure was a CVE in a base image or a bundled
  tool that only an upstream release fixes. Each one ended as an ignore entry and an alert nobody
  could act on. Examples:
  - 2026-12-04: bolan-fe failed on 2 OpenSSL CVEs in the distroless base image. Distroless
    rebuilt the image later.
  - 2026-12-05: claudetainer failed on 36 tar CVEs inside the dependencies of renovate.
- these cover the risk instead:
  - Renovate bumps base image digests daily.
  - Alpine images run `apk upgrade` at build.
  - govulncheck and npm audit check the dependencies of the repo in CI.
  - a weekly Claude job reviews the open Renovate PRs, so a base image that stops updating gets
    noticed.
- the cost: a CVE in a base image stays until upstream ships a fix and Renovate bumps the digest.
  No alert fires in between.
- the caller grants `contents: write`, `packages: write`, `id-token: write`,
  `attestations: write`; a `deploy` job in the same file gets `permissions: {}`.
- release versions are integers. A repo that derives its own version passes `version`.

## Helm and Kubernetes

- kubeconform with the CRD catalog, so custom resources validate too.
- charts are deployed by ArgoCD out of offgrid; CI only validates them.
- `pontiki-ab/gha/.github/actions/helm-chart-checks` runs lint, unittest, template, kubeconform.
- `values.schema.json` only on a published chart (longhorn-replica-affinity).
- a repo that publishes its chart releases through `semver-release.yaml` with `tag-prefix: v`
  and `create-release: false`. It pushes the image, then the chart with
  `actions/helm-chart-release`, and tags last with `actions/gh-release`.
- no chart-testing: it diffs against the released chart version, which does not fit charts whose
  version is bumped on every change.
- helm-docs: deferred, not wired up.
- a lib or helper chart validates its inputs in `templates/validate.yaml` with `fail`, and needs a
  values fixture to lint against at all.

## Renovate

- nightly through `renovate.yaml` at 00:13 UTC, caller from `templates/renovate.yaml`, applied
  by `scripts/rollout-renovate-caller.sh`.
- non-major updates are grouped into one PR that arms GitHub's auto-merge and lands on green;
  everything digest-pinned.
- every major gets its own PR and the `dep-major` label, every package replacement its own PR and
  the `dep-swap` label. Neither merges by itself. The weekly `renovate-sweep` session in
  offgrid-private researches both, merges the safe ones and asks the owner about the rest.
- per-repo `packageRules` cover only what is specific to that repo.
