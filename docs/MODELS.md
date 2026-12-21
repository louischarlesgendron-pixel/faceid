# Face embedding models

The verifier needs a Core ML model that takes a face image (usually 112x112 RGB) and returns
an embedding vector (usually 128 or 512 floats). Install it with:

```bash
sudo /usr/local/libexec/faceunlock install-model FaceEmbedding.mlpackage
```

Convert from PyTorch or ONNX with [coremltools](https://github.com/apple/coremltools).

## Check the licence before you pick one

Many strong open face models (for example the InsightFace ArcFace family) are released for
non-commercial research only, and most are trained on datasets such as MS-Celeb-1M with their
own restrictions. That is why none is bundled. For personal use, check the model's licence;
for redistribution in this repo, we need a permissively licensed model with a clear training-data
story. Finding or training one is an open task.

## Threshold

`matchThreshold` in `/var/db/macfaceunlock/config.json` depends on the model. After installing
a model, run `sudo faceunlock test` several times, as yourself and with another person, and pick
a threshold well above the other person's best score.
