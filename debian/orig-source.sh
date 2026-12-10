#!/bin/bash
# Fetch everything the build needs and write it as an orig tarball plus two
# components, so dpkg-buildpackage builds offline:
#
#   jujutsu_<v>.orig.tar.gz         upstream's source, at the pinned commit
#   jujutsu_<v>.orig-vendor.tar.gz  every crate, from "cargo vendor --locked"
#   jujutsu_<v>.orig-doc.tar.gz     upstream's published HTML documentation
#
# BUILT FROM SOURCE, NOT REPACKAGED, and the scan is the whole reason. A
# prebuilt Rust binary records nothing about what went into it - unlike Go,
# Rust embeds no module list - so `trivy rootfs` over upstream's published jj
# read zero language-specific files and reported zero findings without having
# looked at any of the 547 crates in it. Building here through
# "cargo auditable" writes that list into a .dep-v0 section, which trivy reads
# as a "rustbinary" target. Six sibling packages in this estate were converted
# for the same reason on 2026-12-09; three of them turned out to be carrying a
# vulnerable crate that the repack had been hiding. This is the seventh.
#
# WHAT THIS GIVES UP, and it is worth being plain about: nothing, uniquely
# among those conversions. Upstream publishes no .sha256 and no attestation
# for the release binary either - both were looked for, and "gh attestation
# verify" returns 404 - so the repack's checksums were only ever sums OBSERVED
# on a first fetch, recorded here. Replacing that with the commit the release
# tag names is a straight improvement: a commit id is upstream's own name for
# the tree, and every clone verifies it on arrival.
#
# THE HTML DOCUMENTATION IS STILL UPSTREAM'S PUBLISHED ARTIFACT, and that is
# deliberate. Building it from source means mkdocs and the Python dependency
# tree that pyproject.toml and uv.lock describe, which is a second toolchain
# and a second supply chain for 9 MB of HTML that no scanner reads as code.
# The binary is what needed a crate list; the prose did not. So the doc
# component keeps the observed-sum arrangement the whole package used to have,
# and debian/upstream/checksums now covers that one asset only.
#
# CRATES ARE VERIFIED BY CARGO, not by a sum recorded here: Cargo.lock carries
# a SHA-256 for every crate, "cargo vendor --locked" refuses to resolve
# anything the lock does not cover, and each vendored crate keeps its
# .cargo-checksum.json, which cargo re-checks on every build. The toolchain
# needs no sums either: apt verified the PPA's signature against a key fetched
# by fingerprint before it installed a byte.
set -euo pipefail

UPSTREAM_GIT=https://github.com/jj-vcs/jj.git

version="${1:?usage: $0 <upstream-version>}"
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/../.."
sums="$here/upstream/checksums"
work="$(mktemp -d)"
trap 'chmod -R u+w "$work" 2>/dev/null || true; rm -rf "$work"' EXIT

# The commit the release tag names, bumped with the version. Read from a file
# rather than hardcoded here so that following a new release touches the
# version, the changelog and this one line, and nothing else.
commit="$(sed -e 's/#.*//' -e '/^[[:space:]]*$/d' \
    "$here/upstream/source-commit" | tr -d '[:space:]')"
if ! printf '%s' "$commit" | grep -qE '^[0-9a-f]{40}$'; then
    echo "FATAL: debian/upstream/source-commit is not a full commit id." >&2
    exit 1
fi

# WHICH RUST, read from debian/control rather than written out here, so the
# compiler is declared in one place only: apt installs what Build-Depends
# names, this uses what apt installed, and debian/rules reads the same line the
# same way. Ubuntu's versioned rust packages install outside PATH, under
# /usr/lib/rust-<x.y>/bin, so the directory has to be named rather than found.
rustc_pkg="$(grep -oE '\brustc-1\.[0-9]+' "$here/control" | head -1 || true)"
if [ -z "$rustc_pkg" ]; then
    echo "FATAL: debian/control's Build-Depends names no rustc-<x.y>, so this" >&2
    echo "script cannot tell which compiler apt was asked for." >&2
    exit 1
fi
RUST_BIN="/usr/lib/rust-${rustc_pkg#rustc-}/bin"
if [ ! -x "$RUST_BIN/cargo" ]; then
    echo "FATAL: ${rustc_pkg} is not installed - no ${RUST_BIN}/cargo." >&2
    echo "Install this package's build dependencies first." >&2
    exit 1
fi
"$RUST_BIN/rustc" --version >&2

export SOURCE_DATE_EPOCH
SOURCE_DATE_EPOCH="$(dpkg-parsechangelog -l "$here/changelog" -STimestamp)"

