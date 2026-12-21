#!/usr/bin/env python3
"""Convert OpenCV Zoo's SFace face-recognition model (ONNX, Apache-2.0) to Core ML.

usage: python3 tools/convert_sface.py face_recognition_sface_2021dec.onnx FaceEmbedding.mlpackage [--check]

--check (macOS only) compares Core ML output with onnxruntime on random input.
"""
import sys

import coremltools as ct
import numpy as np
import onnx
import torch
from onnx2torch import convert

src, dst = sys.argv[1], sys.argv[2]
check = "--check" in sys.argv

torch_model = convert(onnx.load(src)).eval()
example = torch.rand(1, 3, 112, 112) * 255
# torch.jit.trace is gone in recent PyTorch; torch.export works with coremltools 8+.
if hasattr(torch, "export"):
    traced = torch.export.export(torch_model, (example,)).run_decompositions({})
else:
    traced = torch.jit.trace(torch_model, example)

# SFace subtracts the mean and scales inside the graph, so it takes raw 0-255 RGB.
mlmodel = ct.convert(
    traced,
    inputs=[ct.ImageType(name="image", shape=(1, 3, 112, 112), color_layout=ct.colorlayout.RGB, scale=1.0, bias=[0, 0, 0])],
    outputs=[ct.TensorType(name="embedding")],
    convert_to="mlprogram",
    compute_precision=ct.precision.FLOAT32,
    minimum_deployment_target=ct.target.macOS14,
)
mlmodel.short_description = "SFace 128-d face embedding for Mac Face Unlock. Input: ArcFace-aligned 112x112 RGB face."
mlmodel.license = "Apache-2.0 (OpenCV Zoo face_recognition_sface_2021dec)"
mlmodel.author = "OpenCV Zoo SFace, converted for Mac Face Unlock"
meta = mlmodel.user_defined_metadata
meta["faceunlock.model.id"] = "sface-2021dec"
# Standard (0.65) sits midway between the lowest genuine score seen so far (0.83, the
# enrolled owner at the lock screen) and the typical impostor ceiling (OpenCV's SFace 1:1
# verification threshold, 0.363), leaving a wide margin on both sides. Relaxed and strict
# sit 0.10 either side. Still to be checked against a real stranger's score with
# `faceunlock test`.
meta["faceunlock.threshold.relaxed"] = "0.55"
meta["faceunlock.threshold.standard"] = "0.65"
meta["faceunlock.threshold.strict"] = "0.75"
mlmodel.save(dst)
print(f"Saved {dst}")

if check:
    import onnxruntime as ort
    from PIL import Image

    img = (np.random.rand(112, 112, 3) * 255).astype(np.uint8)
    sess = ort.InferenceSession(src)
    ref = sess.run(None, {sess.get_inputs()[0].name: img.transpose(2, 0, 1)[None].astype(np.float32)})[0][0]
    out = ct.models.MLModel(dst).predict({"image": Image.fromarray(img)})["embedding"].reshape(-1)
    cos = float(np.dot(ref, out) / (np.linalg.norm(ref) * np.linalg.norm(out)))
    print(f"Core ML vs ONNX cosine similarity: {cos:.5f} (should be > 0.999)")
    sys.exit(0 if cos > 0.999 else 1)
