#!/bin/sh
# Builds the skeg_client hex tarball, unpacks it into
# build/package-under-test and runs the live checks against it.
#
#   SKEG_SERVER_MANIFEST=/path/server.json SKEG_CLI_MANIFEST=/path/cli.json ./run.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
repo=$(dirname "$here")
(cd "$repo" && gleam export hex-tarball >/dev/null)
version=$(sed -n 's/^version = "\(.*\)"$/\1/p' "$repo/gleam.toml")
tarball="$repo/build/skeg_client-$version.tar"
pkg="$here/build/package-under-test"
rm -rf "$pkg" "$here/build/tarball"
mkdir -p "$pkg" "$here/build/tarball"
tar -xf "$tarball" -C "$here/build/tarball"
tar -xzf "$here/build/tarball/contents.tar.gz" -C "$pkg"
echo "package $(shasum -a 256 "$tarball" | cut -d' ' -f1) $tarball"
cd "$here"
exec gleam run -m integration
