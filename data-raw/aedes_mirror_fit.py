"""Fits the left-right mirror used by aedes_mirror() to curated left/right neuron pairs.
Step 2 of 3 in making inst/extdata/aedes_aedesSym2_tps.rds, about 7 minutes. Run from the package root:

  Rscript data-raw/aedes_mirror_fetch.R <download folder>
  uv venv -p 3.12; uv pip install numba==0.68.1 numpy==2.5.5 pandas==3.1.2 pyarrow==27.0.0 scipy==1.18.1
  python data-raw/aedes_mirror_fit.py <download folder> <aedesSym2_landmarks_um.csv>
  Rscript data-raw/aedes_mirror_tps.R <aedesSym2_landmarks_um.csv>

The output has x,y,z (aedes) and sx,sy,sz (symmetric space), all in microns.
Fixed inputs in data-raw/aedes_mirror/, made on 2026-12-24 from FlyTable and the local synapse snapshot:
  pairs.csv                curated groups with one left and one right neuron, without a few that looked mispaired
  neuropil_voxels.csv.gz   6 um voxels (aedes space) with at least 20 synapses; points elsewhere are not fitted
  landmark_cells.csv       25 um cells (symmetric space, counted from the midplane) that contain neurons

aedes_mirror(method = "tps") is M = Tinv o F o T: T = thin plate spline aedes -> aedesSym,
F = flip x -> 734.144 - x, Tinv = the spline with landmarks swapped. The correction works in
aedesSym space, where the mirror is exactly F. A stationary velocity field v (cubic B-spline
grid) with v(Fx) = -F v(x) gives
    M' = Tinv o exp(v) o F o T = (Tinv o exp(v/2)) o F o (exp(-v/2) o T)
which is still its own inverse and smooth, and amounts to a new aedes -> aedesSym
registration T' = exp(-v/2) o T, sampled here at new landmarks.
"""
import glob, os, sys
import numpy as np, pandas as pd, pyarrow.feather as pf, scipy.sparse as sp
import numba as nb
from scipy.cluster.vq import kmeans2
from scipy.ndimage import gaussian_filter
from scipy.sparse.linalg import cg
from scipy.spatial import cKDTree

DOWNLOADS, OUT = sys.argv[1:3]
TABLES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "aedes_mirror")
AXIS = 734.144
# settings chosen on held-out pairs; results are flat for lam 0.03 - 3 and h 25 - 40 um
BEST = dict(h=25, lam=.3)
nb.set_num_threads(min(6, nb.config.NUMBA_NUM_THREADS))


def read_dps(path, cols="x y z vx vy vz"):
    """dict root_id (str) -> (n, 6) float32 array for one flat point table"""
    t = pf.read_table(path)
    if not t.num_rows:
        return {}
    a = np.column_stack([t[c].to_numpy() for c in cols.split()]).astype(np.float32)
    ids = t["root_id"].to_numpy(zero_copy_only=False)
    cut = np.r_[0, np.flatnonzero(ids[1:] != ids[:-1]) + 1, len(ids)]
    return {str(ids[i]): a[i:j] for i, j in zip(cut[:-1], cut[1:])}


def load_points():
    """dict root_id -> (n, 6) float32: points, tangents"""
    out = {}
    for f in sorted(glob.glob(f"{DOWNLOADS}/points-*.feather")):
        out.update(read_dps(f))
    return out


@nb.njit(parallel=True, fastmath=True)
def _tps(x, ref, co):
    n, m = len(x), len(ref)
    o = np.empty((n, 3))
    for i in nb.prange(n):
        a0 = a1 = a2 = 0.0
        for j in range(m):
            r = np.sqrt((x[i, 0] - ref[j, 0])**2 + (x[i, 1] - ref[j, 1])**2 + (x[i, 2] - ref[j, 2])**2)
            a0 += r * co[j, 0]; a1 += r * co[j, 1]; a2 += r * co[j, 2]
        for k, a in enumerate((a0, a1, a2)):
            o[i, k] = a + co[m, k] + co[m + 1, k] * x[i, 0] + co[m + 2, k] * x[i, 1] + co[m + 3, k] * x[i, 2]
    return o


