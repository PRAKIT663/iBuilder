#!/bin/bash
# Build from the pinned iBuilder next base; do not ship a partial host.
set -euo pipefail
root="$PWD"
out="$RUNNER_TEMP/a16-partial"
mkdir -p "$out" report
export GIT_AUTHOR_NAME=probe GIT_COMMITTER_NAME=probe GIT_AUTHOR_EMAIL=probe@example.invalid GIT_COMMITTER_EMAIL=probe@example.invalid
base="$RUNNER_TEMP/a16-base"
for attempt in 1 2 3; do
  log="$out/sync-$attempt.log"
  base="$RUNNER_TEMP/a16-base-$attempt"
  if ENGINE_SYNC_DIR="$out/sync-$attempt" bash scripts/make-next-base.sh "$base" 2>&1 | tee "$log"; then
    break
  fi
  if [[ "$attempt" == 3 ]] || ! grep -Eqi 'invalid index-pack output|early EOF|connection reset|timed out|HTTP 5[0-9]{2}|RPC failed' "$log"; then
    exit 1
  fi
  sleep "$((attempt * 10))"
done
for p in "$root"/engine-patches-next/0[456]*.patch "$root"/engine-patches-next/host/0*.patch; do
  # Probe only: use the upstream controller when the custom load frontend
  # is absent. Do not install remap/geometry hooks without their providers.
  case "${p##*/}" in
    0012-touch-layout-hook.patch|0013-controllers-players-remap.patch)
      echo "Probe: stock DmGamepad, not applying ${p##*/}" | tee -a "$root/report/controller-mode.txt"
      continue ;;
  esac
  echo "Applying $(basename "$p")"
  (cd "$base"; patch -p1 --batch --forward --no-backup-if-mismatch < "$p") > "$out/apply.log" || { tail -30 "$out/apply.log"; exit 1; }
done
cd "$base"
grep -F 'DMSH_CHAIN "' dm/gfx/nvn/dmsh_chain.h | tee "$root/report/chain.txt"
grep -q ib_bc3_cpu dm/gfx/gl/hle_gl.m
export LC_ALL=C
# Locate UI and backend providers even if Metal toolchain setup fails.
grep -rnE --include='*.swift' --include='*.m' --include='*.c' --include='*.h' --include='*.mm' --include='*.patch' 'dm_pad_(capture|geo_user|share_pressed|user_map|user_opacity)|dm_vk_(wake_)?teardown|dm_cheat_scanner_teardown|dm_prewarm_upload_schedule' dm/ios dm/gfx dm/host "$root/engine-patches-next" | cut -c1-200 | head -100 || true
if ! xcrun --sdk iphoneos metal --version >/dev/null 2>&1; then
  xcodebuild -downloadComponent MetalToolchain
fi
make -s -C dm/host host_msl GAME=01006CF00CF60000 MSL_SDK=iphoneos PYTHON="$(command -v python3)"
test -s dm/host/gen/msl-iphoneos/host_msl_gen.h
cp "$root/scripts/a16-host/"*.m dm/ios/framework/
# hle_nvn.c consumes profile fields absent from the memory-only test header.
# Only used by this test archive. Not an actual game profile.
cat >> dm/host/tests/memory_profile/game_profile.h <<'HEADER'

