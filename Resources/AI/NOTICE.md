# SFace model notice

LumaCull uses the [OpenCV Zoo SFace 2021dec model](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface) contributed by Yaoyao Zhong. The upstream directory distributes the model under the Apache License 2.0. The original license accompanies this notice in [LICENSE](LICENSE).

LumaCull converted the ONNX inference graph to Core ML. The conversion folds input normalization into image preprocessing, omits inference-time dropout and stores weights using half precision. The graph produces a 128-dimensional descriptor from an aligned 112 × 112 RGB crop. No training or fine-tuning took place. Inclusion implies no endorsement by the original authors.

The app computes descriptors locally for visual grouping. It does not identify anyone by name. Grouping is approximate. Low resolution, profile views, masks or lighting changes can cause splits or false matches. If Core ML cannot load this resource, Vision feature prints on aligned face crops provide a more conservative similarity fallback. Those vectors are never mixed with SFace vectors.

## Optional rebuild

The checked-in model is ready to bundle. Rebuilding it requires Python 3.11 and these packages.

```sh
python3.11 -m venv /tmp/lumacull-model
/tmp/lumacull-model/bin/pip install coremltools==9.0 onnx==1.18.0 numpy==2.2.6
curl -fL https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_recognition_sface/face_recognition_sface_2021dec.onnx -o /tmp/sface.onnx
/tmp/lumacull-model/bin/python scripts/convert_sface.py /tmp/sface.onnx
```

The converter checks the original ONNX SHA-256 `0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79` before parsing it. The package includes only the converted model.
