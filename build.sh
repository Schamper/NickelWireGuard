#!/bin/sh
# Builds dist/KoboRoot.tgz plus static armv7 wg and wireguard-go.
# Needs git, make, go, zig and GNU tar.
set -eu

# wireguard-go master (after 0.0.20250522) for the noise and GRO fixes.
WIREGUARD_GO=b3bc704ef0ee21a36298601a9e1e5ff90377ac52
# wireguard-tools v1.0.20260223
WIREGUARD_TOOLS=49ce333da02056ae7b22ee2aeb6afe8aaed79b19

cd "$(dirname "$0")"
root=$PWD
build=$root/build
dist=$root/dist
tar=$(command -v gtar || command -v tar)
rm -rf "$build" "$dist"
mkdir -p "$build" "$dist"

fetch() {
    git init -q "$build/$1"
    git -C "$build/$1" fetch -q --depth 1 "https://github.com/WireGuard/$1" "$2"
    git -C "$build/$1" -c advice.detachedHead=false checkout -q FETCH_HEAD
}
fetch wireguard-go "$WIREGUARD_GO"
fetch wireguard-tools "$WIREGUARD_TOOLS"

(
    cd "$build/wireguard-go"
    CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 \
        go build -trimpath -ldflags='-s -w -buildid=' -o "$dist/wireguard-go" .
)
make -C "$build/wireguard-tools/src" wg PLATFORM=linux \
    CC="zig cc -target arm-linux-musleabihf -mcpu=cortex_a8" LDFLAGS="-static -s"
cp "$build/wireguard-tools/src/wg" "$dist/wg"

pkg=$build/pkg/mnt/onboard/.adds
mkdir -p "$pkg/wg/bin" "$pkg/nm"
cp src/wg.sh "$pkg/wg/wg.sh"
cp "$dist/wg" "$dist/wireguard-go" "$pkg/wg/bin/"
cp src/nickelmenu "$pkg/nm/wireguard"
chmod 755 "$pkg/wg" "$pkg/wg/bin" "$pkg/wg/wg.sh" "$pkg/wg/bin/"*
chmod 644 "$pkg/nm/wireguard"

epoch=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct 2>/dev/null || echo 0)}
(
    cd "$build/pkg"
    "$tar" -c --format=ustar --sort=name --owner=0 --group=0 --numeric-owner \
        --mtime="@$epoch" mnt/onboard/.adds/wg mnt/onboard/.adds/nm/wireguard
) | gzip -9n > "$dist/KoboRoot.tgz"

cat > "$dist/sources.txt" <<EOF
wireguard-go: https://github.com/WireGuard/wireguard-go/tree/$WIREGUARD_GO
wireguard-tools: https://github.com/WireGuard/wireguard-tools/tree/$WIREGUARD_TOOLS
$(go version), zig $(zig version)
EOF

(cd "$dist" && sha256sum KoboRoot.tgz wg wireguard-go)
