#!/bin/bash
# Package only the real EU profile, never a memory-profile probe.
set -euo pipefail
set +x
umask 077
out="${RUNNER_TEMP:?}/a16-partial"
test -s "$out/partial.a"
test -s "$out/storm4-profile.h"
grep -Fq '#define DM_GAME_ID "01006CF00CF60000"' "$out/storm4-profile.h"
tmp=$(mktemp -d "$RUNNER_TEMP/ota.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
say(){ echo "$*"; }
die(){ echo "::error::$*" >&2; exit 1; }
HOST_DC_MARGIN=0x10000
LAYOUT_NOTE=''
# Keep the same segment checks as scripts/build-host.sh.
check_layout() {   # <dylib> <kind>
  local dyl="$1" kind="$2" rows name vm sz a
  rows="$(otool -l "$dyl" | awk '$1=="segname" {n=$2} $1=="vmaddr" && n!="" {a=$2} $1=="vmsize" && n!="" {print n, a, $2; n=""}')"
  [ -n "$rows" ] || die "$kind: otool -l shows no segment of $dyl"
  local text_end=0 dc_a="" dc_e=0 dd_a="" prev_end=0 prev_n="" min_high="" gap
  while read -r name vm sz; do
    vm=$((vm)); sz=$((sz))
    [ "$name" = __PAGEZERO ] && continue
    [ $vm -ge $prev_end ] || die "$kind: segment $name at $(printf '%#x' $vm) overlaps $prev_n, which ends at $(printf '%#x' $prev_end)"
    prev_end=$((vm + sz)); prev_n="$name"
    case "$name" in
      __TEXT) text_end=$((vm + sz)) ;;
      __DATA_CONST) dc_a=$vm; dc_e=$((vm + sz)) ;;
      __DATA) dd_a=$vm ;;
    esac
  done <<< "$rows"
  [ -n "$dc_a" ] && [ -n "$dd_a" ] || die "$kind: the host has no __DATA_CONST / __DATA (the assembler needs both)"
  for a in $dc_a $dd_a; do
    [ $a -ge $((0x10000000)) ] && [ $((a % 0x4000)) -eq 0 ] || die "$kind: a high segment is at $(printf '%#x' $a): not high on a 16 KiB page (the prebuild must place __DATA_CONST and __DATA with -segaddr)"
  done
  min_high=$dc_a; [ $dd_a -lt $min_high ] && min_high=$dd_a
  gap=$((min_high - text_end))
  [ $gap -ge $((${HOST_GAP_MIN:-0x40000000})) ] || die "$kind: the gap for the game is $(printf '%#x' $gap) bytes ([$(printf '%#x' $text_end), $(printf '%#x' $min_high))), under HOST_GAP_MIN $((${HOST_GAP_MIN:-0x40000000}))"
  if [ $dc_a -lt $dd_a ]; then
    local room=$((dd_a - dc_e)) need=$((${HOST_DC_MARGIN:-0}))
    [ $room -ge $need ] || die "$kind: __DATA_CONST ends at $(printf '%#x' $dc_e), $(printf '%#x' $room) bytes below __DATA at $(printf '%#x' $dd_a); the margin required is $(printf '%#x' $need) (HOST_DC_MARGIN). Lower DM_DATA_CONST_ADDR (a 16 KiB multiple) and rebuild"
    say "   layout: __TEXT ends $(printf '%#x' $text_end), game gap $(printf '%#x' $gap) bytes, __DATA_CONST $(printf '%#x' $dc_a)-$(printf '%#x' $dc_e) ($(printf '%#x' $((dc_e - dc_a))) bytes), $(printf '%#x' $room) bytes of room below __DATA at $(printf '%#x' $dd_a) (margin required $(printf '%#x' $need))"
  else
    say "   layout: __TEXT ends $(printf '%#x' $text_end), game gap $(printf '%#x' $gap) bytes, __DATA at $(printf '%#x' $dd_a) below __DATA_CONST at $(printf '%#x' $dc_a)"
  fi
  LAYOUT_NOTE="$LAYOUT_NOTE$kind: __DATA_CONST $(printf '%#x' $dc_a) size $(printf '%#x' $((dc_e - dc_a))), __DATA $(printf '%#x' $dd_a), game gap $(printf '%#x' $gap) bytes; "
}
cargo build --locked -p ibuilder-macho --bin ibuilder-fix-tlv -p hc-ota --bin hc-ota-host --target-dir "$tmp/tools"
bin="$tmp/tools/debug"
link_device(){
  xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=26.0 -dynamiclib -Wl,-undefined,error -Wl,-all_load "$out/partial.a" "$out/libvpx.a" "$out/libdav1d.a" -framework Foundation -framework UIKit -framework Metal -framework CoreMotion -framework QuartzCore -framework GameController -framework AVFoundation -framework CoreAudio -framework AudioToolbox -framework CoreHaptics -framework Accelerate -framework ImageIO -framework CoreText -framework UniformTypeIdentifiers -framework CoreGraphics -framework MetalFX -framework CoreBluetooth -framework CoreMedia -framework CoreVideo -framework VideoToolbox -framework Photos -framework UserNotifications -framework WebKit -framework Network -lz -lc++ -Wl,-install_name,@rpath/host-prebuilt.dylib -Wl,-fixup_chains -Wl,-headerpad,0x4000 "$@"
}
host="$tmp/device.dylib"
link_device -o "$tmp/natural.dylib"
link_device -Wl,-segaddr,__DATA_CONST,0x7ffc0000,-segaddr,__DATA,0x80000000 -o "$host"
"$bin/ibuilder-fix-tlv" "$tmp/natural.dylib" "$host"
check_layout "$host" ios
codesign --force --sign - --timestamp=none "$host"
codesign --verify --strict "$host"
# Stage 4 expands starts_in_image for the game segments. Check the signed host.
python3 - "$host" <<'PY' | tee report/chained-fixups.txt
import struct, sys
from pathlib import Path
b=Path(sys.argv[1]).read_bytes()
u=lambda i: struct.unpack_from('<I',b,i)[0]
def require(ok,msg):
    if not ok: raise SystemExit('Stage 4 preflight: '+msg)