# Reproducible archives, dated from debian/changelog rather than 1970.
# Not --mtime="@0": dpkg-deb clamps mtimes DOWN to SOURCE_DATE_EPOCH and will
# not raise one, so a 1970 tree ships files dated 1970 and lintian calls every
# one of them ancient. The repack this replaces packed at @0 and then had to
# raise 60 timestamps back up in debian/rules; dating the archive correctly
# here is the fix that step was working around.
pack() { # <directory under $work> <output>
    tar -C "$work" --sort=name --owner=0 --group=0 --numeric-owner \
        --mtime="@$SOURCE_DATE_EPOCH" -cf - "$1" | gzip -n > "$2"
    echo "wrote $(basename "$2")" >&2
}

echo "cloning jj ${version} at ${commit}" >&2
# No --no-tags: with --branch naming an annotated tag, git then leaves
# refs/tags/<tag> pointing at a tag object it never fetched and warns "is not
# a commit!" on every later read of the repository. The shallow clone fetches
# only this tag's objects anyway.
git -c advice.detachedHead=false clone --quiet --depth 1 \
    --branch "v${version}" "$UPSTREAM_GIT" "$work/clone"
got="$(git -C "$work/clone" rev-parse HEAD)"
if [ "$got" != "$commit" ]; then
    echo "REFUSING: tag v${version} is not the commit this packaging pins." >&2
    echo "  pinned: $commit" >&2
    echo "  found:  $got" >&2
    echo "Upstream moved the tag, or the version is wrong. Read the" >&2
    echo "difference before raising debian/upstream/source-commit." >&2
    exit 1
fi
# A submodule would make the tree above incomplete without saying so, and the
# build would fail much later with a missing path. Refuse while it is cheap to
# understand.
if [ -e "$work/clone/.gitmodules" ]; then
    echo "REFUSING: upstream now uses submodules, which this script does" >&2
    echo "not fetch. The orig would be missing their contents." >&2
    exit 1
fi
test -f "$work/clone/Cargo.lock" || {
    echo "REFUSING: no Cargo.lock at ${commit}, so the crate set is not" >&2
    echo "pinned and --locked below could not hold anything to account." >&2
    exit 1
}
# THE MARKDOWN DOCUMENTATION IS COMPILED IN, which is not obvious and would be
# a baffling failure if it ever went away: cli/src/commands/help.rs reads
# docs/*.md with include_str!, so "jj help revsets" is the file's contents
# embedded at build time. A source tree missing docs/ fails to compile, not to
# document. Checked here, where the message can say so.
for doc in bookmarks config filesets glossary revsets templates tutorial; do
    test -f "$work/clone/docs/${doc}.md" || {
        echo "REFUSING: docs/${doc}.md is missing from the source tree," >&2
        echo "and cli/src/commands/help.rs embeds it with include_str!." >&2
        exit 1
    }
done
rm -rf "$work/clone/.git"
mv "$work/clone" "$work/jujutsu-${version}"

echo "vendoring crates" >&2
# --locked, so this cannot quietly resolve to a crate Cargo.lock does not
# name. CARGO_HOME inside $work keeps the registry cache out of $HOME.
#
# The component is named "vendor", which is safe here and is NOT safe
# everywhere: a dpkg source component unpacks into a directory named after the
# component, so on the sibling atuin package - whose upstream carries its own
# vendor/ holding a patched path dependency - the two merged and the build
# failed on a missing .cargo-checksum.json. jj's tree has no vendor/ directory,
# checked below rather than assumed.
test -e "$work/jujutsu-${version}/vendor" && {
    echo "REFUSING: upstream now ships a vendor/ directory, which the" >&2
    echo "orig-vendor component would unpack on top of. Rename the" >&2
    echo "component - see atuin-debian, which uses debvendor." >&2
    exit 1
}
( cd "$work/jujutsu-${version}" \
  && CARGO_HOME="$work/cargohome" PATH="$RUST_BIN:$PATH" \
     cargo vendor --locked "$work/vendor" >/dev/null )
echo "vendored $(find "$work/vendor" -maxdepth 1 -mindepth 1 -type d | wc -l) crates" >&2

echo "fetching the published HTML documentation" >&2
docs="jj-v${version}-docs-html.tar.gz"
curl -fsSL -o "$work/$docs" \
    "https://github.com/jj-vcs/jj/releases/download/v${version}/${docs}"
if [ -s "$sums" ] && grep -q " $docs\$" "$sums"; then
    echo "verifying against $sums" >&2
    ( cd "$work" && sha256sum --check --strict --ignore-missing "$sums" )
else
    echo "NO RECORDED SUM for $docs - writing what was fetched" >&2
    ( cd "$work" && sha256sum "$docs" ) > "$sums"
    cat "$sums" >&2
fi
# The component tarball has to unpack into a directory named for the
# component, so repack the documentation under doc/. Not docs/ - that is the
# source tree's own markdown, which the binary compiles in.
mkdir -p "$work/doc" && tar xzf "$work/$docs" -C "$work/doc"

pack "jujutsu-${version}" "$out/jujutsu_${version}.orig.tar.gz"
pack vendor "$out/jujutsu_${version}.orig-vendor.tar.gz"
pack doc "$out/jujutsu_${version}.orig-doc.tar.gz"
