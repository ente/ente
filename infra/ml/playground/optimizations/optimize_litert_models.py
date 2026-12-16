#!/usr/bin/env python3
from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import onnxruntime as ort
from ai_edge_litert.interpreter import Interpreter, OpResolverType
from tensorflow.lite.python import schema_py_generated as schema
from tensorflow.lite.tools import flatbuffer_utils

OPS = schema.BuiltinOperator
OP_NAMES = {
    value: name for name, value in vars(OPS).items() if not name.startswith("_")
}
WEIGHT_OPS = {"CONV_2D", "DEPTHWISE_CONV_2D", "FULLY_CONNECTED", "BATCH_MATMUL"}
YOLO_FIELDS = 16
YOLO_DETECTION_CONVS = [f"wa/model.23/m.{scale}/Conv_output_nhwc" for scale in range(3)]
YOLO_ANCHORS = (
    (4, 5, 8, 10, 13, 16),
    (23, 29, 43, 55, 73, 105),
    (146, 217, 231, 300, 335, 433),
)
YOLO_STRIDES = (8, 16, 32)
YOLO_INPUT_SIZE = 640
MIN_ONNX_COSINE = 0.9999


@dataclass(frozen=True)
class Source:
    file_name: str
    sha256: str
    converter: str
    nhwc_input: str | None
    output: str
    half_weights: bool


SOURCES = {
    "face_detection": Source(
        "yolov5s_face_640_640_static_b1.onnx",
        "e047647409403d52696035ecd445792173e50d7fbdcccac97b958a585db9aa3d",
        "flatbuffer_direct",
        None,
        "yolov5s_face_640_640_rawhead.tflite",
        False,
    ),
    "face_embedding": Source(
        "mobilefacenet_portable_static_b1.onnx",
        "0763fc33f54e138476194da95987e133b3e976075a6b1d3e1b2caedb251b1a36",
        "tf_converter",
        "img_inputs",
        "mobilefacenet_prelu_fp16w.tflite",
        True,
    ),
    "clip_image": Source(
        "mobileclip_s2_image_gelu_opset20.onnx",
        "205a430af825e501c5138e5bb9abea942482a7a4fd4a680e98e47cf0830dce7e",
        "flatbuffer_direct",
        None,
        "mobileclip_s2_image_static_fp16w.tflite",
        True,
    ),
}


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


