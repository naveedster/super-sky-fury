#!/usr/bin/env python3
"""v1.9 ground-lock test. Runs a GLTEST ROM (flat floor, magenta 8x8 markers on a 64 px world lattice) through a scripted
flight in the libretro harness and compares, per frame:
  floor   : centroid of each magenta marker blob in the rendered frame (the real Mode 7 floor)
  formula : the game's own world->screen projection (RelTrig / RecipTab / ScaleR, ported bit for bit) of the same
            lattice point, from the camera state the NMI committed with that frame (tools/../src/v19.s GlCommit)
  props   : the ground props the game drew (sx, gy) against the ideal projection of their true world foot position
Usage: gltest.py ROM LBL FLIGHT OUTPREFIX [--shake] [--lag N] [--keep]
"""
import sys, os, subprocess, struct, math, json, shutil, glob
import numpy as np
from PIL import Image
from scipy import ndimage

R = os.path.dirname(os.path.abspath(__file__)) + "/.."
HARNESS = f"{R}/tools/lrharness"
CORE = f"{R}/tools/cores/snes9x_libretro.so"
ASSETS = os.environ.get("GLASSETS", "/tmp/glsrc/assets")
GLN = 44                               # words in the committed log block (src/v19.s)

FLIGHTS = {
    # (start frame, buttons) ... then run to END. Ends at the last entry's frame + len
    "turns": [(300, "none"), (330, "RIGHT"), (450, "none"), (480, "LEFT"), (620, "none"), (650, "RIGHT,UP"),
              (720, "UP"), (760, "LEFT,DOWN"), (840, "DOWN"), (880, "RIGHT"), (960, "none")],
    "straight": [(300, "none")],
    "hard": [(300, "none"), (320, "RIGHT,R"), (420, "LEFT,L"), (520, "RIGHT,R"), (620, "none")],
}
FLIGHT_END = {"low": 800, "lowturn": 900, "turns": 1000, "straight": 480, "hard": 660, "bot": 1500}
FLIGHTS["low"] = [(300, "DOWN")]                  # v2.0: full dive to the lowest altitude, straight
FLIGHTS["lowturn"] = [(300, "DOWN"), (420, "DOWN,LEFT"), (520, "DOWN,RIGHT"), (640, "DOWN,LEFT,R"), (760, "DOWN")]
FLIGHTS["bot"] = [(300, "none")]            # the harness bot steers and shoots (busy frames: enemies, explosions)


