# Face embedding models

The verifier needs a Core ML model that takes a face image (usually 112x112 RGB) and returns
an embedding vector (usually 128 or 512 floats). Install it with:

```bash
sudo /usr/local/libexec/faceunlock install-model FaceEmbedding.mlpackage
```

Convert from PyTorch or ONNX with [coremltools](https://github.com/apple/coremltools); see
`tools/convert_sface.py` for an example. Add `faceunlock.model.id` and
`faceunlock.threshold.relaxed|standard|strict` to the model's user metadata.

## Recommended: OpenCV SFace (Apache-2.0)

```bash
./Support/get-model.sh          # downloads, checks the SHA-256, converts, verifies against ONNX
sudo /usr/local/libexec/faceunlock install-model build/FaceEmbedding.mlpackage
```

[SFace](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface) is a
128-d MobileFaceNet-style model released by OpenCV under Apache-2.0. Faces are aligned to the
standard ArcFace 5-point template (eyes, nose tip, mouth corners) using Apple Vision landmarks
before embedding. Its match thresholds (relaxed 0.55, standard 0.65, strict 0.75 cosine) are
stored in the model's metadata. Standard sits midway between the lowest genuine score seen
so far (about 0.83, the owner at the lock screen) and the typical impostor ceiling (OpenCV's
own SFace verification threshold, 0.363), so there is a wide margin on both sides. They are
not yet checked against a real stranger's score: run `faceunlock test` with another person
and keep the threshold well above their best score.

The model file isn't committed to this repo; the script fetches it from OpenCV's repository.

## Other models

Many strong open face models (for example the InsightFace ArcFace family) are released for
non-commercial research only, and most are trained on datasets such as MS-Celeb-1M with their
own restrictions. That is why none is bundled. For personal use, check the model's licence;
for redistribution in this repo, we need a permissively licensed model with a clear training-data
story. Finding or training one is an open task.

## Threshold

`matchThreshold` in `/var/db/macfaceunlock/config.json` depends on the model. After installing
a model, run `sudo faceunlock test` several times, as yourself and with another person, and pick
a threshold well above the other person's best score.