class Graph:
    def __init__(self, path: Path) -> None:
        self.model = flatbuffer_utils.read_model(str(path))
        self.subgraph = self.model.subgraphs[0]

    @property
    def operators(self) -> list:
        return self.subgraph.operators

    def op_name(self, op) -> str:
        code = self.model.operatorCodes[op.opcodeIndex]
        return OP_NAMES[max(code.builtinCode, code.deprecatedBuiltinCode)]

    def tensor(self, index: int):
        return self.subgraph.tensors[index]

    def tensor_index(self, name: str) -> int:
        for index, tensor in enumerate(self.subgraph.tensors):
            if tensor.name.decode() == name:
                return index
        raise KeyError(name)

    def shape(self, index: int) -> list[int]:
        return [int(d) for d in self.tensor(index).shape]

    def producers(self) -> dict[int, object]:
        return {int(output): op for op in self.operators for output in op.outputs}

    def consumers(self) -> dict[int, list]:
        result: dict[int, list] = {}
        for op in self.operators:
            for index in op.inputs:
                result.setdefault(int(index), []).append(op)
        return result

    def is_constant(self, index: int) -> bool:
        data = self.model.buffers[self.tensor(index).buffer].data
        return data is not None and len(data) > 0 and index not in self.producers()

    def values(self, index: int, dtype) -> np.ndarray:
        tensor = self.tensor(index)
        return np.frombuffer(bytes(self.model.buffers[tensor.buffer].data), dtype=dtype)

    def set_shape(self, index: int, shape: list[int]) -> None:
        tensor = self.tensor(index)
        tensor.shape = np.asarray(shape, dtype=np.int32)
        tensor.shapeSignature = np.asarray(shape, dtype=np.int32)

    def add_tensor(
        self, shape: list[int], tensor_type: int, name: str, data: bytes | None = None
    ) -> int:
        buffer = schema.BufferT()
        buffer.data = data
        self.model.buffers.append(buffer)
        tensor = schema.TensorT()
        tensor.shape = np.asarray(shape, dtype=np.int32)
        tensor.type = tensor_type
        tensor.buffer = len(self.model.buffers) - 1
        tensor.name = name.encode()
        if data is None:
            tensor.shapeSignature = np.asarray(shape, dtype=np.int32)
        self.subgraph.tensors.append(tensor)
        return len(self.subgraph.tensors) - 1

    def add_int32(self, values: list[int], name: str) -> int:
        return self.add_tensor(
            [len(values)],
            schema.TensorType.INT32,
            name,
            np.asarray(values, np.int32).tobytes(),
        )

    def opcode(self, builtin: int) -> int:
        for index, code in enumerate(self.model.operatorCodes):
            if max(code.builtinCode, code.deprecatedBuiltinCode) == builtin:
                return index
        code = schema.OperatorCodeT()
        code.builtinCode = builtin
        code.deprecatedBuiltinCode = min(builtin, 127)
        code.version = 1
        self.model.operatorCodes.append(code)
        return len(self.model.operatorCodes) - 1

    def make_op(
        self,
        builtin: int,
        inputs: list[int],
        outputs: list[int],
        options_type: int = 0,
        options=None,
    ):
        op = schema.OperatorT()
        op.opcodeIndex = self.opcode(builtin)
        op.inputs = np.asarray(inputs, dtype=np.int32)
        op.outputs = np.asarray(outputs, dtype=np.int32)
        op.builtinOptionsType = options_type
        op.builtinOptions = options
        return op

    def write(self, path: Path) -> None:
        flatbuffer_utils.write_model(self.model, str(path))


def drop_dead_ops(graph: Graph) -> int:
    before = len(graph.operators)
    while True:
        consumed = {int(i) for op in graph.operators for i in op.inputs} | {
            int(i) for i in graph.subgraph.outputs
        }
        alive = [
            op for op in graph.operators if any(int(o) in consumed for o in op.outputs)
        ]
        if len(alive) == len(graph.operators):
            return before - len(alive)
        graph.subgraph.operators = alive


def strip_unused(graph: Graph) -> None:
    subgraph = graph.subgraph
    used = sorted(
        {
            int(i)
            for op in subgraph.operators
            for i in [*op.inputs, *op.outputs]
            if int(i) >= 0
        }
        | {int(i) for i in subgraph.inputs}
        | {int(i) for i in subgraph.outputs}
    )
    remap = {old: new for new, old in enumerate(used)}
    subgraph.tensors = [subgraph.tensors[i] for i in used]
    for op in subgraph.operators:
        op.inputs = np.asarray(
            [remap[int(i)] if int(i) >= 0 else -1 for i in op.inputs], dtype=np.int32
        )
        op.outputs = np.asarray([remap[int(i)] for i in op.outputs], dtype=np.int32)
    subgraph.inputs = np.asarray(
        [remap[int(i)] for i in subgraph.inputs], dtype=np.int32
    )
    subgraph.outputs = np.asarray(
        [remap[int(i)] for i in subgraph.outputs], dtype=np.int32
    )
    for signature in graph.model.signatureDefs or []:
        for tensor_map in [*(signature.inputs or []), *(signature.outputs or [])]:
            tensor_map.tensorIndex = remap[int(tensor_map.tensorIndex)]
    buffers = sorted(
        {0}
        | {int(t.buffer) for t in subgraph.tensors}
        | {int(m.buffer) for m in graph.model.metadata or []}
    )
    buffer_remap = {old: new for new, old in enumerate(buffers)}
    graph.model.buffers = [graph.model.buffers[i] for i in buffers]
    for tensor in subgraph.tensors:
        tensor.buffer = buffer_remap[int(tensor.buffer)]
    for metadata in graph.model.metadata or []:
        metadata.buffer = buffer_remap[int(metadata.buffer)]
    codes = sorted({int(op.opcodeIndex) for op in subgraph.operators})
    code_remap = {old: new for new, old in enumerate(codes)}
    graph.model.operatorCodes = [graph.model.operatorCodes[i] for i in codes]
    for op in subgraph.operators:
        op.opcodeIndex = code_remap[int(op.opcodeIndex)]


