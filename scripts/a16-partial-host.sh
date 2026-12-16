#!/bin/bash
# Build from the pinned iBuilder next base; do not ship a partial host.
set -euo pipefail
root="$PWD"
out="$RUNNER_TEMP/a16-partial"
mkdir -p "$out" report
export GIT_AUTHOR_NAME=probe GIT_COMMITTER_NAME=probe GIT_AUTHOR_EMAIL=probe@example.invalid GIT_COMMITTER_EMAIL=probe@example.invalid
base="$RUNNER_TEMP/a16-base"
bash scripts/make-next-base.sh "$base"
for p in "$root"/engine-patches-next/0[456]*.patch "$root"/engine-patches-next/host/0006*.patch; do
  echo "Applying $(basename "$p")"
  (cd "$base"; patch -p1 --batch --forward --no-backup-if-mismatch < "$p") > "$out/apply.log" || { tail -30 "$out/apply.log"; exit 1; }
done
cd "$base"
grep -F 'DMSH_CHAIN "' dm/gfx/nvn/dmsh_chain.h | tee "$root/report/chain.txt"
grep -q ib_bc3_cpu dm/gfx/gl/hle_gl.m
for src in dm/gfx/gl/hle_gl.m dm/ios/framework/DmGameMarker.m dm/ios/framework/ShellGlue.m; do
  echo "Compiling $src"
  xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=26.0 -fobjc-arc -fblocks -O2 -Idm -Idm/host -Idm/host/tests/memory_profile -Idm/include -Idm/gfx -Idm/ios/Sources -Idm/ios/framework -c "$src" -o "$out/$(basename "$src").o"
done
xcrun libtool -static -o "$out/partial.a" "$out"/*.o
xcrun nm -gUj "$out/partial.a" | sort -u > "$root/report/partial.exports"
xcrun nm -uj "$out/partial.a" | sort -u | comm -23 - "$root/report/partial.exports" > "$root/report/unresolved.txt"
cd "$root"
python3 - <<'PY' | tee report/coverage.txt
import pathlib,re
read=lambda p:pathlib.Path(p).read_text()
gate=read('crates/hc-ota/src/host/gate.rs').split('const REQUIRED_COMMON:')[1].split('#[derive')[0]
required=set(re.findall(r'"(\w+)"',gate))
assert len(required)==18
names={s[1:] for s in read('report/partial.exports').splitlines() if s.startswith('_')}
print('Partial archive, fixture only. Not a host.')
print('Required names present:',len(required & names),'/',len(required))
print('Missing:',sorted(required-names))
print('Chain marker matches:', '1c374d88f11f' in read('report/chain.txt'))
PY
cat report/coverage.txt >> "$GITHUB_STEP_SUMMARY"
