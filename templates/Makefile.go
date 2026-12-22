GO_LINT_CONFIG     ?= .build/golangci.yaml
CANONICAL_LINT_URL := https://raw.githubusercontent.com/pontiki-ab/gha/v2/.golangci.yaml
GOVULNCHECK_URL    := https://raw.githubusercontent.com/pontiki-ab/gha/v2/scripts/govulncheck.sh
OPENAPI_REQ_URL    := https://raw.githubusercontent.com/pontiki-ab/gha/v2/scripts/openapi-required.sh
IMAGE              ?= ghcr.io/pontiki-ab/myapp
BINARY             ?= myapp
CMD                ?= ./cmd/$(BINARY)
DIST_ARCHES        ?= amd64 arm64
TEST_FLAGS         ?=

.PHONY: lint-config generate fmt fmt-check lint vet test cover vuln openapi-required tidy \
	tidy-check generate-check mod dist image ci

lint-config:
	mkdir -p .build
	curl -fsSL $(CANONICAL_LINT_URL) -o .build/canonical-golangci.yaml
	if [ -f .golangci.local.yaml ]; then \
		yq eval-all '. as $$item ireduce ({}; . *+ $$item)' \
			.build/canonical-golangci.yaml .golangci.local.yaml > $(GO_LINT_CONFIG); \
	else \
		cp .build/canonical-golangci.yaml $(GO_LINT_CONFIG); \
	fi

generate:
	go generate ./...

fmt: lint-config
	golangci-lint fmt -c $(GO_LINT_CONFIG)

fmt-check: lint-config
	golangci-lint fmt --diff -c $(GO_LINT_CONFIG)

lint: lint-config
	golangci-lint run ./... -c $(GO_LINT_CONFIG)

vet:
	go vet ./...

test:
	go test ./... -race -count=1 $(TEST_FLAGS)

cover:
	go test ./... -coverprofile=cover.out -covermode=atomic $(TEST_FLAGS)
	go tool cover -func=cover.out | tail -1

# The same wrapper CI runs, so a .govulncheck-ignore entry counts in both places.
vuln:
	mkdir -p .build
	curl -fsSL $(GOVULNCHECK_URL) -o .build/govulncheck.sh
	bash .build/govulncheck.sh

# An API adds this to ci and sets go-ci's openapi-required input.
openapi-required:
	mkdir -p .build
	curl -fsSL $(OPENAPI_REQ_URL) -o .build/openapi-required.sh
	bash .build/openapi-required.sh

tidy:
	go mod tidy

tidy-check:
	go mod tidy
	git diff --exit-code -- go.mod go.sum

generate-check: generate
	git diff --exit-code

mod:
	go get -u -t ./...
	go mod tidy

# CGO off: the distroless/static image has no libc. The go build flags equal go-ci's cross-compile,
# so the release build reads its cache. -ldflags changes only the link step.
dist:
	for arch in $(DIST_ARCHES); do \
		CGO_ENABLED=0 GOOS=linux GOARCH=$$arch go build -trimpath -ldflags='-s -w' \
			-o dist/linux-$$arch/$(BINARY) $(CMD) || exit 1; \
	done

image: dist
	docker buildx build -f .build/Dockerfile -t $(IMAGE) --load .

ci: tidy-check generate-check fmt-check lint vet test vuln
