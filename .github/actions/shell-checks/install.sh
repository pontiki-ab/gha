#!/usr/bin/env bash
# Installs the pinned shellcheck and shfmt into /usr/local/bin, unless the one on PATH already is
# that version. Pinned rather than taken from the runner image, which ships shellcheck 0.9.0: a
# runner-image bump would otherwise fail six repos at once. Needs GH_TOKEN.
set -euo pipefail

# renovate: datasource=github-releases depName=koalaman/shellcheck
SHELLCHECK_VERSION=v0.12.0
# renovate: datasource=github-releases depName=mvdan/sh
SHFMT_VERSION=v3.15.0

# shellcheck source=scripts/retry.sh
source "$(dirname "${BASH_SOURCE[0]}")/../../../scripts/retry.sh"
case "$(uname -m)" in
  aarch64) sc_arch=aarch64 shfmt_arch=arm64 ;;
  x86_64) sc_arch=x86_64 shfmt_arch=amd64 ;;
  *) echo "::error::unsupported runner architecture $(uname -m)" && exit 1 ;;
esac
dir="$(mktemp -d)"

# /usr/local/bin comes before /usr/bin on PATH, so the pinned shellcheck wins over the image's.
if command -v shellcheck > /dev/null && [ "$(shellcheck --version | sed -n 's/^version: //p')" = "${SHELLCHECK_VERSION#v}" ]; then
  echo "shellcheck $SHELLCHECK_VERSION is on PATH"
else
  tarball="shellcheck-${SHELLCHECK_VERSION}.linux.${sc_arch}.tar.xz"
  retry_release_download koalaman/shellcheck "$SHELLCHECK_VERSION" "$dir" "$tarball"
  tar -xJf "$dir/$tarball" -C "$dir" --strip-components=1 "shellcheck-${SHELLCHECK_VERSION}/shellcheck"
  sudo mv "$dir/shellcheck" /usr/local/bin/
fi

if command -v shfmt > /dev/null && [ "$(shfmt --version)" = "$SHFMT_VERSION" ]; then
  echo "shfmt $SHFMT_VERSION is on PATH"
else
  retry_release_download mvdan/sh "$SHFMT_VERSION" "$dir" "shfmt_${SHFMT_VERSION}_linux_${shfmt_arch}"
  chmod +x "$dir/shfmt_${SHFMT_VERSION}_linux_${shfmt_arch}"
  sudo mv "$dir/shfmt_${SHFMT_VERSION}_linux_${shfmt_arch}" /usr/local/bin/shfmt
fi

rm -rf "$dir"
shellcheck --version
shfmt --version