class TPS:
    """3D thin plate spline, kernel |r|, as Morpho::computeTransform(type = "t")"""
    def __init__(self, ref, tar, lam=0.0):
        n = len(ref)
        K = np.sqrt(((ref[:, None] - ref[None])**2).sum(-1)) + lam * np.eye(n)
        P = np.c_[np.ones(n), ref]
        L = np.block([[K, P], [P.T, np.zeros((4, 4))]])
        self.ref, self.co = np.ascontiguousarray(ref, float), np.linalg.solve(L, np.r_[tar, np.zeros((4, 3))])

    def __call__(self, x):
        return _tps(np.ascontiguousarray(x, float), self.ref, self.co)


def current():
    """T, Tinv and landmarks of the previous registration"""
    r = np.loadtxt(f"{DOWNLOADS}/old_landmarks.csv", delimiter=",", skiprows=1)
    return TPS(r[:, :3], r[:, 3:]), TPS(r[:, 3:], r[:, :3]), r


def flip(x):
    x = np.array(x, float); x[:, 0] = AXIS - x[:, 0]; return x


@nb.njit(parallel=True, fastmath=True)
def _spl(x, c, org, h):
    """cubic B-spline field with coefficients c[ix, iy, iz, 3]"""
    n = len(x); o = np.zeros((n, 3)); S = c.shape
    for i in nb.prange(n):
        w = np.empty((3, 4)); b = np.empty(3, np.int64)
        for k in range(3):
            u = (x[i, k] - org[k]) / h
            u = min(max(u, 1.0), S[k] - 2.001)       # constant beyond the grid
            f = int(np.floor(u)); t = u - f; b[k] = f - 1
            w[k, 0] = (1 - t)**3 / 6; w[k, 1] = (3 * t**3 - 6 * t**2 + 4) / 6
            w[k, 2] = (-3 * t**3 + 3 * t**2 + 3 * t + 1) / 6; w[k, 3] = t**3 / 6
        for p in range(4):
            for q in range(4):
                for r in range(4):
                    ww = w[0, p] * w[1, q] * w[2, r]
                    for k in range(3):
                        o[i, k] += ww * c[b[0] + p, b[1] + q, b[2] + r, k]
    return o