def load_tables():
    sym = {}
    # RecipTab = 160*256/z ; CamH from assets ; SinTab from main.s generation (re-derived below from the committed sinv/cosv)
    recip = [4096 if z < 10 else (40960 + z // 2) // z for z in range(1280)]
    camh = list(open(f"{ASSETS}/camh.bin", "rb").read())
    proprot = open(f"{ASSETS}/proprot.bin", "rb").read()
    return recip, camh, proprot


def s16(v): return v - 65536 if v >= 32768 else v


def wrap10(v):
    v &= 0x3FF
    return v - 1024 if v >= 0x200 else v


def trunc_mul(rel, s):
    """RelTrig: sign * ((|rel| * |s|) >> 8)"""
    m = (abs(rel) * abs(s)) >> 8
    return -m if (rel < 0) != (s < 0) else m


def scaler(v, t5):
    """ScaleR: A = (v * t5) >> 8 (sign magnitude)"""
    a = abs(v)
    if a >= 256:
        a2 = a >> 2
        r = ((a2 * t5) >> 8) << 2
    else:
        r = (a * t5) >> 8
    return -r if v < 0 else r


def project_base(bx, by, camx, camy, sinv, cosv, camh, recip, HOR=64):
    dy = wrap10(by - camy); dx = wrap10(bx - camx)
    cz = trunc_mul(dx, sinv) - trunc_mul(dy, cosv)
    cx = trunc_mul(dx, cosv) + trunc_mul(dy, sinv)
    if cz < 28 or cz >= 1280: return None
    t5 = recip[cz]
    return 128 + scaler(cx, t5), HOR + scaler(camh, t5), cz


def project_float(wx, wy, camx, camy, sinv, cosv, camh, HOR=64, f=160.0):
    dy = wrap10(wy - camy); dx = wrap10(wx - camx)
    cz = (dx * sinv - dy * cosv) / 256.0
    cx = (dx * cosv + dy * sinv) / 256.0
    if cz < 8: return None
    return 128 + cx * f / cz, HOR + camh * f / cz, cz


def run_flight(rom, lbl, flight, outdir, extra=""):
    os.makedirs(outdir, exist_ok=True)
    for f in glob.glob(f"{outdir}/*.ppm"): os.remove(f)
    lab = {}
    for l in open(lbl):
        p = l.split()
        if len(p) == 3 and p[2].startswith("."): lab[p[2][1:]] = int(p[1], 16)
    glc = lab["glc"] & 0xFFFF
    addrs = ",".join("%X" % (glc + 2 * i) for i in range(GLN))
    ev = FLIGHTS[flight]; end = FLIGHT_END[flight]
    script = [f"{f} hold {b}" for f, b in ev]
    script.append(f"{ev[0][0]} rec r {end - ev[0][0]} 1")
    script.append(f"{end + 2} end")
    sp = f"{outdir}/script.txt"; open(sp, "w").write("\n".join(script) + "\n")
    env = dict(os.environ, TRACE=addrs, TRACEOUT=f"{outdir}/trace.txt")
    if flight == "bot":
        g = lambda n: "%X" % (lab[n] & 0xFFFF)
        env.update(BOT=f"{g('en_st')},{g('en_x')},{g('en_z')}", BOTPU=f"{g('pu_t')},{g('pu_x')},{g('pu_z')}", BOTFROM="300")
    subprocess.run([HARNESS, CORE, rom, sp, outdir], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=True)
    rows = [list(map(int, l.split())) for l in open(f"{outdir}/trace.txt")]
    return {r[0]: r[1:] for r in rows}, ev[0][0], end


MAGENTA = (255, 0, 255)


def blobs(img):
    a = np.asarray(img.convert("RGB"))
    m = (a[:, :, 0] > 200) & (a[:, :, 1] < 60) & (a[:, :, 2] > 200)
    lab, n = ndimage.label(m)
    out = []
    for i in range(1, n + 1):
        ys, xs = np.nonzero(lab == i)
        out.append(dict(cx=xs.mean() + 0.5, cy=ys.mean() + 0.5, area=len(xs), x0=xs.min(), x1=xs.max(), y0=ys.min(), y1=ys.max()))
    return out


def analyze(trace, f0, f1, outdir, lag=0, tables=None):
    recip, camh, proprot = tables
    res = []      # per frame: list of (lattice i, j, errx, erry)
    for k in range(f0, f1):
        t = trace.get(k - 0)
        tr = trace.get(k + lag)
        if tr is None: continue
        p = f"{outdir}/r_{k - f0:05d}.ppm"
        if not os.path.exists(p): continue
        img = Image.open(p)
        bl = blobs(img)
        campx, campy, sinv, cosv, lev = tr[2], tr[3], s16(tr[8]), s16(tr[9]), tr[11]
        ch = camh[lev] if lev < len(camh) else camh[-1]
        # lattice points near the camera
        pts = []
        ci, cj = campx // 64, campy // 64
        for di in range(-8, 9):
            for dj in range(-8, 9):
                wx = ((ci + di) * 64 + 4) & 1023; wy = ((cj + dj) * 64 + 4) & 1023
                pr = project_base(wx, wy, campx, campy, sinv, cosv, ch, recip)
                if pr and -20 < pr[0] < 276 and pr[1] < 190: pts.append((wx, wy) + pr)
        for b in bl:
            if b["area"] < 5 or b["x0"] <= 0 or b["x1"] >= 255 or b["y1"] >= 196: continue
            best = None
            for (wx, wy, sx, gy, z) in pts:
                d = math.hypot(sx - b["cx"], gy - b["cy"])
                if best is None or d < best[0]: best = (d, wx, wy, sx, gy, z)
            if best and best[0] < 8:
                res.append((k, best[1], best[2], b["cx"] - best[3], b["cy"] - best[4], best[5], b["area"], tr[26], tr[24] != ((tr[10] >> 8 & 0xFF) | (tr[11] << 8))))
    return res


def load_props():
    import re
    t = open(f"{ASSETS}/stack.inc").read()
    maps = {}
    for mi in (0, 1):
        m = re.search(r'BaseMap%d:.*?\n((?:  \.word [^\n]*\n)+)' % mi, t)
        maps[mi] = [tuple(map(int, l.split('.word')[1].split(','))) for l in m.group(1).strip().split('\n')]
    po = re.search(r'PropOff:.*?\n((?:  \.word [^\n]*\n)+)', t).group(1).strip().split('\n')
    po = [tuple(map(int, l.split('.word')[1].split(','))) for l in po]
    return maps, po


def prop_world(pid, maps, po, mi=0):
    for cx, cy, n, off in maps[mi]:
        if n and off <= pid < off + n * 8:
            ox, oy, ty, yaw = po[pid // 8]
            return (cx + s16(ox)) & 1023, (cy + s16(oy)) & 1023, ty
    return None


def calibrate(trace, f0, f1, outdir, tables, step=2, lag=-1, img0=None):
    img0 = f0 if img0 is None else img0
    """floor model: observed marker centroid = ideal projection + (XOFF, YOFF) - shake. Returns rows (frame, shk, ex, ey, ...)."""
    recip, camh, _ = tables
    rows = []
    for k in range(f0, f1, step):
        tr = trace.get(k + lag)          # which commit the picture shows (lag found per run by best fit, see best_lag)
        p = f"{outdir}/r_{k - img0:05d}.ppm"
        if tr is None or not os.path.exists(p) or tr[16] > 4: continue
        bl = blobs(Image.open(p))
        campx, campy, sinv, cosv, lev, shk = tr[2], tr[3], s16(tr[8]), s16(tr[9]), tr[11], s16(tr[14])
        ch = camh[lev]; ci, cj = campx // 64, campy // 64
        pts = []
        for di in range(-8, 9):
            for dj in range(-8, 9):
                wx = ((ci + di) * 64 + 4) & 1023; wy = ((cj + dj) * 64 + 4) & 1023
                pf = project_float(wx, wy, campx, campy, sinv, cosv, ch)
                pb = project_base(wx, wy, campx, campy, sinv, cosv, ch, recip)
                if pf and pb and -30 < pf[0] < 290 and pf[1] < 200: pts.append((pf, pb))
        for b in bl:
            if b["area"] < 8 or b["x0"] <= 0 or b["x1"] >= 255 or b["y1"] >= 196: continue
            best = min(((math.hypot(pf[0] - b["cx"] - shk, pf[1] - b["cy"]), pf, pb) for pf, pb in pts), default=None, key=lambda q: q[0])
            if best and best[0] < 10:
                _, pf, pb = best
                rows.append((k, shk, b["cx"] - pf[0], b["cy"] - pf[1], b["cx"] - pb[0], b["cy"] - pb[1], pf[2], b["area"]))
    return np.array(rows)


def best_lag(trace, f0, f1, outdir, tables):
    """the picture of video frame k shows the commit logged at k+lag (0 or -1 depending on where the core ends its frame)"""
    best = None
    for lag in (0, -1):
        r = calibrate(trace, f0 + 100, min(f1, f0 + 400), outdir, tables, step=3, lag=lag, img0=f0)
        if not len(r): continue
        a = r[:, [2, 3]].copy(); a[:, 0] += r[:, 1]                # shake-corrected ideal error, bias removed
        a -= np.median(a, axis=0); e = float(np.sqrt((a ** 2).sum(1).mean()))
        if best is None or e < best[0]: best = (e, lag)
    return best[1]


def fit_floor(rows):
    ns = rows[rows[:, 1] == 0]
    return float(ns[:, 2].mean()), float(ns[:, 3].mean())


def prop_errors(trace, f0, f1, tables, floor_off, mi=0):
    recip, camh, _ = tables
    maps, po = load_props()
    xo, yo = floor_off
    out = []      # (frame, id, errx, erry, shk, ph)
    for k in range(f0, f1):
        tr = trace.get(k)
        if tr is None or tr[16] > 4: continue
        campx, campy, sinv, cosv, lev, shk = tr[2], tr[3], s16(tr[8]), s16(tr[9]), tr[11], s16(tr[14])
        for i in range(tr[16]):
            pid, sx, gy = tr[18 + i], s16(tr[22 + i]), s16(tr[26 + i])
            w = prop_world(pid, maps, po, mi)
            if not w: continue
            pf = project_float(w[0], w[1], campx, campy, sinv, cosv, camh[lev])
            if not pf: continue
            fx, fy = pf[0] + xo - shk, pf[1] + yo
            out.append((k, pid, sx - fx, gy - fy, shk, pf[2], sx, gy))
    return np.array(out)


def prop_audit(trace, f0, f1, tables, floor_off, mi=0):
    """per frame: every prop that should be on screen (ideal projection) vs what the game drew.
    Returns (matched rows (frame,id,errx,erry,shk,z), missing count, ghost count, frames)"""
    recip, camh, _ = tables
    maps, po = load_props()
    xo, yo = floor_off
    allp = []
    for cx, cy, n, off in maps[mi]:
        for q in range(n):
            ox, oy, ty, yaw = po[off // 8 + q]
            allp.append((off + q * 8, (cx + s16(ox)) & 1023, (cy + s16(oy)) & 1023))
    matched, missing, ghost, nfr, truth_n, over, over_missing = [], 0, 0, 0, 0, 0, 0
    for k in range(f0, f1):
        tr = trace.get(k)
        if tr is None or tr[16] > 4 or tr[17] != 0: continue          # (boss sheet: no props)
        campx, campy, sinv, cosv, lev, shk = tr[2], tr[3], s16(tr[8]), s16(tr[9]), tr[11], s16(tr[14])
        drawn = {tr[18 + i]: (s16(tr[22 + i]), s16(tr[26 + i])) for i in range(tr[16])}
        vis = {}
        for pid, wx, wy in allp:
            pf = project_float(wx, wy, campx, campy, sinv, cosv, camh[lev])
            if pf and 28 <= pf[2] < 400 and -12 <= pf[0] <= 268 and pf[1] < 228 and abs(pf[0] - 128) * pf[2] / 160 < 0.8 * pf[2] + 24: vis[pid] = pf
        nfr += 1; truth_n += len(vis)
        if len(vis) > 4: over += 1; over_missing += len(vis) - 4; vis_ok = False
        else: vis_ok = True
        for pid, pf in vis.items():
            if pid in drawn:
                sx, gy = drawn[pid]
                matched.append((k, pid, sx - (pf[0] + xo - shk), gy - (pf[1] + yo), shk, pf[2]))
            elif vis_ok:
                missing += 1
        ghost += sum(1 for pid, (sx, gy) in drawn.items() if pid not in vis and -12 <= sx <= 268 and gy < 228)
    return np.array(matched), missing, ghost, nfr, truth_n, over


def pstats(a, label, mask=None):
    if mask is not None: a = a[mask]
    if len(a) == 0: print(label, "no data"); return {}
    d = np.hypot(a[:, 0], a[:, 1])
    print(f"    ({(d > 2).mean() * 100:.0f}% of prop-frames off by more than 2 px, {(d > 4).mean() * 100:.0f}% by more than 4 px, {(d > 8).mean() * 100:.0f}% by more than 8 px)")
    s = dict(n=int(len(a)), bias_x=float(a[:, 0].mean()), bias_y=float(a[:, 1].mean()), rms=float(np.sqrt((d ** 2).mean())),
             p95=float(np.percentile(d, 95)), max=float(d.max()))
    print(f"{label}: n={s['n']} bias=({s['bias_x']:+.2f},{s['bias_y']:+.2f}) rms={s['rms']:.2f} p95={s['p95']:.2f} max={s['max']:.2f}")
    return s


def jitter(a):
    """frame-to-frame change of the prop's error (px/frame): a prop locked to the floor has none"""
    d = []
    byid = {}
    for r in a: byid.setdefault(int(r[1]), []).append(r)
    for pid, rs in byid.items():
        rs.sort(key=lambda r: r[0])
        for r0, r1 in zip(rs, rs[1:]):
            if r1[0] - r0[0] == 1: d.append(math.hypot(r1[2] - r0[2], r1[3] - r0[3]))
    d = np.array(d)
    return (float(np.sqrt((d ** 2).mean())), float(np.percentile(d, 95)), float(d.max())) if len(d) else (0, 0, 0)


def prop_vs_marker(trace, f0, f1, outdir, lag, img0=None):
    """PROPHIDE builds: props are not drawn, the floor marker sits exactly under each one (GLTEST snaps them to lattice
    centres). Compare the marker blob's centroid with the screen anchor the game computed for the prop (sprite centre
    sx, origin row gy + 0.5)."""
    img0 = f0 if img0 is None else img0
    out = []
    for k in range(f0 + 10, f1):
        tr = trace.get(k + lag)
        p = f"{outdir}/r_{k - img0:05d}.ppm"
        if tr is None or tr[16] == 0 or tr[17] != 0 or not os.path.exists(p): continue
        bl = [b for b in blobs(Image.open(p)) if b["area"] >= 6 and b["x0"] > 0 and b["x1"] < 255 and b["y1"] < 200]
        for i in range(min(tr[16], 4)):
            sx, gy, pid = s16(tr[22 + i]), s16(tr[26 + i]), tr[18 + i]
            if not (8 < sx < 248 and gy < 200): continue
            best = min(bl, key=lambda b: math.hypot(b["cx"] - sx, b["cy"] - gy - 0.5), default=None)
            if best and math.hypot(best["cx"] - sx, best["cy"] - gy - 0.5) < 8:
                out.append((k, pid, best["cx"] - sx, best["cy"] - gy - 0.5, s16(tr[14])))
    return np.array(out)


def report(rom, lbl, flight, outp, label, mi=0):
    tr, f0, f1 = run_flight(rom, lbl, flight, outp)
    tabs = load_tables()
    lag = best_lag(tr, f0, f1, outp, tabs)
    rows = calibrate(tr, f0, f1, outp, tabs, lag=lag)
    xo, yo = fit_floor(rows)
    print(f"[{label}] {flight}: picture lag {lag}; floor fit vs ideal projection: x {xo:+.2f}, y {yo:+.2f} (marker centroid convention included)")
    ns = rows[:, 1] == 0
    for nm, c in (("formula (ported production) vs floor, raw", (4, 5)), ("ideal pinhole vs floor, raw", (2, 3))):
        a = rows[:, list(c)]
        pstats(a, f"  lattice {nm}, no shake", ns) if False else None
        d = np.hypot(a[ns][:, 0], a[ns][:, 1]); print(f"  lattice {nm}: n={ns.sum()} bias=({a[ns][:,0].mean():+.2f},{a[ns][:,1].mean():+.2f}) rms={np.sqrt((d**2).mean()):.2f} max={d.max():.2f}")
    sh = rows[:, 1] != 0
    if sh.any():
        a = rows[sh][:, [4, 5]]; d = np.hypot(a[:, 0], a[:, 1]); print(f"  lattice formula vs floor during hit shake: n={sh.sum()} rms={np.sqrt((d**2).mean()):.2f} max={d.max():.2f}")
    pe, missing, ghost, nfr, truth_n, over = prop_audit(tr, f0, f1, tabs, (xo, yo), mi)
    print(f"  props that should be on screen: {truth_n} prop-frames in {nfr} frames; not drawn although a slot was free: {missing}; drawn but not there: {ghost}; frames with more than 4 in view (only the nearest 4 are drawn): {over}")
    if len(pe):
        pstats(pe[:, [2, 3]], f"  props drawn vs floor (all)")
        pstats(pe[:, [2, 3]], f"  props drawn vs floor (no shake)", pe[:, 4] == 0)
        pstats(pe[:, [2, 3]], f"  props drawn vs floor (shake)", pe[:, 4] != 0)
        j = jitter(pe)
        print(f"  prop frame-to-frame error change: rms {j[0]:.2f} p95 {j[1]:.2f} max {j[2]:.2f} px/frame")
    return dict(rows=rows, props=pe, floor_off=(xo, yo), trace=tr, f0=f0, f1=f1)


if __name__ == "__main__":
    rom, lbl, flight, outp = sys.argv[1:5]
    if "--marker" in sys.argv:             # PROPHIDE build: anchor vs the floor marker under the prop
        tr, f0, f1 = run_flight(rom, lbl, flight, outp)
        tabs = load_tables(); lag = best_lag(tr, f0, f1, outp, tabs)
        a = prop_vs_marker(tr, f0, f1, outp, lag)
        d = np.hypot(a[:, 2], a[:, 3])
        print(f"[{os.path.basename(rom)}] {flight}: prop anchor vs floor marker under it: n={len(a)} lag {lag} bias=({a[:,2].mean():+.2f},{a[:,3].mean():+.2f}) rms={np.sqrt((d**2).mean()):.2f} p95={np.percentile(d,95):.2f} max={d.max():.2f}")
        for nm, m in (("no shake", a[:, 4] == 0), ("shake", a[:, 4] != 0)):
            if m.any(): dd = d[m]; print(f"   {nm}: n={m.sum()} rms={np.sqrt((dd**2).mean()):.2f} max={dd.max():.2f}")
    else:
        report(rom, lbl, flight, outp, os.path.basename(rom))