#ifndef DM_GAME_TEX_COPY_STAGING_PC
#define DM_GAME_TEX_COPY_STAGING_PC 0
#define DM_GAME_TEX_COPY_STAGING_BUILD ""
#endif
#ifndef DM_GAME_FPS_MAX
#define DM_GAME_FPS_MAX 30
#endif
#ifndef DM_GAME_UPSCALER_N
#define DM_GAME_UPSCALER_N 0
#endif
#ifndef DM_GAME_UPSCALER_KEYS
#define DM_GAME_UPSCALER_KEYS ""
#endif
#ifndef DM_GAME_LAUNCH_PARAM
#define DM_GAME_LAUNCH_PARAM ""
#endif
#ifndef DM_GAME_MODULES
#define DM_GAME_MODULES {"main"}
#endif
#ifndef DM_GAME_BUILD_MODULES
#define DM_GAME_BUILD_MODULES {"", "main"}
#endif
#ifndef DM_GAME_NMOD
#define DM_GAME_NMOD 1
#endif
#ifndef DM_GAME_ID
#define DM_GAME_ID "0000000000000000"
#endif
#ifndef DM_GAME_UE_FPS_CVAR
#define DM_GAME_UE_FPS_CVAR "t.MaxFPS"
#endif
#ifndef DM_GAME_NAME
#define DM_GAME_NAME "A16 compile probe"
#endif
#ifndef DM_GAME_ROMFS_MARKER
#define DM_GAME_ROMFS_MARKER ""
#endif
#ifdef IB_PROBE_VALIDATE_PROFILE
static const char *const ib_modules[] = DM_GAME_MODULES;
static const struct {const char *build, *mods;} ib_rows[] = { DM_GAME_BUILD_MODULES };
_Static_assert(sizeof(ib_modules)/sizeof(ib_modules[0]) == DM_GAME_NMOD, "module count mismatch");
_Static_assert(sizeof(DM_GAME_ID)==17, "fixture ID length mismatch");
static const char *const ib_params[] = {DM_GAME_NAME, DM_GAME_ROMFS_MARKER, DM_GAME_LAUNCH_PARAM, DM_GAME_UE_FPS_CVAR};
#endif
HEADER
# Validate the memory fixture separately before building the decoder.
xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=26.0 -std=gnu11 -x c -fsyntax-only -DIB_PROBE_VALIDATE_PROFILE -Idm -Idm/host -Idm/include -include stdint.h -include stddef.h -include stdbool.h dm/host/tests/memory_profile/game_profile.h
echo "Test profile syntax and module count verified"
# Compile vendored decoder for device, never link macOS/Homebrew libraries.
third="$base/dm/third_party"
if ! test -f "$third/libvpx/vpx/vpx_decoder.h"; then third="$root/nx/dm/third_party"; fi
export VPX="$third/libvpx" VPXOBJ="$out/vpx"
test -f "$VPX/vpx/vpx_decoder.h"
mkdir -p "$VPXOBJ"
find "$VPX" -type f -name '*.c' -print0 | xargs -0 -P 3 -n 1 bash -ec '
  rel=${1#"$VPX"/}
  xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=26.0 -O2 -I"$VPX" -I"$VPX/config" -c "$1" -o "$VPXOBJ/${rel//\//_}.o"
' _
xcrun libtool -static -o "$out/libvpx.a" "$VPXOBJ"/*.o
xcrun lipo "$out/libvpx.a" -verify_arch arm64
xcrun lipo -info "$out/libvpx.a"
# Same decoder source selection as dm/host/Makefile, targeting iPhoneOS.
export DAV="$third/dav1d" DAVOBJ="$out/dav1d"
mkdir -p "$DAVOBJ"
for f in "$DAV"/src/*.c "$DAV"/src/arm/cpu.c "$DAV"/config/tmpl/*.c "$DAV"/src/arm/64/*.S; do
  case "$f" in *_tmpl.c|*_tmpl.S|*/util.S) continue;; esac
  test -f "$f" || { echo "Missing dav1d source: $f" >&2; exit 1; }
  printf '%s\0' "$f"
