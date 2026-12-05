#!/bin/sh
# Build SUPER SKY FURY: regenerates assets, assembles, links, fixes the header checksum.
set -e
cd "$(dirname "$0")"
mkdir -p build
python3 tools/gen_assets.py assets
python3 tools/title_art.py assets
# (v1.2: boss part tables come from gen_assets.py; v1.3: boss frames from boss_rt.py)
python3 music/make_music.py
python3 music/make_boss.py
(cd src && ca65 -g --cpu 65816 -I . -o ../build/main.o main.s)   # run from src/ so "../assets", "../music" resolve inside the repo
ld65 -C src/lorom.cfg -o build/snesfly.sfc -m build/snesfly.map -Ln build/snesfly.lbl build/main.o
python3 tools/fixchecksum.py build/snesfly.sfc
cp build/snesfly.sfc build/super_sky_fury.sfc
# v2.0: BSS2 (long-addressed WRAM) must stay above the perspective tables at $7E:2000 (64 levels x PERSP_LEVEL_BYTES)
python3 - <<'PY'
import re
m=open('build/snesfly.map').read()
b=int(re.search(r'^BSS2\s+([0-9A-F]{6})',m,re.M).group(1),16)
q=int(re.search(r'PERSP_LEVEL_BYTES\s*=\s*(\d+)',open('assets/symbols.inc').read()).group(1))
end=0x7E2000+64*q
assert b>=end, "BSS2 at $%X overlaps the perspective tables ending at $%X"%(b,end)
PY
