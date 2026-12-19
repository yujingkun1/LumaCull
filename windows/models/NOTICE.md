# Local image models

LumaCull evaluates all four networks offline with OpenCV DNN. No network calls or downloads occur during analysis. The quality score combines the aesthetic rating with focus, clipping and exposure checks. Face embeddings group visually similar portraits without a name lookup. Results can be wrong, especially on small, obscured or side-facing subjects. Similarity suggestions do not remove files.

## OpenCV Zoo

The following ONNX files are unmodified. The upstream model directories supply their respective licenses.

| File | Purpose | License |
| --- | --- | --- |
| [face_detection_yunet_2023mar.onnx](https://github.com/opencv/opencv_zoo/tree/main/models/face_detection_yunet) | Face boxes and landmarks | [MIT, Shiqi Yu](LICENSE-YuNet.txt) |
| [face_recognition_sface_2021dec.onnx](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface) | 128-dimensional face embeddings, contributed by Yaoyao Zhong | [Apache 2.0](LICENSE-Apache-2.0.txt) |
| [image_classification_mobilenetv2_2022apr.onnx](https://github.com/opencv/opencv_zoo/tree/main/models/image_classification_mobilenet) | Visual features and ImageNet scene categories | [Apache 2.0](LICENSE-Apache-2.0.txt) |

## Aesthetic ratings

`nima_ava.onnx` is a conversion of [idealo's AVA MobileNet](https://github.com/idealo/image-quality-assessment/tree/master/models/MobileNet), copyright 2018 idealo internet GmbH. The [Apache 2.0 license](LICENSE-NIMA.txt) is included. LumaCull changed the Keras 2.1.6 graph to ONNX, folded batch normalization into convolutions and omitted dropout during inference. No weights were retrained. The model returns a rating distribution over 1–10. These ratings estimate visual preference and cannot measure the personal importance of a photograph.

The checked-in model is ready to use. Optionally rebuild from the repository root with Python 3.11 using `h5py==3.16.0`, `numpy==2.2.6` and `onnx==1.18.0`.

```sh
curl -fL https://raw.githubusercontent.com/idealo/image-quality-assessment/master/models/MobileNet/weights_mobilenet_aesthetic_0.07.hdf5 -o /tmp/nima.hdf5
python scripts/convert_nima.py /tmp/nima.hdf5
```

The converter verifies the source checkpoint before conversion. SHA-256 checksums of the bundled models follow.

```
8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4  face_detection_yunet_2023mar.onnx
0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79  face_recognition_sface_2021dec.onnx
c0c3f76d93fa3fd6580652a45618618a220fced18babf65774ed169de0432ad5  image_classification_mobilenetv2_2022apr.onnx
ce04a115fcc9398063c9b11c6da440ac2324bc0e1ac431c764a6264c5e762cdf  nima_ava.onnx
```
