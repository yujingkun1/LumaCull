#!/usr/bin/env python3
"""Rebuild Resources/AI/SFace.mlmodel from OpenCV Zoo's December 2021 ONNX.

Conversion only. No Python or network access is required at runtime.
See Resources/AI/NOTICE.md for source URL and reproduction instructions.
"""

import argparse
import hashlib
from pathlib import Path

import coremltools as ct
import onnx
from coremltools.models import datatypes
from coremltools.models.neural_network import NeuralNetworkBuilder

SHA256 = "0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79"
MODEL = Path(__file__).resolve().parent.parent / "Resources/AI/SFace.mlmodel"


def convert(source: Path) -> None:
    if hashlib.sha256(source.read_bytes()).hexdigest() != SHA256:
        raise ValueError("Expected the unmodified 2021dec FP32 SFace ONNX checkpoint.")
    graph = onnx.load(source).graph
    params = {i.name: onnx.numpy_helper.to_array(i) for i in graph.initializer}
    builder = NeuralNetworkBuilder(
        [("face", datatypes.Array(3, 112, 112))],
        [("fc1", datatypes.Array(128))],
        use_float_arraytype=True,
    )
    # The model is a single feed-forward stream. Absorb input normalization
    # into the image preprocessor and omit the inference-time no-op dropout.
    blob = "face"
    for node in graph.node:
        op = node.op_type
        if op in {"Sub", "Mul", "Dropout"}:
            continue
        values = [params[name] for name in node.input[1:]]
        attr = {a.name: onnx.helper.get_attribute_value(a) for a in node.attribute}
        io = dict(name=node.name, input_name=blob, output_name=node.output[0])
        if op == "Conv":
            weight, = values
            channels, kernel_channels, height, width = weight.shape
            top, left, bottom, right = attr["pads"]
            sy, sx = attr["strides"]
            builder.add_convolution(
                io.pop("name"), kernel_channels, channels, height, width, sy, sx, "valid",
                attr["group"], weight.transpose(2, 3, 1, 0), None, False,
                padding_top=top, padding_bottom=bottom, padding_left=left,
                padding_right=right, dilation_factors=attr["dilations"], **io
            )
        elif op == "BatchNormalization":
            builder.add_batchnorm(
                channels=len(values[0]), gamma=values[0], beta=values[1],
                mean=values[2], variance=values[3], epsilon=attr["epsilon"], **io
            )
        elif op == "PRelu":
            builder.add_activation(non_linearity="PRELU", params=values[0].ravel(), **io)
        elif op == "Flatten":
            builder.add_flatten(mode=0, **io)
        elif op == "Gemm":
            matrix, bias = values
            builder.add_inner_product(
                W=matrix, b=bias, input_channels=matrix.shape[1],
                output_channels=matrix.shape[0], has_bias=True, **io
            )
        else:
            raise ValueError(op)
        blob = node.output[0]
    scale = params["scalar_op2"].item()
    bias = -params["scalar_op1"].item() * scale
    builder.set_pre_processing_parameters(
        image_input_names=["face"], image_scale=scale,
        red_bias=bias, green_bias=bias, blue_bias=bias,
    )
    spec = ct.models.utils._convert_neural_network_spec_weights_to_fp16(builder.spec)
    meta = spec.description.metadata
    meta.author = "Yaoyao Zhong / OpenCV Zoo. Core ML conversion for LumaCull."
    meta.license = "Apache-2.0"
    meta.shortDescription = "SFace 2021dec. 112px RGB aligned face to 128D embedding, FP16 weights."
    meta.userDefined["source_sha256"] = SHA256
    ct.models.utils.save_spec(spec, str(MODEL))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    convert(parser.parse_args().source)
