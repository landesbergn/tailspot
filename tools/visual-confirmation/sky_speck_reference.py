"""Sky-speck finder: Python reference for ios/Tailspot/Tailspot/SkySpeckFinder.swift.

Second stage of the catch-photo bracket snap, used when the YOLOX detector
finds nothing. Same math as the Swift (they agree on 215/215 photos of the
2026-11 tuning set); see EVAL-2026-11.md. Change the two together.

Only uses operations that port directly to Swift: luma, box means, threshold,
connected components. All lengths are in 1080-reference px and get multiplied
by scale = photoWidth / 1080. `remove_bracket` is offline-only: saved photos
have the bracket baked in, the raw still the app searches does not.

Needs numpy + opencv-python.
"""
from __future__ import annotations

from dataclasses import dataclass

import cv2
import numpy as np


@dataclass
class Params:
    radius_ref: float = 300      # search radius around the prediction
    bg_ref: float = 24           # background box half-size
    k_sigma: float = 6.0         # threshold in robust noise sigmas
    min_contrast: float = 10.0   # absolute luma floor (0..255)
    max_side_ref: float = 40     # blob bbox side cap
    min_area_ref: float = 2.0    # blob area floor (ref px^2)
    clutter_ref: float = 40      # half-size of the clutter annulus box
    max_clutter: float = 0.02    # max fraction of OTHER mask px in that box
    dominance: float = 2.0       # best score must beat runner-up by this
    max_grow_side_ref: float = 60  # grown blob bbox side cap
    max_grow_area: float = 6.0   # grown area / own area cap
    grow_frac: float = 0.5       # low threshold = this x the main one
    max_aspect: float = 5.0      # thin streak = wire / contrail fragment
    near_ref: float = 20         # isolation box half-size
    max_near: float = 0.5        # other mask px in that box, as a fraction of blob area
    max_raw: int = 99            # raw candidates in radius above this -> busy scene
    min_snr_local: float = 14.0
    max_local: float = 8.0
    pick_radius_ref: float = 240
    max_candidates: int = 6      # more surviving blobs than this -> busy scene, abstain


def box_sum(a: np.ndarray, half: int) -> np.ndarray:
    """Box sum with the box clamped to the buffer (matches the Swift port)."""
    k = 2 * half + 1
    return cv2.boxFilter(a.astype(np.float64), -1, (k, k), normalize=False, borderType=cv2.BORDER_CONSTANT)


def box_count(shape, half: int) -> np.ndarray:
    return box_sum(np.ones(shape, np.float64), half)


def box_mean(a: np.ndarray, half: int) -> np.ndarray:
    return (box_sum(a, half) / box_count(a.shape, half)).astype(np.float32)


def box_mean_extend(a: np.ndarray, half: int) -> np.ndarray:
    """Edge-extended box mean (matches vImageBoxConvolve + kvImageEdgeExtend)."""
    k = 2 * half + 1
    return cv2.boxFilter(a, -1, (k, k), borderType=cv2.BORDER_REPLICATE)


def rint(v: float) -> int:
    return int(np.floor(v + 0.5))