class Field:
    """B-spline velocity field on a grid symmetric about the midplane"""
    def __init__(self, h, lo, hi):
        half = int(np.ceil((max(AXIS / 2 - lo[0], hi[0] - AXIS / 2)) / h)) + 2
        ny, nz = [int(np.ceil((hi[k] - lo[k]) / h)) + 4 for k in (1, 2)]
        self.h, self.shape = h, (2 * half + 1, ny, nz)
        self.org = np.array([AXIS / 2 - half * h, lo[1] - 1.5 * h, lo[2] - 1.5 * h])
        self.c = np.zeros(self.shape + (3,))

    def basis(self, x):
        n = len(x); W = []; B = []
        for k in range(3):
            u = np.clip((x[:, k] - self.org[k]) / self.h, 1, self.shape[k] - 2.001)
            f = np.floor(u).astype(int); t = u - f; B.append(f - 1)
            W.append(np.c_[(1 - t)**3 / 6, (3 * t**3 - 6 * t**2 + 4) / 6, (-3 * t**3 + 3 * t**2 + 3 * t + 1) / 6, t**3 / 6])
        w = np.einsum("ip,iq,ir->ipqr", *W).reshape(n, 64)
        o = np.arange(4); g = np.stack(np.meshgrid(o, o, o, indexing="ij"), -1).reshape(-1, 3)
        j = np.ravel_multi_index([B[k][:, None] + g[:, k] for k in range(3)], self.shape)
        return sp.csr_matrix((w.ravel(), j.ravel(), np.arange(0, 64 * n + 1, 64)), shape=(n, int(np.prod(self.shape))))

    def fit(self, x, d, t, w, lam, aniso=.95, ridge=1e-3):
        """min sum w |P (d - v(x))|^2 + lam bending(v), P = I - aniso t t' (little weight on
        displacement along the neurite, which nearest points cannot measure). Then antisymmetrise."""
        B = self.basis(x); K = B.shape[1]
        Q = np.eye(3)[None] - aniso * t[:, :, None] * t[:, None, :]     # used as the metric
        Bt = B.T.tocsr()
        A = [[Bt @ sp.diags(w * Q[:, i, j]) @ B if j >= i else None for j in range(3)] for i in range(3)]
        for i in range(3):
            for j in range(i): A[i][j] = A[j][i].T
        rhs = np.concatenate([Bt @ (w * np.einsum("nj,nj->n", Q[:, i], d)) for i in range(3)])
        E = [sp.identity(s) for s in self.shape]
        D2 = [sp.diags([1., -2., 1.], [0, 1, 2], shape=(s - 2, s)) for s in self.shape]
        D1 = [sp.diags([-1., 1.], [0, 1], shape=(s - 1, s)) for s in self.shape]
        kr = lambda a, b, c: sp.kron(sp.kron(a, b), c)
        R = 0
        for k in range(3):
            m = [E[0], E[1], E[2]]; m[k] = D2[k]; r = kr(*m); R = R + r.T @ r
            m = [D1[0], D1[1], D1[2]]; m[k] = E[k]; r = kr(*m); R = R + 2 * r.T @ r
        s = w.sum() / K                                    # lam is per unit of mean data weight
        R = lam * s * R + ridge * s * sp.identity(K)
        A = sp.bmat(A).tocsr() + sp.block_diag([R] * 3).tocsr()
        dg = A.diagonal(); c, info = cg(A, rhs, x0=np.moveaxis(self.c, 3, 0).ravel(), rtol=1e-5, maxiter=1500, M=sp.diags(1 / dg))
        c = np.moveaxis(c.reshape((3,) + self.shape), 0, 3)
        f = c[::-1] * np.array([1., -1, -1])               # -F v(F x)
        self.c = (c + f) / 2
        return self

    def __call__(self, x):
        return _spl(np.ascontiguousarray(x, float), self.c, self.org, float(self.h))

    def exp(self, x, s=1.0, n=8):
        x = np.array(x, float)
        for _ in range(n):                                 # midpoint rule
            k = self(x); x = x + s / n * self(x + s / (2 * n) * k)
        return x


def curated():
    return pd.read_csv(f"{TABLES}/pairs.csv", dtype=str)


def tangents(f, X, V, e=.5):
    a = f(X + e * V) - f(X - e * V)
    return a / np.linalg.norm(a, axis=1, keepdims=True)


def neuropil():
    """function: aedes um points -> TRUE in 6 um voxels with enough synapses (keeps cell body
    fibres and somata, whose position varies, out of the fit)"""
    g = np.zeros((140, 100, 80), bool)
    g[tuple(pd.read_csv(f"{TABLES}/neuropil_voxels.csv.gz").to_numpy().T)] = True
    def f(x):
        i = np.floor(np.asarray(x) / 6).astype(int); return g[tuple(np.clip(i, 0, np.array(g.shape) - 1).T)]
    return f


def pair_points(p, P, T):
    """list of (A, TA, npA, B, TB, npB): L member and R member in aedesSym um"""
    npil = neuropil(); out = []
    for l, r in zip(p.root_id_L, p.root_id_R):
        o = []
        for q in (P[l], P[r]):
            X, V = q[:, :3].astype(float), q[:, 3:6].astype(float)
            o += [T(X), tangents(T, X, V), npil(X)]
        out.append(o)
    return out


def folds(p, pp, n=5, seed=1):
    """two 5-fold splits: random pairs, and blocks (40 k-means clusters of the arbor centroid
    on the folded brain; hemilineage mates kept together)"""
    rng = np.random.default_rng(seed); r = rng.permutation(len(p)) % n
    C = np.array([(np.median(flip(q[0]), 0) + np.median(q[3], 0)) / 2 for q in pp])
    _, b = kmeans2(C, 40, minit="++", seed=seed)
    hl = p.hemilineage_L.fillna("").to_numpy(dtype=object).astype(str)
    for h in set(hl) - {"", "putative_primary"}: i = hl == h; b[i] = np.bincount(b[i]).argmax()
    fb = np.empty(40, int); size = np.zeros(n)
    for q in np.argsort(-np.bincount(b, minlength=40)): fb[q] = size.argmin(); size[fb[q]] += (b == q).sum()
    return r, fb[b], b, C