done | xargs -0 -P 3 -n 1 bash -ec '
  rel=${1#"$DAV"/}
  xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=26.0 -O2 -fvisibility=hidden -fomit-frame-pointer -fno-align-functions -I"$DAV" -I"$DAV/include" -I"$DAV/config" -c "$1" -o "$DAVOBJ/${rel//\//_}.o"
' _
xcrun libtool -static -o "$out/libdav1d.a" "$DAVOBJ"/*.o
xcrun lipo "$out/libdav1d.a" -verify_arch arm64
python3 - <<'PY'
from pathlib import Path
p=Path('dm/gfx/nvn/nvn_mtl.m')
s=p.read_text()
# SDK 26 lacks the optional iOS 27 MetalFX declarations. Retain real
# selector dispatch and the engine's existing availability checks.
import re
offsets=[prefix+axis for prefix in ('colorContentOffset','depthContentOffset','motionContentOffset','reactiveMaskContentOffset','outputOffset') for axis in 'XY']
decl=['#import <Metal/Metal.h>', '@protocol IBFXOptional27 <NSObject>', '@property(readonly) MTLTextureUsage reactiveMaskTextureUsage;']
for key in ['outputResolutionMotionVectorsEnabled']+offsets:
    obj='d' if key.startswith('output') and key.endswith('Enabled') else 'sc'
    typ='BOOL' if obj=='d' else 'NSUInteger'
    setter='set'+key[0].upper()+key[1:]+':'
    decl.append('- (void)'+setter+'('+typ+')value;')
    def guarded(m):
        return ('{ if ([(id)'+obj+' respondsToSelector:@selector('+setter+')]) [(id<IBFXOptional27>)'+obj+' '+setter+m.group(1)+']; }')
    s,n=re.subn(r'\b'+obj+r'\.'+key+r'\s*=\s*([^;]+);',guarded,s)
    assert n==(2 if obj=='d' else 1), (key,n)
assert s.count('sc.reactiveMaskTextureUsage')==2
s=re.sub(r'\b(mask_usage|u) = sc\.reactiveMaskTextureUsage;',r'{ if ([(id)sc respondsToSelector:@selector(reactiveMaskTextureUsage)]) \1 = [(id<IBFXOptional27>)sc reactiveMaskTextureUsage]; }',s)
assert 'sc.reactiveMaskTextureUsage' not in s
s='\n'.join(decl+['@end',s])
prop='maximumConcurrentCompilationTaskCount'
assert s.count('g_dev.'+prop)==3
# Existing calls all check respondsToSelector: before sending this message.
p.write_text('#import <Foundation/Foundation.h>\n@protocol IBMetalConcurrency <NSObject>\n@property(readonly) NSUInteger '+prop+';\n@end\n'+s.replace('g_dev.'+prop,'((id<IBMetalConcurrency>)g_dev).'+prop))
PY
python3 - "$root" <<'PY' | tee "$root/report/providers.txt"
from pathlib import Path
import sys,re
gate=(Path(sys.argv[1])/'crates/hc-ota/src/host/gate.rs').read_text().split('const REQUIRED_COMMON:')[1].split('#[derive')[0]
names=set(re.findall(r'"(\w+)"',gate))
pattern=re.compile(r'\b('+'|'.join(names)+r')\s*\([^;{}]*\)\s*\{')
for d in ('dm/host','dm/ios','dm/gfx'):
    for p in Path(d).rglob('*'):
        if p.suffix not in ('.c','.m','.mm','.swift','.cpp') or 'tests' in p.parts: continue
        src=p.read_text(errors='replace')
        for name in set(pattern.findall(src)) | (names & set(re.findall(r'@_cdecl\("(\w+)"\)',src))):
            print(name,p)
PY
{ printf '%s\n' dm/gfx/gl/hle_gl.m dm/ios/framework/DmGameMarker.m dm/ios/framework/FrontAdapter.m dm/ios/framework/BootMenu.m dm/ios/framework/ShellGlue.m dm/host/hle_audio.c dm/host/hle_fs.c dm/ios/Sources/DmGamepad.m dm/gfx/nvn/nvn_mtl.m
  printf '%s\n' dm/gfx/nvn/msl_mount.c dm/gfx/nvn/host_msl.m
  for asm in dm/host/entry.S dm/gfx/nvn/*.S; do
    if test -f "$asm"; then printf '%s\n' "$asm"; fi
  done
  awk '$2 ~ /\.(c|m)$/ {print $2}' "$root/report/providers.txt"
} | sort -u > "$out/src"
# Preserve the stock pre-iOS-27 motion path when using the iOS 26 SDK.
python3 - <<'PY'
from pathlib import Path
# This test compiles neither the Swift menu/upload services nor Vulkan.
# Exclude only their lifecycle statements from the temporary NVN/GL build.
import re
for filename, hook, count in [
    ("dm/ios/Sources/front_ios.m","dm_cheat_scanner_teardown",4),
    ("dm/ios/Sources/front_ios.m","dm_prewarm_upload_schedule",2),
]:
    f=Path(filename)
    src=f.read_text()
    pattern=r'(?m)(^|[;{}])([ \t]*)(?:if\s*\(!self\.view\.window\)\s*)?'+hook+r'\s*\(\s*\)\s*;'
    changed,n=re.subn(pattern,r'\1\2',src)
    if n!=count:
        print([line for line in src.splitlines() if hook in line])
        raise SystemExit(f"Unexpected {hook} sites: {n} vs {count}")
    f.write_text(changed)
    print(f"Probe excludes {hook}: {n} calls; no provider compiled")
p=Path("dm/ios/Sources/DmGamepad.m")
lines=p.read_text().splitlines(True)
assert sum('g_motion.deviceMotionBody =' in l for l in lines)==2
p.write_text(''.join('#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000\n'+l+'#endif\n' if 'g_motion.deviceMotionBody =' in l else l for l in lines))
PY
cp "$out/src" "$out/batch"
for round in 1 2 3 4 5 6; do
while read -r src; do
  # NVN and Vulkan provide alternative suspend implementations.
  if [[ "$src" == dm/gfx/vk/hle_vk.m ]]; then continue; fi
  extra=()
  case "$src" in *.m) extra=(-fobjc-arc);; *.c) extra=(-std=gnu11);; *.S) extra=(-x assembler-with-cpp);; *) echo "Unexpected source: $src" >&2; exit 1;; esac
  if [[ "$src" == dm/host/main.c ]]; then extra+=(-Dmain=dm_main); fi
  # The embedded app supplies the layer via dm_front_set_layer in FrontAdapter.
  # Namespace only the standalone UIKit frontend's own getter and internal calls.
  if [[ "$src" == dm/ios/Sources/front_ios.m ]]; then
    extra+=(-Dfront_metal_layer=ib_standalone_front_metal_layer)
  fi
  echo "Compiling $src"
  flags=(-arch arm64 -miphoneos-version-min=26.0 "${extra[@]}" -fblocks -Idm/host/gen/msl-iphoneos -I"$VPX" -I"$third/dav1d/include" -I"$third/opus/include" -I"$third/stb_vorbis" -Idm/gfx/nvn/include -Idm/third_party/vulkan-headers/include -Idm/gfx/nvn -Idm/ios -Idm/gfx/tex -O2 -Idm -Idm/host -Idm/host/tests/memory_profile -Idm/include -Idm/gfx -Idm/ios/Sources -Idm/ios/framework)
  input="$src"
  case "$src" in
    dm/gfx/nvn/nvn_mtl.m|dm/gfx/nvn/hle_nvn.c)
      # Resolve included fragments and macros before matching the NVN-only probe.
      if [[ "$src" == *.m ]]; then hook=dm_vk_teardown; ext=mi; else hook=dm_vk_wake_teardown; ext=i; fi
      input="$out/$hook.$ext"
      xcrun --sdk iphoneos clang "${flags[@]}" -E "$src" -o "$input"
      python3 - "$input" "$hook" <<'PY'
import re,sys,pathlib
p=pathlib.Path(sys.argv[1])
hook=sys.argv[2]
s=p.read_text()
rx=r'(?m)(^|[;{}])([ \t]*)'+re.escape(hook)+r'\s*\(\s*\)\s*;'
new,n=re.subn(rx,r'\1\2',s)
if n!=1:
    print([l[:250] for l in s.splitlines() if hook in l][:10])
    raise SystemExit(f"Expected one standalone {hook} call, got {n}")
p.write_text(new)
print(f"NVN-only probe: excluded {hook} from expanded translation unit")
PY
      ;;
  esac
  if ! xcrun --sdk iphoneos clang "${flags[@]}" -c "$input" -o "$out/${src//\//_}.o" 2>"$out/diagnostics"; then
    echo "FAILED $src" | tee -a "$root/report/failed.txt"
    cat "$out/diagnostics" >> "$root/report/failed.txt"
    grep -E -C 2 '(fatal )?error:' "$out/diagnostics" || tail -40 "$out/diagnostics"
  fi
done < "$out/batch"
xcrun libtool -static -o "$out/partial.a" "$out"/*.o
xcrun nm -gUj "$out/partial.a" | sort -u > "$root/report/partial.exports"
xcrun nm -uj "$out/partial.a" | sort -u | comm -23 - "$root/report/partial.exports" > "$root/report/unresolved.txt"
  if [[ "$round" == 6 ]]; then break; fi
  python3 - "$out" "$root/report/unresolved.txt" <<'PY' > "$out/batch"
import sys,re,pathlib,collections
P=pathlib.Path
seen=set((P(sys.argv[1])/'src').read_text().splitlines())
wanted={n[1:] for n in P(sys.argv[2]).read_text().splitlines() if n.startswith('_')}
providers=collections.defaultdict(set)
rx=re.compile(r'(?m)^[ \t]*(?!static\b|if\b|while\b|return\b)[\w* \t]+?[ \t*](\w+)\s*\([^;{}]*\)\s*\{')
for folder in ['dm/host','dm/gfx','dm/ios/Sources','dm/ios/framework']:
    for p in P(folder).rglob('*'):
        if p.suffix not in ('.c','.m') or set(p.parts)&{'tools','tests','vk','test','macos','windows','linux'} or p.name in ('main.m','main.c'): continue
        for name in wanted.intersection(rx.findall(p.read_text(errors='replace'))):
            providers[name].add(str(p))
batch={next(iter(v)) for v in providers.values() if len(v)==1}
if 'dm_main' in wanted: batch.add('dm/host/main.c')
for src in sorted(batch-seen): print(src)
PY
  test -s "$out/batch" || break
  cat "$out/batch" | tee -a "$out/src"
done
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
if test -s report/failed.txt || ! grep -q "^Missing: \[\]$" report/coverage.txt || ! grep -q "matches: True" report/coverage.txt; then echo "::error::Incomplete host; packaging blocked"; exit 1; fi

# Never use dynamic_lookup or ship this fixture. Identify outstanding link dependencies.
if ! xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=26.0 -dynamiclib -Wl,-undefined,error -Wl,-all_load "$out/partial.a" "$out/libvpx.a" "$out/libdav1d.a" -framework Foundation -framework UIKit -framework Metal -framework CoreMotion -framework QuartzCore -framework GameController -framework AVFoundation -framework CoreAudio -framework AudioToolbox -framework CoreHaptics -framework Accelerate -framework ImageIO -framework CoreText -framework UniformTypeIdentifiers -framework CoreGraphics -framework MetalFX -framework CoreBluetooth -framework CoreMedia -framework CoreVideo -framework VideoToolbox -framework Photos -framework UserNotifications -framework WebKit -framework Network -lz -lc++ -o "$out/link-check.dylib" 2> report/link.txt; then
  head -100 report/link.txt
  grep -rnE --include='*.m' --include='*.c' --include='*.swift' --include='*.h' 'dm_vk_(wake_)?teardown|dm_prewarm_upload_schedule|dm_cheat_scanner_teardown' "$base/dm" | grep -v '/tests/' | head -40 || true
  grep -rnE --include='*.c' --include='*.m' --include='*.mm' --include='*.swift' --include='*.cpp' 'dm_cheat_scanner_teardown|dm_pad_user_map|dm_pad_capture|dm_prewarm_upload_schedule|host_msl_lib|dm_vk_teardown' "$base/dm" | grep -v '/tests/' | head -60 || true
  echo "::error::Unresolved host dependencies. No pack generated."
  exit 1
fi
echo 'NVN/GL-only test, stock controls; no Swift cheat scanner, prewarm upload or Vulkan. Not an installable engine.' | tee -a "$GITHUB_STEP_SUMMARY"
python3 scripts/inspect-host-022.py "$out/link-check.dylib" > report/host-check.txt || { cat report/host-check.txt; exit 1; }
cat report/host-check.txt | tee -a "$GITHUB_STEP_SUMMARY"
if ! grep -Fxq 'Requested exports: 48 / 48' report/host-check.txt; then
  echo "::error::Incomplete 0.2.2 export contract"
  exit 1
fi

# Exercise loader layout and signed pack compatibility without publishing a test host.
bash scripts/a16-device-roundtrip.sh
