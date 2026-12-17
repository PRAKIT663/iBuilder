#!/bin/bash
# Run on a trusted Mac from the experiment branch. Never sign link-check.dylib.
set -euo pipefail
set +x
cd "$(dirname "$0")/.."
: "${IBUILDER_HOST_WORKTREE:?Set the full iOS host worktree path}"
for f in load/prebuild_loadable.sh tools/build_host_ios.sh tools/fix_tlv.py; do
  test -f "$IBUILDER_HOST_WORKTREE/$f" || { echo "Missing host input: $f" >&2; exit 2; }
done
test "$(uname)" = Darwin || exit 2
xcrun --sdk iphoneos --show-sdk-version
umask 077
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOST_OUT="$tmp/out" HOST_WORK="$tmp/work"
export NXPOCKET_ENGINE_BASE="$tmp/base-next"
bash scripts/make-next-base.sh "$NXPOCKET_ENGINE_BASE"
bash scripts/build-host-next.sh device
host="$HOST_OUT/host-prebuilt-loadable-ios.dylib"
test -s "$host"
grep -q ib_bc3_cpu "$HOST_WORK/engine/dm/gfx/gl/hle_gl.m"
python3 scripts/inspect-host-022.py "$host" | tee "$tmp/screen"
grep -Fxq 'Requested exports: 48 / 48' "$tmp/screen"
cargo build --locked -p hc-ota --bin hc-ota-host --target-dir "$tmp/rust"
tool="$tmp/rust/debug/hc-ota-host"
"$tool" inspect --host "$host" --platform ios
pack="$tmp/A16-022.ibhost"
# One-use test publisher, not an iOS certificate. No private key on disk.
seed=$(openssl rand -hex 32)
IB_TEST_SEED="$seed" "$tool" pack --host "$host" --key-env IB_TEST_SEED \
  --version 1 --title "A16 BC3 experimental 0.2.2" --engine-base "iBuilder next" \
  --engine-series "A16 test" --engine-label "0601" --out "$pack" \
  --min-build 202612120149 --max-build 202612120149 | tee "$tmp/info"
unset seed
pub=$(awk '/éditeur .*clé portée/ {print $NF}' "$tmp/info")
[[ "$pub" =~ ^[0-9a-f]{64}$ ]]
"$tool" verify --pack "$pack" --trusted "$pub" --chain 1c374d88f11f --build 202612120149 --platform ios
dest="dist/A16-022-$(git rev-parse --short HEAD)-${pub:0:12}"
mkdir -p dist
mkdir "$dest"
cp "$pack" "$dest/"
"$tool" fingerprint "$pub" | tee "$dest/publisher.txt"
shasum -a 256 "$dest/A16-022.ibhost"