def runtime_shapes(path: Path) -> dict[int, list[int]]:
    interpreter = Interpreter(
        model_path=str(path),
        experimental_op_resolver_type=OpResolverType.BUILTIN_WITHOUT_DEFAULT_DELEGATES,
        experimental_preserve_all_tensors=True,
    )
    interpreter.allocate_tensors()
    for detail in interpreter.get_input_details():
        interpreter.set_tensor(
            detail["index"], np.zeros(detail["shape"], dtype=detail["dtype"])
        )
    interpreter.invoke()
    return {
        d["index"]: [int(x) for x in d["shape"]]
        for d in interpreter.get_tensor_details()
    }


def make_shapes_static(graph: Graph, path: Path) -> int:
    fixed = 0
    shapes = runtime_shapes(path)
    for index, tensor in enumerate(graph.subgraph.tensors):
        actual = shapes.get(index)
        if actual is None:
            continue
        signature = (
            []
            if tensor.shapeSignature is None
            else [int(d) for d in tensor.shapeSignature]
        )
        if graph.shape(index) != actual or (signature and signature != actual):
            graph.set_shape(index, actual)
            fixed += 1
    return fixed


def fold_reshape_shapes(graph: Graph) -> int:
    folded = 0
    for op in graph.operators:
        if (
            graph.op_name(op) != "RESHAPE"
            or len(op.inputs) < 2
            or graph.is_constant(int(op.inputs[1]))
        ):
            continue
        output = int(op.outputs[0])
        op.inputs[1] = graph.add_int32(
            graph.shape(output), graph.tensor(output).name.decode() + "_static_shape"
        )
        folded += 1
    return folded


def rank4_attention_splits(graph: Graph) -> int:
    rewritten = 0
    consumers = graph.consumers()
    for op in list(graph.operators):
        output = int(op.outputs[0])
        shape = graph.shape(output)
        if graph.op_name(op) != "RESHAPE" or len(shape) != 5 or shape[0] != 1:
            continue
        (transpose,) = consumers[output]
        if graph.op_name(transpose) != "TRANSPOSE" or graph.values(
            int(transpose.inputs[1]), np.int32
        ).tolist() != [
            2,
            0,
            3,
            1,
            4,
        ]:
            continue
        _, tokens, parts, heads, width = shape
        name = graph.tensor(output).name.decode()
        op.inputs[1] = graph.add_int32(
            [tokens, parts, heads, width], name + "_rank4_shape"
        )
        graph.set_shape(output, [tokens, parts, heads, width])
        transpose.inputs[1] = graph.add_int32([1, 2, 0, 3], name + "_rank4_perm")
        graph.set_shape(int(transpose.outputs[0]), [parts, heads, tokens, width])
        for part in consumers[int(transpose.outputs[0])]:
            begin = graph.values(int(part.inputs[1]), np.int32)[0]
            part.inputs[1] = graph.add_int32(
                [int(begin), 0, 0, 0], name + "_rank4_begin"
            )
            part.inputs[2] = graph.add_int32(
                [1, heads, tokens, width], name + "_rank4_size"
            )
            graph.set_shape(int(part.outputs[0]), [1, heads, tokens, width])
        rewritten += 1
    return rewritten