@nb.njit
def _hist(H, A, TA, B, TB, w, R, bw):
    m = H.shape[0]
    for i in range(len(A)):
        for j in range(len(B)):
            u0 = (B[j, 0] - A[i, 0] + R) / bw; u1 = (B[j, 1] - A[i, 1] + R) / bw; u2 = (B[j, 2] - A[i, 2] + R) / bw
            if 0 <= u0 < m and 0 <= u1 < m and 0 <= u2 < m:
                c = TA[i, 0] * TB[j, 0] + TA[i, 1] * TB[j, 1] + TA[i, 2] * TB[j, 2]
                H[int(u0), int(u1), int(u2)] += w * c**4


def correlogram(pp, field=None, step=20., win=18., R=30., bw=2., minpts=8, only_np=True):
    """Local displacement of the right member relative to the mirrored left one, pooled over pairs:
    histogram of all differences b - a within a window (weight cos^4 of the tangent angle, each pair
    1 / sqrt(na nb)), minus its smooth background. Unlike nearest points this is not biased to zero.
    Returns one row per window: place, displacement, peak height in background SDs, number of pairs."""
    acc, npr = {}, {}; m = int(2 * R / bw)
    for A, TA, na, B, TB, nb_ in pp:
        FA, FT = flip(A), TA * [-1, 1, 1]
        if only_np: FA, FT, B, TB = FA[na], FT[na], B[nb_], TB[nb_]
        if len(FA) < minpts or len(B) < minpts: continue
        if field is not None: FA = field.exp(FA)
        tb = cKDTree(B); ta = cKDTree(FA)
        for c in np.unique(np.round(FA / step).astype(int), axis=0):
            i = ta.query_ball_point(c * step, win)
            if len(i) < minpts: continue
            j = tb.query_ball_point(c * step, win + R)
            if len(j) < minpts: continue
            k = tuple(c)
            if k not in acc: acc[k] = np.zeros((m, m, m)); npr[k] = 0
            _hist(acc[k], FA[i], FT[i], B[j], TB[j], 1 / np.sqrt(len(i) * len(j)), R, bw); npr[k] += 1
    o = []; g = (np.arange(m) + .5) * bw - R; q = slice(4, -4)
    for k, H in acc.items():
        S = gaussian_filter(H, 1.5) - gaussian_filter(H, 5.)
        s = S[q, q, q]; p = np.unravel_index(s.argmax(), s.shape); p = np.array(p) + 4
        z = (S[tuple(p)] - np.median(s)) / (1.4826 * np.median(np.abs(s - np.median(s))) + 1e-9)
        b = tuple(slice(max(v - 2, 0), v + 3) for v in p); W = np.maximum(S[b], 0)**2
        G = np.meshgrid(*[g[v] for v in b], indexing="ij")
        o.append([*(np.array(k) * step), *[(W * a).sum() / W.sum() for a in G], z, npr[k]])
    return pd.DataFrame(o, columns=["x", "y", "z", "dx", "dy", "dz", "peak", "n"])


