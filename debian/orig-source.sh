#!/bin/bash
# Fetch the upstream artifacts, verify them, and assemble the orig tarballs.
#
# Two tarballs: the binary one becomes the orig, and the HTML documentation
# becomes a "doc" component tarball, which dpkg-source unpacks into doc/.
#
# ON THE CHECKSUMS, because the guarantee is weaker than it looks: upstream
# publishes no .sha256 asset and no build attestation - both were checked, and
# "gh attestation verify" returns 404 for the release artifact. So on a FIRST
# fetch of a new version this writes down what it got, and on every later run
# it checks against what was written down. That catches a retagged release, a
# truncated download and a corrupted mirror. It cannot catch a release that was
# wrong when it was first fetched.
set -euo pipefail

version="${1:?usage: $0 <upstream-version>}"
here="$(cd "$(dirname "$0")" && pwd)"
sums="$here/upstream/checksums"
base="https://github.com/jj-vcs/jj/releases/download/v${version}"
binary="jj-v${version}-x86_64-unknown-linux-musl.tar.gz"
docs="jj-v${version}-docs-html.tar.gz"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cd "$work"
for asset in "$binary" "$docs"; do
    echo "fetching $asset" >&2
    curl -fsSL -o "$asset" "${base}/${asset}"
done

if [ -s "$sums" ] && grep -q " $binary\$" "$sums"; then
    echo "verifying against $sums" >&2
    sha256sum --check --strict "$sums"
else
    echo "NO RECORDED SUMS for $version - writing what was fetched" >&2
    sha256sum "$binary" "$docs" > "$sums"
    cat "$sums" >&2
fi

cp "$binary" "$here/../../jujutsu_${version}.orig.tar.gz"
# The component tarball has to unpack into a directory named for the
# component, so repack the documentation under doc/.
mkdir -p doc && tar xzf "$docs" -C doc
tar --sort=name --owner=root:0 --group=root:0 --mtime="@0" \
    -czf "$here/../../jujutsu_${version}.orig-doc.tar.gz" doc
echo "wrote ../jujutsu_${version}.orig.tar.gz and .orig-doc.tar.gz" >&2
