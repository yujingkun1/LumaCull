#!/usr/bin/env python3
"""Rebuild the Windows aesthetic network from idealo's NIMA Keras weights.

This optional conversion step needs h5py, numpy and onnx. The end-user app
uses only OpenCV DNN. See windows/models/NOTICE.md for source and license.
"""
import argparse
import hashlib
from pathlib import Path

import h5py
import numpy as np
import onnx
from onnx import TensorProto, helper, numpy_helper

SHA256 = "e563ad91b3d47410e45f7238f07ab8f6abd1bd0c4b18a4b0af9c681a21a91cb2"
DEST = Path(__file__).resolve().parents[1] / "windows/models/nima_ava.onnx"


def convert(source: Path) -> None:
    if hashlib.sha256(source.read_bytes()).hexdigest() != SHA256:
        raise ValueError("Expected idealo's original weights_mobilenet_aesthetic_0.07.hdf5")
    nodes = []
    params = []
    layer = "image"

    def tensor(name, data):
        params.append(numpy_helper.from_array(np.ascontiguousarray(data, dtype=np.float32), name))
        return name

    def op(kind, output, *inputs, **attrs):
        nonlocal layer
        nodes.append(helper.make_node(kind, [layer, *inputs], [output], name=output, **attrs))
        layer = output

    with h5py.File(source, "r") as weights:
        def read(name, variable):
            return weights[f"{name}/{name}/{variable}:0"][:]

        def conv(name, stride=1, depthwise=False):
            kernel = read(name, "depthwise_kernel" if depthwise else "kernel")
            # H,W,C,M -> C,M,H,W for depthwise; H,W,C,O -> O,C,H,W otherwise.
            kernel = kernel.transpose((2, 3, 0, 1) if depthwise else (3, 2, 0, 1))
            # Fold Keras inference-time batch normalization into the convolution.
            bn = name + "_bn"
            gain = read(bn, "gamma") / np.sqrt(read(bn, "moving_variance") + 0.001)
            bias = read(bn, "beta") - gain * read(bn, "moving_mean")
            adjusted = kernel * gain[:, None, None, None]
            size = kernel.shape[-1]
            op("Conv", name, tensor(name + "_w", adjusted), tensor(name + "_b", bias),
               kernel_shape=[size, size], pads=[size // 2] * 4, strides=[stride, stride],
               group=kernel.shape[0] if depthwise else 1)
            op("Clip", name + "_relu6", min=0., max=6.)

        # Original Keras 2.1.6 MobileNet uses symmetric padding, also at stride 2.
        conv("conv1", stride=2)
        for i in range(1, 14):
            conv(f"conv_dw_{i}", 2 if i in (2, 4, 6, 12) else 1, depthwise=True)
            conv(f"conv_pw_{i}")
        op("GlobalAveragePool", "pool")
        op("Flatten", "features", axis=1)
        op("Gemm", "ratings", tensor("kernel", read("dense_1", "kernel").T),
           tensor("bias", read("dense_1", "bias")), transB=1)
        op("Softmax", "probability", axis=1)
    graph = helper.make_graph(
        nodes, "NIMA-MobileNet-AVA",
        [helper.make_tensor_value_info("image", TensorProto.FLOAT, [1, 3, 224, 224])],
        [helper.make_tensor_value_info("probability", TensorProto.FLOAT, [1, 10])],
        initializer=params,
    )
    model = helper.make_model(graph, producer_name="LumaCull", ir_version=7,
                              opset_imports=[helper.make_opsetid("", 10)])
    model.doc_string = "Converted idealo NIMA AVA aesthetic weights. Apache-2.0. Source SHA256 " + SHA256
    onnx.checker.check_model(model)
    onnx.save(model, DEST)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    convert(parser.parse_args().source)
