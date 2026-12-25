#!/bin/bash
# Install a pinned Rust toolchain and cargo-deny.
#
# The toolchain comes from the standalone installer tarball on
# static.rust-lang.org, not from rustup: the build images carry one fixed
# toolchain.  rustc, cargo, rust-std, clippy and rustfmt are installed;
# cargo-deny is the static (musl) binary from its GitHub release.  Every
# download is checked against the sha256 recorded below, so a version this
# script has no checksum for is refused: moving to another version means
# adding its checksums here.
#
# dockerfiles/Dockerfile.el{8,9} run it at image build.  It does nothing
# when the given versions are already installed.
#
# Usage: install-rust.bash <rust-version> [<prefix>]      (prefix: /usr/local)

set -euo pipefail

CARGO_DENY_VERSION=0.21.0

rust_version=${1:?usage: install-rust.bash <rust-version> [<prefix>]}
prefix=${2:-/usr/local}
arch=$(uname -m)

# sha256 of rust-<version>-<arch>-unknown-linux-gnu.tar.xz, from
# https://static.rust-lang.org/dist/<that file>.sha256
case "${rust_version}-${arch}" in
    1.100.0-x86_64)  rust_sha256=98ee6bec240e1cfe944f17e7092412dc5ef6e008484bb668c6936d35a7d15acd ;;
    1.100.0-aarch64) rust_sha256=a21f6a21818df07c1e2e7addb570af5444b3fa9dd61e3a207f4fb1c5a5e665c9 ;;
    *)
        echo "ERROR: no sha256 recorded for Rust ${rust_version} on ${arch};" \
             "add it to $0" >&2
        exit 1
        ;;
esac

# sha256 of cargo-deny-<version>-<arch>-unknown-linux-musl.tar.gz, from the
# .sha256 asset of the same release
case "${CARGO_DENY_VERSION}-${arch}" in
    0.21.0-x86_64)  deny_sha256=a2170b854ff697e79e39c4c538981c9c1bdd803addbae6719a4cb66b4585a903 ;;
    0.21.0-aarch64) deny_sha256=47cc5d88d43cd568028080fece02d729f56f0ff8e6c168563ce6589e3c0f4738 ;;
    *)
        echo "ERROR: no sha256 recorded for cargo-deny ${CARGO_DENY_VERSION} on ${arch};" \
             "add it to $0" >&2
        exit 1
        ;;
esac

fetch() {   # fetch <url> <sha256> <file>
    curl --proto '=https' --tlsv1.2 -sSfL --retry 5 -o "$3" "$1"
    echo "$2  $3" | sha256sum --check --quiet -
}

# Prints the version a tool reports, or nothing when it is not installed.
installed() {   # installed <command>...
    "$@" 2>/dev/null | awk '{print $2; exit}' || true
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

if [ "$(installed rustc --version)" = "$rust_version" ] \
   && [ "$(installed cargo --version)" = "$rust_version" ] \
   && cargo clippy --version >/dev/null 2>&1 \
   && cargo fmt --version >/dev/null 2>&1; then
    echo "==> Rust ${rust_version} already installed"
else
    name="rust-${rust_version}-${arch}-unknown-linux-gnu"
    echo "==> Installing Rust ${rust_version} (${arch}) to ${prefix}"
    fetch "https://static.rust-lang.org/dist/${name}.tar.xz" "$rust_sha256" "$tmp/rust.tar.xz"
    tar -xJf "$tmp/rust.tar.xz" -C "$tmp"
    # No rust-docs: the tarball's largest component, and nothing here reads it.
    "$tmp/$name/install.sh" --prefix="$prefix" --disable-ldconfig \
        --components="rustc,cargo,rust-std-${arch}-unknown-linux-gnu,clippy-preview,rustfmt-preview"
fi

if [ "$(installed cargo-deny --version)" = "$CARGO_DENY_VERSION" ]; then
    echo "==> cargo-deny ${CARGO_DENY_VERSION} already installed"
else
    name="cargo-deny-${CARGO_DENY_VERSION}-${arch}-unknown-linux-musl"
    echo "==> Installing cargo-deny ${CARGO_DENY_VERSION} (${arch}) to ${prefix}/bin"
    fetch "https://github.com/EmbarkStudios/cargo-deny/releases/download/${CARGO_DENY_VERSION}/${name}.tar.gz" \
        "$deny_sha256" "$tmp/cargo-deny.tar.gz"
    tar -xzf "$tmp/cargo-deny.tar.gz" -C "$tmp"
    install -m 0755 "$tmp/$name/cargo-deny" "$prefix/bin/cargo-deny"
fi

rustc --version
cargo --version
cargo clippy --version
cargo fmt --version
cargo deny --version
