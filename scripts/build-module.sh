#!/bin/bash
# Started by "intel3165-quirk build", either on the host (NATIVE=1, IN=<work dir>) or inside a throwaway ubuntu:resolute container
# (IN=/in, mounts: /in work dir, /usr/src ro, /lib/modules/KVER ro).
# Applies the patch to the matching Ubuntu kernel source, builds net/bluetooth out of tree against the installed headers and
# refuses to produce a module unless it has the same ABI as the stock one (same vermagic, same export CRCs, no import the stock one lacks).
set -euo pipefail
export LC_ALL=C   # sort and comm must agree on the order, whatever locale the host uses
: "${KVER:?KVER not set}"
B=/usr/src/linux-headers-$KVER
IN=${IN:-/in}
W=$IN/work
OUT=$IN/out
step() { echo "[$(date +%T)] === $*"; }
fail() { echo "[$(date +%T)] BUILD STOPPED: $*"; exit 3; }

if [ "${NATIVE:-}" = 1 ]; then
  step "native build: using the compiler and tools installed on this machine"
else
  step "install toolchain"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends gcc gcc-15 dwarves make bzip2 kmod zstd binutils libc6-dev libelf1t64 libssl3t64 python3 xz-utils patch >/dev/null
fi
gcc --version | head -1

step "patch the kernel source (no fuzz: it must apply exactly)"
rm -rf $W && mkdir -p $W/pat $OUT && cd $W
cp -a $IN/src/net/bluetooth/. pat/
( cd pat && patch -p1 --fuzz=0 < $IN/le-force-7_5ms.diff ) || fail "the patch does not apply to the source of kernel $KVER"

STOCK=/lib/modules/$KVER/kernel/net/bluetooth/bluetooth.ko.zst
[ -f $STOCK ] || fail "stock module $STOCK not found"
zstd -dq -c $STOCK > $W/stock.ko
modprobe --dump-modversions $W/stock.ko | sort > $W/stock.imports
grep -P '\tnet/bluetooth/bluetooth\t' $B/Module.symvers | awk -F'\t' '{print $1,$2}' | sort > $W/stock.exports
[ -s $W/stock.exports ] || fail "could not read the stock export list from $B/Module.symvers"

step "build"
make -C "$B" M="$W/pat" CONFIG_BT=m modules -j${JOBS:-2} 2>&1 | grep -E "error|Error|warning: the compiler|You are using" | head || true
[ -f $W/pat/bluetooth.ko ] || fail "the module did not build"
strip --strip-debug $W/pat/bluetooth.ko

step "ABI checks against the stock module"
vm_s=$(modinfo -F vermagic $W/stock.ko); vm_n=$(modinfo -F vermagic $W/pat/bluetooth.ko)
echo "vermagic stock: $vm_s"; echo "vermagic built: $vm_n"
[ "$vm_s" = "$vm_n" ] || fail "vermagic differs"
awk -F'\t' '$3=="bluetooth"{print $1,$2}' $W/pat/Module.symvers | sort > $W/pat.exports
diff -q $W/stock.exports $W/pat.exports >/dev/null || { diff $W/stock.exports $W/pat.exports | head; fail "export CRCs differ from stock"; }
echo "export CRCs identical ($(wc -l < $W/stock.exports) symbols)"
modprobe --dump-modversions $W/pat/bluetooth.ko | sort > $W/pat.imports
extra=$(comm -13 $W/stock.imports $W/pat.imports)
[ -z "$extra" ] || { echo "$extra" | head; fail "the module imports a symbol or CRC the stock one does not"; }
echo "imports: all $(wc -l < $W/pat.imports) match the stock CRCs"
n=$(strings $W/pat/bluetooth.ko | grep -c "quirk conn update" || true)
[ "$n" -ge 1 ] || fail "the quirk code is missing from the built module"
modinfo -p $W/pat/bluetooth.ko | grep -q le_force_7_5ms || fail "the le_force_7_5ms parameter is missing from the built module"

cp $W/pat/bluetooth.ko $OUT/bluetooth.ko
( cd $OUT && sha256sum bluetooth.ko | tee SHA256 )
step "DONE"