def raw_yolo_head(graph: Graph) -> int:
    output = int(graph.subgraph.outputs[0])
    rows = []
    new_ops = []
    for scale, name in enumerate(YOLO_DETECTION_CONVS):
        conv = graph.tensor_index(name)
        _, height, width, channels = graph.shape(conv)
        shape = [1, height * width * channels // YOLO_FIELDS, YOLO_FIELDS]
        flat = graph.add_tensor(
            shape, schema.TensorType.FLOAT32, f"yolo_raw_head_{scale}"
        )
        options = schema.ReshapeOptionsT()
        options.newShape = shape
        new_ops.append(
            graph.make_op(
                OPS.RESHAPE,
                [conv, graph.add_int32(shape, f"yolo_raw_head_{scale}_shape")],
                [flat],
                schema.BuiltinOptions.ReshapeOptions,
                options,
            )
        )
        rows.append(flat)
    options = schema.ConcatenationOptionsT()
    options.axis = 1
    new_ops.append(
        graph.make_op(
            OPS.CONCATENATION,
            rows,
            [output],
            schema.BuiltinOptions.ConcatenationOptions,
            options,
        )
    )
    graph.subgraph.operators = [
        op for op in graph.operators if output not in op.outputs
    ] + new_ops
    return drop_dead_ops(graph)


def chained_spp_pools(graph: Graph) -> int:
    groups: dict[int, list] = {}
    for op in graph.operators:
        options = op.builtinOptions
        if (
            graph.op_name(op) == "MAX_POOL_2D"
            and options.strideW == 1
            and options.strideH == 1
            and options.padding == schema.Padding.SAME
        ):
            groups.setdefault(int(op.inputs[0]), []).append(op)
    rewritten = 0
    for source, pools in groups.items():
        pools.sort(key=lambda op: op.builtinOptions.filterWidth)
        sizes = [op.builtinOptions.filterWidth for op in pools]
        base = sizes[0]
        if sizes != [base, 2 * base - 1, 3 * base - 2]:
            continue
        positions = sorted(graph.operators.index(op) for op in pools)
        previous = source
        for op in pools:
            op.builtinOptions.filterWidth = base
            op.builtinOptions.filterHeight = base
            op.inputs[0] = previous
            previous = int(op.outputs[0])
        for position, op in zip(positions, pools):
            graph.operators[position] = op
        rewritten += 1
    return rewritten


def scalar(graph: Graph, index: int) -> float | None:
    if not graph.is_constant(index):
        return None
    values = graph.values(index, np.float32)
    return float(values[0]) if values.size == 1 else None


def native_prelu(graph: Graph) -> int:
    producers = graph.producers()
    consumers = graph.consumers()
    replaced: dict[int, object] = {}
    removed: set[int] = set()
    for op in graph.operators:
        if graph.op_name(op) != "SUB":
            continue
        relu = producers.get(int(op.inputs[0]))
        scale = producers.get(int(op.inputs[1]))
        if (
            relu is None
            or scale is None
            or graph.op_name(relu) != "RELU"
            or graph.op_name(scale) != "MUL"
        ):
            continue
        x = int(relu.inputs[0])
        negated, alpha = (int(i) for i in scale.inputs)
        if not graph.is_constant(alpha):
            negated, alpha = alpha, negated
        negate = producers.get(negated)
        if negate is None or graph.op_name(negate) != "MUL":
            continue
        if (
            negate.builtinOptions.fusedActivationFunction
            != schema.ActivationFunctionType.RELU
        ):
            continue
        constant = [int(i) for i in negate.inputs if int(i) != x]
        if len(constant) != 1 or scalar(graph, constant[0]) != -1.0:
            continue
        if any(
            len(consumers[int(t)]) != 1
            for t in (relu.outputs[0], scale.outputs[0], negate.outputs[0])
        ):
            continue
        channels = graph.shape(alpha)[-1]
        graph.tensor(alpha).shape = np.asarray([1, 1, channels], dtype=np.int32)
        replaced[id(op)] = graph.make_op(OPS.PRELU, [x, alpha], [int(op.outputs[0])])
        removed.update({id(relu), id(scale), id(negate)})
    graph.subgraph.operators = [
        replaced.get(id(op), op) for op in graph.operators if id(op) not in removed
    ]
    return len(replaced)


def is_weight_operand(graph: Graph, op, index: int) -> bool:
    name = graph.op_name(op)
    positions = [
        position for position, value in enumerate(op.inputs) if int(value) == index
    ]
    if name == "BATCH_MATMUL":
        return True
    return name in WEIGHT_OPS and positions == [1]


def fp16_weights(graph: Graph) -> int:
    consumers = graph.consumers()
    dequantize_ops = []
    for index, users in consumers.items():
        tensor = graph.tensor(index)
        if (
            tensor.type != schema.TensorType.FLOAT32
            or not graph.is_constant(index)
            or not all(is_weight_operand(graph, op, index) for op in users)
        ):
            continue
        half = graph.add_tensor(
            graph.shape(index),
            schema.TensorType.FLOAT16,
            tensor.name.decode() + "_fp16",
            graph.values(index, np.float32).astype(np.float16).tobytes(),
        )
        weights = graph.add_tensor(
            graph.shape(index),
            schema.TensorType.FLOAT32,
            tensor.name.decode() + "_dequantized",
        )
        dequantize_ops.append(graph.make_op(OPS.DEQUANTIZE, [half], [weights]))
        for op in users:
            op.inputs = np.asarray(
                [weights if int(i) == index else int(i) for i in op.inputs],
                dtype=np.int32,
            )
    graph.subgraph.operators = dequantize_ops + list(graph.operators)
    return len(dequantize_ops)


def convert(source: Source, onnx_path: Path, work: Path) -> Path:
    command = [
        sys.executable,
        "-m",
        "onnx2tf",
        "-i",
        str(onnx_path),
        "-o",
        str(work),
        "-tb",
        source.converter,
        "-coion",
    ]
    if source.nhwc_input:
        command += ["-kt", source.nhwc_input]
    subprocess.run(command, check=True, cwd=work, stdout=subprocess.DEVNULL)
    return work / f"{onnx_path.stem}_float32.tflite"


def rewrite(key: str, graph: Graph, converted: Path) -> dict[str, int]:
    if key == "face_detection":
        return {
            "raw_head_dead_ops": raw_yolo_head(graph),
            "chained_spp_pools": chained_spp_pools(graph),
        }
    if key == "face_embedding":
        return {"native_prelu": native_prelu(graph)}
    return {
        "static_shapes": make_shapes_static(graph, converted),
        "folded_reshapes": fold_reshape_shapes(graph),
        "dead_ops": drop_dead_ops(graph),
        "rank4_attention_splits": rank4_attention_splits(graph),
    }


def decode_raw_yolo(raw: np.ndarray) -> np.ndarray:
    rows = raw.reshape(-1, YOLO_FIELDS).astype(np.float32)
    decoded = []
    offset = 0
    for anchors, stride in zip(YOLO_ANCHORS, YOLO_STRIDES):
        size = YOLO_INPUT_SIZE // stride
        count = len(anchors) // 2
        cells = rows[offset : offset + size * size * count].reshape(
            size, size, count, YOLO_FIELDS
        )
        offset += size * size * count
        sigmoid = 1 / (1 + np.exp(-cells))
        grid_y, grid_x = np.meshgrid(
            np.arange(size, dtype=np.float32),
            np.arange(size, dtype=np.float32),
            indexing="ij",
        )
        grid = np.stack([grid_x, grid_y], axis=-1)[:, :, np.newaxis, :]
        anchor = np.asarray(anchors, dtype=np.float32).reshape(count, 2)
        out = np.empty_like(cells)
        out[..., 0:2] = (sigmoid[..., 0:2] * 2 - 0.5 + grid) * stride
        out[..., 2:4] = (sigmoid[..., 2:4] * 2) ** 2 * anchor
        out[..., 4] = sigmoid[..., 4]
        landmarks = cells[..., 5:15].reshape(size, size, count, 5, 2)
        out[..., 5:15] = (
            landmarks * anchor[:, np.newaxis, :] + grid[..., np.newaxis, :] * stride
        ).reshape(size, size, count, 10)
        out[..., 15] = sigmoid[..., 15]
        decoded.append(np.transpose(out, (2, 0, 1, 3)).reshape(-1, YOLO_FIELDS))
    return np.concatenate(decoded)


def compare_with_onnx(
    key: str, source: Source, onnx_path: Path, tflite_path: Path, samples: int
) -> dict[str, float]:
    session = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
    onnx_input = session.get_inputs()[0]
    interpreter = Interpreter(
        model_path=str(tflite_path),
        experimental_op_resolver_type=OpResolverType.BUILTIN_WITHOUT_DEFAULT_DELEGATES,
    )
    interpreter.allocate_tensors()
    tflite_input = interpreter.get_input_details()[0]
    tflite_output = interpreter.get_output_details()[0]
    rng = np.random.default_rng(2026)
    worst_abs = 0.0
    worst_cosine = 1.0
    for _ in range(samples):
        nhwc = rng.uniform(
            -1.0 if key == "face_embedding" else 0.0, 1.0, tflite_input["shape"]
        ).astype(np.float32)
        feed = nhwc if source.nhwc_input else np.transpose(nhwc, (0, 3, 1, 2))
        expected = session.run(None, {onnx_input.name: feed})[0].reshape(-1)
        interpreter.set_tensor(tflite_input["index"], nhwc)
        interpreter.invoke()
        got = interpreter.get_tensor(tflite_output["index"])
        if key == "face_detection":
            got = decode_raw_yolo(got)
        got = got.reshape(-1).astype(np.float64)
        expected = expected.astype(np.float64)
        worst_abs = max(
            worst_abs,
            float(np.abs(expected - got).max() / (np.abs(expected).max() + 1e-12)),
        )
        cosine = float(
            np.sum(expected * got)
            / np.sqrt(np.sum(expected * expected) * np.sum(got * got))
        )
        worst_cosine = min(worst_cosine, cosine)
    if worst_cosine < MIN_ONNX_COSINE:
        raise ValueError(
            f"{tflite_path.name} drifted from ONNX: minimum cosine {worst_cosine}"
        )
    return {"max_relative_abs_diff": worst_abs, "min_cosine": worst_cosine}


def describe(path: Path, graph: Graph) -> dict[str, object]:
    def io(indices) -> dict[str, list[int]]:
        return {
            graph.tensor(int(i)).name.decode(): graph.shape(int(i)) for i in indices
        }

    return {
        "path": str(path),
        "sha256": sha256(path),
        "bytes": path.stat().st_size,
        "operators": dict(
            sorted(Counter(graph.op_name(op) for op in graph.operators).items())
        ),
        "inputs": io(graph.subgraph.inputs),
        "outputs": io(graph.subgraph.outputs),
    }


def build(
    key: str, source: Source, source_dir: Path, output_dir: Path, samples: int
) -> dict[str, object]:
    onnx_path = source_dir / source.file_name
    actual = sha256(onnx_path)
    if actual != source.sha256:
        raise ValueError(
            f"Unexpected SHA-256 for {onnx_path}: {actual}; expected {source.sha256}"
        )
    with tempfile.TemporaryDirectory() as temp:
        working_copy = Path(temp) / onnx_path.name
        shutil.copyfile(onnx_path, working_copy)
        converted = convert(source, working_copy, Path(temp))
        graph = Graph(converted)
        rewrites = rewrite(key, graph, converted)
        if source.half_weights:
            rewrites["fp16_weights"] = fp16_weights(graph)
        strip_unused(graph)
        output = output_dir / source.output
        graph.write(output)
    graph = Graph(output)
    return {
        **describe(output, graph),
        "source_sha256": source.sha256,
        "rewrites": rewrites,
        "cpu_check": compare_with_onnx(key, source, onnx_path, output, samples),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-dir", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--samples", type=int, default=3)
    args = parser.parse_args()
    args.output_dir.mkdir(parents=True, exist_ok=True)
    manifest = {
        key: build(key, source, args.source_dir, args.output_dir, args.samples)
        for key, source in SOURCES.items()
    }
    (args.output_dir / "litert_model_manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n"
    )
    print(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    main()
