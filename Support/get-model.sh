#!/bin/bash
# Downloads OpenCV Zoo's SFace model (Apache-2.0), converts it to Core ML and checks it.
# Run as your normal user, then install with:
#   sudo /usr/local/libexec/faceunlock install-model build/FaceEmbedding.mlpackage
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"
mkdir -p build/model
ONNX=build/model/face_recognition_sface_2021dec.onnx
URL="https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_recognition_sface/face_recognition_sface_2021dec.onnx"
SHA256="0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79"

[[ -f "$ONNX" ]] || curl -fL --progress-bar -o "$ONNX" "$URL"
echo "$SHA256  $ONNX" | shasum -a 256 -c -

python3 -m venv build/model/venv
build/model/venv/bin/pip install -q --upgrade pip
build/model/venv/bin/pip install -q torch onnx onnx2torch coremltools onnxruntime pillow numpy
build/model/venv/bin/python -I tools/convert_sface.py "$ONNX" build/FaceEmbedding.mlpackage --check

echo
echo "Next: sudo /usr/local/libexec/faceunlock install-model build/FaceEmbedding.mlpackage"