require(u(0)==0xfeedfacf,'not thin Mach-O 64')
pos=32
end=pos+u(20)
fix=[]
segments=0
for _ in range(u(16)):
    cmd,size=u(pos),u(pos+4)
    require(size>=8 and pos+size<=end<=len(b),'invalid load command')
    segments+=int(cmd==0x19)
    if cmd==0x80000034:
        require(size>=16,'truncated fixups command')
        fix.append((u(pos+8),u(pos+12)))
    pos+=size
require(pos==end and len(fix)==1,'expected one LC_DYLD_CHAINED_FIXUPS')
offset,size=fix[0]
require(offset>=end and size>=32 and offset+size<=len(b),'invalid fixups range')
start=u(offset+4)
require(28<=start<=size-4,'invalid starts offset')
count=u(offset+start)
require(0<count<=segments and start+4+4*count<=size,'invalid starts table')
print('LC_DYLD_CHAINED_FIXUPS:',size,'bytes;',count,'segment slots')
PY
python3 scripts/inspect-host-022.py "$host" | tee report/segmented.txt
grep -Fxq 'Requested exports: 48 / 48' report/segmented.txt
tool="$bin/hc-ota-host"
"$tool" inspect --host "$host" --platform ios
pack="$tmp/Storm4-EU-A16-022.ibhost"
IB_TEST_SEED="$(openssl rand -hex 32)" "$tool" pack --host "$host" --key-env IB_TEST_SEED \
 --version 2 --title "Storm 4 EU only - A16 experimental" --engine-base "iBuilder next" \
 --engine-series "A16 stock controls" --engine-label "0601" --out "$pack" \
 --min-build 202612120149 --max-build 202612120149 | tee "$tmp/info"
pub=$(awk '/clé portée/ {print $NF}' "$tmp/info")
[[ "$pub" =~ ^[0-9a-f]{64}$ ]]
"$tool" verify --pack "$pack" --trusted "$pub" --chain 1c374d88f11f --build 202612120149 --platform ios
"$tool" fingerprint "$pub" | tee report/publisher.txt >> "$GITHUB_STEP_SUMMARY"
(cd "$tmp" && shasum -a 256 Storm4-EU-A16-022.ibhost) | tee report/Storm4.sha256 >> "$GITHUB_STEP_SUMMARY"
echo 'Experimental Storm 4 EU only (01006CF00CF60000). No Vulkan, cheat scanner, upload or custom remapping. No device test.' | tee report/README.txt >> "$GITHUB_STEP_SUMMARY"
cp "$pack" report/