def candidates(rgb: np.ndarray, pred, scale: float, p: Params, ignore: np.ndarray | None = None):
    """rgb: HxWx3 uint8 upright photo. pred: (x, y) native px.
    ignore: optional HxW bool mask of pixels to exclude (baked bracket offline).
    Returns (list of dicts sorted by score desc, debug)."""
    H, W = rgb.shape[:2]
    R = rint(p.radius_ref * scale)
    pad = rint(p.clutter_ref * scale)
    x0 = max(0, int(pred[0]) - R - pad); x1 = min(W, int(pred[0]) + R + pad)
    y0 = max(0, int(pred[1]) - R - pad); y1 = min(H, int(pred[1]) + R + pad)
    if x1 - x0 < 16 or y1 - y0 < 16:
        return [], {}
    win = rgb[y0:y1, x0:x1].astype(np.float32)
    luma = 0.299 * win[..., 0] + 0.587 * win[..., 1] + 0.114 * win[..., 2]
    half = max(2, rint(p.bg_ref * scale))
    diff = luma - box_mean(luma, half)
    ad = np.abs(diff)
    ign = ignore[y0:y1, x0:x1] if ignore is not None else np.zeros(ad.shape, bool)
    valid = ~ign
    if valid.sum() < 256:
        return [], {}
    hist = np.bincount(np.minimum(1023, (ad[valid] * 4).astype(np.int64)), minlength=1024)
    med_bin = int(np.searchsorted(np.cumsum(hist) * 2, int(valid.sum()), side='left'))
    sigma = 1.4826 * (med_bin + 0.5) / 4 + 0.5
    thr = max(p.k_sigma * sigma, p.min_contrast)
    mask = (ad >= thr) & valid
    n, lab, stats, cent = cv2.connectedComponentsWithStats(mask.astype(np.uint8), connectivity=8)
    # Low-threshold mask: what each blob grows into when the bar is halved.
    thr2 = p.grow_frac * thr
    mask2 = (ad >= thr2) & valid
    n2, lab2, stats2, _ = cv2.connectedComponentsWithStats(mask2.astype(np.uint8), connectivity=8)
    maskf = mask.astype(np.float32)
    chalf = max(4, rint(p.clutter_ref * scale))
    msum = box_sum(maskf, chalf)
    mcount = box_count(maskf.shape, chalf)
    adv = np.where(valid, np.minimum(ad, thr), 0).astype(np.float32)  # clipped: blobs don't dominate
    lnoise = box_mean(adv, chalf)
    lvalid = box_mean(valid.astype(np.float32), chalf)
    nhalf = max(3, rint(p.near_ref * scale))
    nsum = box_sum(maskf, nhalf)
    out = []
    max_side = p.max_side_ref * scale
    min_area = p.min_area_ref * scale * scale
    for i in range(1, n):
        x, y, w, h, area = stats[i]
        if area < min_area or max(w, h) > max_side or max(w, h) > p.max_aspect * min(w, h):
            continue
        cx, cy = cent[i]
        gx, gy = cx + x0, cy + y0
        d = float(np.hypot(gx - pred[0], gy - pred[1]))
        if d > R:
            continue
        comp = lab[y:y + h, x:x + w] == i
        peak = float(ad[y:y + h, x:x + w][comp].max())
        iy, ix = rint(cy), rint(cx)
        clutter = max(0.0, float(msum[iy, ix]) - area) / float(mcount[iy, ix])
        near = max(0.0, float(nsum[iy, ix]) - area) / max(1.0, float(area))
        if clutter > p.max_clutter:
            continue
        sign = float(np.sign(diff[y:y + h, x:x + w][comp].sum()))
        ys_, xs_ = np.nonzero(comp)
        g = int(lab2[y + ys_[0], x + xs_[0]])
        grow_side = float(max(stats2[g, cv2.CC_STAT_WIDTH], stats2[g, cv2.CC_STAT_HEIGHT]))
        grow_area = float(stats2[g, cv2.CC_STAT_AREA])
        if area >= 3:
            cov = np.cov(np.vstack([xs_, ys_]).astype(np.float64)) + np.eye(2) / 12
            ev = np.linalg.eigvalsh(cov)
            elong = float(np.sqrt(ev[1] / max(ev[0], 1e-6)))
        else:
            elong = 1.0
        local = 1.2533 * float(lnoise[iy, ix]) / max(0.05, float(lvalid[iy, ix])) + 0.5
        out.append(dict(x=gx, y=gy, w=int(w), h=int(h), area=int(area), peak=peak,
                        snr=peak / sigma, dist=d, clutter=clutter, near=near, sign=sign, grow_side=grow_side, grow_area=grow_area, elong=elong, local=local, snr_local=peak / local, masked=1 - float(lvalid[iy, ix]),
                        score=peak / sigma * np.sqrt(area) / scale))
    out.sort(key=lambda c: -c["score"])
    return out, dict(sigma=sigma, thr=thr, n_raw=n - 1)


def gated(cands, p: Params, scale: float):
    return [c for c in cands if c["snr_local"] >= p.min_snr_local and c["local"] <= p.max_local
            and c["masked"] <= 0.3 and c["dist"] <= p.pick_radius_ref * scale]


def pick(cands, p: Params, scale: float = 1.0):
    if len(cands) > p.max_raw:
        return None
    cands = [c for c in gated(cands, p, scale) if c["near"] <= p.max_near
             and c["grow_side"] <= p.max_grow_side_ref * scale and c["grow_area"] <= p.max_grow_area * c["area"]]
    if not cands or len(cands) > p.max_candidates:
        return None
    if len(cands) >= 2 and cands[0]["score"] < p.dominance * cands[1]["score"]:
        return None
    return cands[0]


def bracket_mask(rgb: np.ndarray, scale: float) -> np.ndarray:
    """Offline only: saved photos have the cyan lock-on bracket (with a dark
    halo) baked in. Cyan pixels, dilated just enough to swallow the halo."""
    r, g, b = [rgb[..., i].astype(np.int16) for i in range(3)]
    cyan = (r < 70) & (g > 170) & (g < 248) & (b > 215)   # bracketColor is (0, 212, 255)
    # real brackets are long thin strokes: drop tiny cyan-ish sky noise
    n, lab, stats, _ = cv2.connectedComponentsWithStats(cyan.astype(np.uint8), connectivity=8)
    keep = np.zeros(n, bool)
    keep[1:] = stats[1:, cv2.CC_STAT_AREA] >= 60 * scale * scale
    cyan = keep[lab]
    k = int(round(15 * scale)) | 1
    return cv2.dilate(cyan.astype(np.uint8), np.ones((k, k), np.uint8)) > 0


def remove_bracket(rgb: np.ndarray, scale: float):
    """Offline only: paint the baked bracket out so the photo looks like the
    raw still the app searches. Returns (clean rgb, mask of painted px)."""
    m = bracket_mask(rgb, scale)
    if not m.any():
        return rgb, m
    ys, xs = np.where(m)
    y0, y1 = max(0, ys.min() - 40), min(rgb.shape[0], ys.max() + 40)
    x0, x1 = max(0, xs.min() - 40), min(rgb.shape[1], xs.max() + 40)
    out = rgb.copy()
    out[y0:y1, x0:x1] = cv2.inpaint(np.ascontiguousarray(rgb[y0:y1, x0:x1]),
                                    m[y0:y1, x0:x1].astype(np.uint8), 5, cv2.INPAINT_TELEA)
    return out, m
