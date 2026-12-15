from __future__ import annotations

import argparse
import copy
import gzip
import hashlib
import itertools
import json
from pathlib import Path

import flatbuffers
import numpy as np
from ai_edge_litert import schema_py_generated as schema
from ai_edge_litert.interpreter import Interpreter, OpResolverType

OPS = schema.BuiltinOperator
PARTS = {"face_detection": 16, "clip_image": 8}
POINTWISE = {OPS.LOGISTIC, OPS.MUL, OPS.ADD, OPS.GELU}


def partition(model, count):
    graph = model.subgraphs[0]
    operators = graph.operators
    producers = {t: i for i, op in enumerate(operators) for t in op.outputs}
    consumers = [[] for _ in graph.tensors]
    for i, op in enumerate(operators):
        for t in op.inputs:
            if t >= 0:
                consumers[t].append(i)

    def kind(i):
        code = model.operatorCodes[operators[i].opcodeIndex]
        return max(code.builtinCode, code.deprecatedBuiltinCode)

    ordered = []
    emitted = set()

    def emit(i):
        if i in emitted:
            return
        for t in operators[i].inputs:
            if t in producers and kind(producers[t]) == OPS.DEQUANTIZE:
                emit(producers[t])
        emitted.add(i)
        ordered.append(i)
        for t in operators[i].outputs:
            for j in consumers[t]:
                if kind(j) in POINTWISE and all(
                    x not in producers or producers[x] in emitted
                    for x in operators[j].inputs
                ):
                    emit(j)

    for i in range(len(operators)):
        if kind(i) != OPS.DEQUANTIZE:
            emit(i)
    if len(ordered) != len(operators):
        raise ValueError("Unscheduled operators")

    def elements(t):
        return int(np.prod(graph.tensors[t].shape))

    def cost(i):
        op = operators[i]
        macs = elements(op.outputs[0])
        if kind(i) in {OPS.CONV_2D, OPS.DEPTHWISE_CONV_2D}:
            shape = graph.tensors[op.inputs[1]].shape
            macs *= int(np.prod(shape[1:3]))
            if kind(i) == OPS.CONV_2D:
                macs *= int(shape[3])
        elif kind(i) == OPS.BATCH_MATMUL:
            macs *= int(graph.tensors[op.inputs[0]].shape[-1])
        return macs + 4_000_000

    work = np.cumsum([cost(i) for i in ordered], dtype=np.float64)
    work /= work[-1]
    remaining = set(graph.outputs)
    boundaries = {}
    for end in range(len(ordered) - 1, 0, -1):
        op = operators[ordered[end]]
        remaining.difference_update(op.outputs)
        remaining.update(t for t in op.inputs if t in producers)
        if not any(
            kind(producers[t]) == OPS.DEQUANTIZE
            or all(kind(j) in POINTWISE for j in consumers[t])
            for t in remaining
        ):
            boundaries[end] = sum(map(elements, remaining))

    cuts = [0]
    for part in range(1, count):

        def rank(end, part=part):
            delta = abs(work[end - 1] - part / count)
            return max(0.0, delta - 0.015), boundaries[end], delta

        cuts.append(min((end for end in boundaries if end > cuts[-1]), key=rank))
    cuts.append(len(ordered))
    print("Operator boundaries", cuts)
    for start, end in itertools.pairwise(cuts):
        indices = ordered[start:end]
        inputs = {t for i in indices for t in operators[i].inputs if t >= 0}
        outputs = {t for i in indices for t in operators[i].outputs}
        incoming = sorted((inputs - outputs) & (producers.keys() | set(graph.inputs)))
        outgoing = sorted(
            t
            for t in outputs
            if t in graph.outputs or any(j not in indices for j in consumers[t])
        )
        yield indices, sorted(inputs | outputs), incoming, outgoing


