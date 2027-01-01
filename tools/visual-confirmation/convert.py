#!/usr/bin/env python3
"""
convert.py — YOLOX-Small (COCO) → CoreML .mlpackage → INT8.

Tailspot "visual confirmation" spike. Produces a CoreML airplane detector and
proves the conversion chain end-to-end on macOS. Reproducible: weights are
pulled from the Apache-2.0 Pixeltable YOLOX fork (`pixeltable-yolox`), traced,
converted to CoreML, and INT8 weight-quantized.

Design decisions (see REPORT.md for the full rationale):

  * Model: YOLOX-S, COCO-pretrained, Apache-2.0 weights via
    `pixeltable_yolox`'s `Yolox.from_pretrained("yolox_s")`.
    NOT Ultralytics (AGPL) and NOT YOLO-NAS (non-commercial).

  * NMS is NOT baked into the model. Decode + NMS live in Swift (and in
    validate.py's numpy mirror). The exported model emits the raw decoded
    detection tensor only.

  * GRID/STRIDE DECODE *IS* baked in (head.decode_in_inference = True, the
    library default). So the model output is already in letterbox-pixel xywh
    space — Swift does NOT need to rebuild the 8400-anchor grid/stride table.
    The full anchor layout is still documented in REPORT.md for verification.

  * Input: 1x3x640x640, RGB, raw 0-255 pixel values (NCHW). YOLOX with
    legacy=False applies NO /255 and NO mean/std normalization, so the CoreML
    model takes raw pixel values directly. Letterbox (pad-to-square with 114)
    happens BEFORE the model, on the Swift/numpy side.

  * Output: [1, 8400, 85] float. Per anchor: [cx, cy, w, h, obj, cls0..cls79].
    cx,cy,w,h are in 640x640 letterbox-pixel space. obj and the 80 class
    scores are already sigmoid-activated. Airplane = COCO class index 4.

  * coremltools ML-program format, minimum_deployment_target = iOS 16.
    INT8 weight quantization via
    coremltools.optimize.coreml.linear_quantize_weights.

Disk hygiene: the FP16 .mlpackage is kept in out/ (gitignored) for validate.py
to compare sizes; pixeltable-yolox caches the .pth weights in ~/.cache/yolox/,
outside the repo. Delete out/ and ~/.cache/yolox to reclaim space after the
committed INT8 .mlpackage exists.

Run:  .venv/bin/python convert.py
"""
from __future__ import annotations

import shutil
import sys
import warnings
from pathlib import Path

warnings.filterwarnings("ignore")

import numpy as np
import torch

HERE = Path(__file__).resolve().parent
OUT = HERE / "out"
OUT.mkdir(exist_ok=True)

INPUT_SIZE = 640
MLPACKAGE_FP16 = OUT / "YoloxAirplane_fp16.mlpackage"
MLPACKAGE_INT8 = HERE / "YoloxAirplane_int8.mlpackage"  # committed artifact
INPUT_NAME = "image"
OUTPUT_NAME = "detections"


def log(msg: str) -> None:
    print(f"[convert] {msg}", flush=True)


def load_model() -> torch.nn.Module:
    """Load YOLOX-S COCO weights from the Apache-2.0 Pixeltable fork."""
    from yolox.models import Yolox

    log("loading YOLOX-S (COCO) from pixeltable-yolox 'yolox_s' ...")
    # from_pretrained returns a thin Yolox wrapper (.module = the nn.Module,
    # .processor = pre/post helpers). We export the underlying nn.Module.
    wrapper = Yolox.from_pretrained("yolox_s", device="cpu")
    model = wrapper.module
    model.eval()

    # Keep grid/stride decode baked in (library default). NMS is NOT here.
    # head.decode_in_inference stays True so the forward emits decoded xywh.
    head = model.head
    assert getattr(head, "decode_in_inference", True), \
        "expected decode_in_inference=True so output is in pixel space"
    log("model loaded; decode_in_inference=True (grid/stride decode baked in)")
    return model


def convert_coreml(model: torch.nn.Module) -> "object":
    import coremltools as ct

    # coremltools 7+ removed the ONNX frontend, so we convert from a traced
    # TorchScript graph (the well-supported path).
    log("tracing TorchScript graph for CoreML conversion ...")
    example = torch.rand(1, 3, INPUT_SIZE, INPUT_SIZE, dtype=torch.float32)
    with torch.no_grad():
        traced = torch.jit.trace(model, example)

    log("converting TorchScript -> CoreML ML-program (iOS16 target) ...")
    # The model takes raw 0-255 RGB NCHW; no scale/bias because YOLOX
    # legacy=False does no normalization. We use a plain TensorType input (NOT
    # ImageType): the Swift side does the letterbox + RGB ordering and hands the
    # model a raw MLMultiArray. This keeps the spike's preprocessing explicit
    # and matched to validate.py's numpy mirror.
    mlmodel = ct.convert(
        traced,
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS16,
        inputs=[
            ct.TensorType(
                name=INPUT_NAME,
                shape=(1, 3, INPUT_SIZE, INPUT_SIZE),
                dtype=np.float32,
            )
        ],
        outputs=[ct.TensorType(name=OUTPUT_NAME, dtype=np.float32)],
        compute_precision=ct.precision.FLOAT16,
    )
    mlmodel.short_description = (
        "YOLOX-S COCO airplane detector (Tailspot spike). Input 1x3x640x640 "
        "RGB raw 0-255 NCHW. Output [1,8400,85] decoded xywh+obj+80cls "
        "(letterbox-pixel space, sigmoid applied). NMS in Swift. Airplane=cls4."
    )
    mlmodel.author = "Tailspot visual-confirmation spike"
    mlmodel.license = "Apache-2.0 (weights: pixeltable-yolox YOLOX-S COCO)"

    if MLPACKAGE_FP16.exists():
        shutil.rmtree(MLPACKAGE_FP16)
    mlmodel.save(str(MLPACKAGE_FP16))
    log(f"FP16 CoreML saved: {MLPACKAGE_FP16.name}")
    return mlmodel


def quantize_int8(mlmodel: "object") -> None:
    import coremltools as ct
    from coremltools.optimize.coreml import (
        OpLinearQuantizerConfig,
        OptimizationConfig,
        linear_quantize_weights,
    )

    log("INT8 weight quantization (linear, per-channel) ...")
    op_cfg = OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8")
    cfg = OptimizationConfig(global_config=op_cfg)
    quant = linear_quantize_weights(mlmodel, config=cfg)

    if MLPACKAGE_INT8.exists():
        shutil.rmtree(MLPACKAGE_INT8)
    quant.save(str(MLPACKAGE_INT8))
    log(f"INT8 CoreML saved: {MLPACKAGE_INT8.name}")


def dir_size_mb(path: Path) -> float:
    total = 0
    for p in path.rglob("*"):
        if p.is_file():
            total += p.stat().st_size
    return total / 1e6


def main() -> int:
    model = load_model()
    mlmodel = convert_coreml(model)
    del model  # free torch graph before quantization
    quantize_int8(mlmodel)

    log("--- artifact sizes ---")
    if MLPACKAGE_FP16.exists():
        log(f"  FP16 .mlpackage: {dir_size_mb(MLPACKAGE_FP16):.2f} MB")
    if MLPACKAGE_INT8.exists():
        log(f"  INT8 .mlpackage: {dir_size_mb(MLPACKAGE_INT8):.2f} MB")

    log("done. Run validate.py next, then delete out/ and ~/.cache/yolox "
        "to reclaim disk.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