def fit_corr(pp, h=25, lam=.3, iters=3, step=20., win=18., minpairs=3, verbose=False):
    """The correction: correlogram displacements -> smooth velocity field, iterated"""
    f = Field(h, np.array([50, 50, -20.]), np.array([690, 470, 345.])); s = np.array([1., -1, -1])
    for it in range(iters):
        c = correlogram(pp, f if it else None, step=step, win=win).dropna()
        c = c[(c.n >= minpairs) & (c.peak >= 5)]
        x = c[["x", "y", "z"]].to_numpy(); d = c[["dx", "dy", "dz"]].to_numpy()
        # x is a place in the warped frame: velocity there plus the displacement still missing
        v = f(x) + d; w = np.minimum(c.n.to_numpy(), 50.)
        # robust against windows that locked on the wrong bundle: compare with the neighbours
        e = v - np.array([np.average(v[j], axis=0, weights=w[j]) for j in cKDTree(x).query_ball_point(x, 1.6 * step)])
        w = w / (1 + ((e**2).sum(1) / 5**2))
        f.fit(np.r_[x, flip(x)], np.r_[v, v * s], np.zeros((2 * len(x), 3)), np.r_[w, w], lam)
        if verbose: print(f"  corr {it}: {len(c)} windows, |d| median {np.median(np.linalg.norm(d, axis=1)):.2f} "
                          f"(weighted mean {np.average(np.linalg.norm(d, axis=1), weights=w):.2f}), |v| {np.median(np.linalg.norm(f(x), axis=1)):.2f}", flush=True)
    return f


ln = lambda a: np.linalg.norm(a, axis=1)
pc = lambda a: np.percentile(a, [50, 90, 99, 100]).round(2)

P = load_points(); T, Ti, r0 = current(); p = curated(); pp = pair_points(p, P, T)
_, fb, _, _ = folds(p, pp)
f = fit_corr(pp, verbose=True, **BEST)

# ---- residual maps ----
warp = lambda q, g: [flip(g.exp(flip(q[0])))] + q[1:]
held = [None] * len(pp)
for i in range(5):
    g = fit_corr([pp[j] for j in np.flatnonzero(fb != i)], **BEST)
    for j in np.flatnonzero(fb == i): held[j] = warp(pp[j], g)
key = ["x", "y", "z"]
w = correlogram(pp)
for nm, q in (("_held", held), ("_full", [warp(q, f) for q in pp])):
    w = w.merge(correlogram(q), on=key, how="left", suffixes=("", nm))
for s in ("", "_held", "_full"):
    k = (w.n >= 20) & w["n" + s].ge(20); d = w.loc[k, [f"d{a}{s}" for a in "xyz"]].to_numpy()
    print(f"windows{s or '_current'} n {k.sum()}: |d| {pc(ln(d))}, mean {d.mean(0).round(2)}, share < 3 um {np.mean(ln(d) < 3):.2f}")

# ---- new aedesSym registration ----
mid = np.array([AXIS / 2, 0, 0])                                        # grid symmetric about the midplane
cell = pd.read_csv(f"{TABLES}/landmark_cells.csv").to_numpy() * 25. + mid
base = r0[:, 3:]; base = base[cKDTree(cell).query(base)[0] > 12]          # old landmarks outside the arbors
sy = np.r_[cell, base, flip(base)]                                     # symmetric set of places
_, u = np.unique(np.round(sy / 6), axis=0, return_index=True); sy = sy[u]
A = Ti(sy); Y = f.exp(T(A), -.5)
T2, Ti2 = TPS(A, Y), TPS(Y, A)
X = np.concatenate(list(P.values()))[::35, :3].astype(float)               # points for the checks below
old = Ti(flip(T(X))); exact = Ti(f.exp(flip(T(X)))); new = Ti2(flip(T2(X)))
print(len(A), "landmarks; spline v composed field (um)", pc(ln(new - exact)))
print("change of the mirror (um)", pc(ln(new - old)))
print("involution error (um) current", pc(ln(Ti(flip(T(old))) - X)), "new", pc(ln(Ti2(flip(T2(new))) - X)))
for nm, g in (("current", lambda x: Ti(flip(T(x)))), ("new", lambda x: Ti2(flip(T2(x))))):
    J = np.stack([(g(X + e) - g(X - e)) for e in np.eye(3)], -1) / 2
    print("Jacobian |det| of", nm, "mirror: min, 1, 50, 99 %, max", np.percentile(-np.linalg.det(J), [0, 1, 50, 99, 100]).round(2))
h = np.array(["x", "y", "z", "sx", "sy", "sz"])
pd.DataFrame(np.c_[A, Y], columns=h).to_csv(OUT, index=False)