def pack(model, indices, tensors, inputs, outputs):
    original = model.subgraphs[0]
    part = schema.ModelT()
    part.version = model.version
    part.operatorCodes = model.operatorCodes
    part.buffers = [schema.BufferT()]
    graph = schema.SubGraphT()
    part.subgraphs = [graph]
    mapping = {t: i for i, t in enumerate(tensors)}
    mapping[-1] = -1
    graph.inputs = list(map(mapping.get, inputs))
    graph.outputs = list(map(mapping.get, outputs))
    graph.tensors = []
    source_buffers = []
    for t in tensors:
        tensor = copy.copy(original.tensors[t])
        tensor.name = f"t{t}".encode()
        source_buffers.append(tensor.buffer)
        part.buffers.append(model.buffers[tensor.buffer])
        tensor.buffer = len(part.buffers) - 1
        graph.tensors.append(tensor)
    graph.operators = []
    for i in indices:
        op = copy.copy(original.operators[i])
        if op.intermediates is not None and len(op.intermediates):
            raise ValueError("Unexpected operator intermediates")
        op.inputs = list(map(mapping.get, op.inputs))
        op.outputs = list(map(mapping.get, op.outputs))
        graph.operators.append(op)
    builder = flatbuffers.Builder(1024)
    builder.Finish(part.Pack(builder), file_identifier=b"TFL3")
    return builder.Output(), source_buffers


def recipe(source, packed, source_buffers):
    original = schema.Model.GetRootAs(source, 0)
    part = schema.Model.GetRootAs(packed, 0)
    spans = []
    for i, index in enumerate(source_buffers, start=1):
        buf = part.Buffers(i)
        if buf.DataLength():
            spans.append(
                (
                    buf._tab.Vector(buf._tab.Offset(4)),
                    original.Buffers(index)._tab.Vector(
                        original.Buffers(index)._tab.Offset(4)
                    ),
                    buf.DataLength(),
                )
            )
    pieces = []
    pos = 0
    for dest, offset, length in sorted(spans):
        if source[offset : offset + length] != packed[dest : dest + length]:
            raise ValueError("Weight mismatch")
        pieces.append([list(packed[pos:dest]), offset, length])
        pos = dest + length
    pieces.append([list(packed[pos:]), 0, 0])
    return {"sha256": hashlib.sha256(packed).hexdigest(), "pieces": pieces}


def invoke(data, inputs):
    interpreter = Interpreter(
        model_content=bytes(data),
        num_threads=1,
        experimental_op_resolver_type=OpResolverType.BUILTIN_WITHOUT_DEFAULT_DELEGATES,
    )
    interpreter.allocate_tensors()
    for spec, value in zip(interpreter.get_input_details(), inputs, strict=True):
        interpreter.set_tensor(spec["index"], value)
    interpreter.invoke()
    return [
        interpreter.get_tensor(spec["index"])
        for spec in interpreter.get_output_details()
    ]


def generate(path, digest, count):
    source = path.read_bytes()
    if hashlib.sha256(source).hexdigest() != digest:
        raise ValueError(f"Unexpected model hash for {path}")
    model = schema.ModelT.InitFromObj(schema.Model.GetRootAs(source, 0))
    (graph,) = model.subgraphs
    (input_id,) = graph.inputs
    (output_id,) = graph.outputs
    x = np.random.default_rng(42).random(
        graph.tensors[input_id].shape, dtype=np.float32
    )
    (expected,) = invoke(source, [x])
    values = {input_id: x}
    plans = []
    for indices, tensors, inputs, outputs in partition(model, count):
        packed, buffers = pack(model, indices, tensors, inputs, outputs)
        plans.append(recipe(source, packed, buffers))
        result = invoke(packed, [values[t] for t in inputs])
        values.update(zip(outputs, result, strict=True))
    np.testing.assert_array_equal(values[output_id], expected)
    return gzip.compress(json.dumps(plans, separators=(",", ":")).encode(), mtime=0)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--models", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    args = parser.parse_args()
    manifest = json.loads(
        (Path(__file__).parent / "models/litert_model_manifest.json").read_text()
    )
    args.output_dir.mkdir(exist_ok=True, parents=True)
    for name, count in PARTS.items():
        info = manifest[name]
        path = args.models / Path(info["path"]).name
        data = generate(path, info["sha256"], count)
        (args.output_dir / f"{name}.json.gz").write_bytes(data)
        print(f"{path.name} {len(data)} bytes")


if __name__ == "__main__":
    main()
