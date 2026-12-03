#!/bin/bash
# Build the examples and the self test with Free Pascal (Linux/WSL).
#   ./build-fpc.sh [out dir]  -> <out>/jpxinfo, <out>/JpxTest, <out>/JpxFuzz
#   (default: build/)
# Under WSL prefer an out dir on the Linux file system (e.g. /tmp/jpx-build):
# executables on /mnt/c are paged in over 9P, which now and then stalls.
# Sources are CRLF + BOM (Windows/Delphi); FPC reads both as they are.
# Range, overflow and stack checks are on (-Cr -Co -Ct), like a Delphi debug
# build: the decoder must not depend on them being off.
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/build}"
mkdir -p "$OUT/units"
for P in examples/jpxinfo.dpr tests/JpxTest.dpr tests/JpxFuzz.dpr; do
  fpc -Mdelphiunicode -O2 -gl -Cr -Co -Ct -Fu"$HERE/src" -Fi"$HERE/src" -FU"$OUT/units" -FE"$OUT" "$HERE/$P" > "$OUT/$(basename "$P" .dpr).log" 2>&1 \
    || { cat "$OUT/$(basename "$P" .dpr).log"; exit 1; }
  grep -E "Warning|Note: Local" "$OUT/$(basename "$P" .dpr).log" | grep -v "Implicit string type conversion" || true
done
echo "built: $OUT/jpxinfo $OUT/JpxTest $OUT/JpxFuzz"
