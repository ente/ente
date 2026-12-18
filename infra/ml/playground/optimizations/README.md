# Mobile ML model optimizations

This directory records the production transformations applied to Ente's mobile
ML models. The generated CDN artifacts are written under `models/`; ONNX files
are intentionally gitignored, while `model_manifest.json` records the
reproducible output metadata.

## OCR models

Generate one shared PP-OCRv5 detector, classifier, and recognizer for CoreML and
native WebGPU with:

```sh
uv run --no-project --with numpy==2.5.3 --with onnx==1.22.0 python \
  infra/ml/playground/optimizations/optimize_ocr_models.py \
  --source-dir infra/ml/playground/.cache/ocr-sources \
  --output-dir infra/ml/playground/optimizations/models/ocr
```

The script produces three shared FP32 models (23.17 MB total) with fixed inputs:

- Detection: a 960×960 canvas with five fixed computation paths. Masks preserve
  the original image boundaries and pooling when selecting a smaller path.
- Classification: six 48×192 crops; Rust pads incomplete batches.
- Recognition: a 48×7168 canvas with 2048- and 7168-wide paths. Rust packs lines;
  masks isolate their convolutions, pooling, and attention. Aligned matrix
  operations return winning token indices and probabilities for Rust CTC decoding.

Affine folding and equivalent activation rewrites improve GPU support. Shared
weights keep the fixed paths compact. These models require the matching Rust
input adapter; they cannot replace the original models independently.

Missing sources are downloaded from `https://models.ente.com/PP-OCRv5`. Source and
output hashes are verified. Upload only `det_fixed_v1.onnx`, `cls_fixed_v1.onnx`,
and `rec_fixed_v1.onnx`; the dictionary is unchanged. Unused legacy constants are
retained for byte-for-byte CDN reproducibility. The generated
`ocr_model_manifest.json` records the input shapes, hashes, and sizes.

## Rebuilding the models

Run from the repository root:

```sh
uv run --project infra/ml/playground --no-sync python \
  infra/ml/playground/optimizations/optimize_models.py \
  --source-dir infra/ml/test/.cache/local_model_mirror \
  --output-dir infra/ml/playground/optimizations/models
```

The script performs only the transformations selected for production:

- YOLO: fix the batch dimension at 1 and use ONNX Runtime's basic optimizer to
  constant-fold the resulting shape graph.
- MobileFaceNet: fix the batch dimension at 1 and express each of its 33 trained
  PReLU activations exactly as `Relu(x) - alpha * Relu(x * -1)`. This avoids a
  WebGPU-only runtime kernel while using operators supported by both CoreML
  MLProgram and WebGPU, so the generated artifact can be shared by Android and
  iOS. The script also makes two implicit zero-padding attributes explicit and
  removes the final L2 normalization that the Rust caller already performs.
- MobileCLIP: convert the graph to ONNX opset 20 and replace 54 expanded exact
  GELU expressions with `Gelu(approximate="none")`. This keeps FP32/exact GELU
  semantics while exposing the fused operator to CoreML and WebGPU.

The script verifies the source-model hashes and emits the three ONNX files plus
`model_manifest.json`, which records their output hashes, shapes, sizes, node
counts, and operator inventories.

## LiteRT models

Android runs face detection, face embedding, and CLIP image embedding on the GPU
with LiteRT. The LiteRT models are converted from the three ONNX files above, so
build those first and then run:

```sh
uv run --no-project --python 3.12 \
  --with onnx2tf==2.6.9 --with tensorflow==2.21.0 --with tf-keras==2.21.0 \
  --with onnx==1.20.1 --with onnx-graphsurgeon==0.5.8 --with onnxruntime==1.26.0 \
  --with ai-edge-litert==2.1.2 --with numpy==2.2.6 --with onnxsim==0.6.5 \
  --with sng4onnx==2.0.1 --with sne4onnx==2.0.1 --with psutil==5.9.5 python \
  infra/ml/playground/optimizations/optimize_litert_models.py \
  --source-dir infra/ml/playground/optimizations/models \
  --output-dir infra/ml/playground/optimizations/models
```

All three models take NHWC input. The script then rewrites each converted graph:

- YOLO: ends at the three detection convolutions; Rust decodes the raw head in
  FP32 with the anchors and strides of the ONNX graph. The SPP block chains its
  5×5 pools to cover the 9×9 and 13×13 windows. Weights and GPU precision stay
  FP32: FP16 moves box corners enough to change face IDs.
- MobileFaceNet: native `PRELU` for its 33 activations, FP16 weights.
- MobileCLIP: static shapes, folded reshapes, rank-4 attention, FP16 weights.

FP16 weights cover only the weight operands of convolutions, fully connected
layers, and constant batched matrix multiplications; biases stay FP32. Each
model is compared with ONNX Runtime on the CPU before it is written, and
`litert_model_manifest.json` records the hashes, sizes, operators, rewrites, and
those comparisons. The script reproduces the published models byte for byte.

### Android GPU chunks

The detector runs in 16 stages and the image encoder in 8. Both use
synchronous LiteRT calls with passive GPU waits. After each intermediate
stage completes, the worker sleeps for 1 ms to give the UI time to render.
That means 15 pauses for the detector and 7 for the image encoder, even
when idle. MobileFaceNet runs in one pass. If a stage fails to compile,
the CPU can still run the original model. If the downloaded file fails
the size or SHA-256 check, loading stops before CPU fallback. The next
request checks the file again, so a replacement at the same path can load.

Regenerate the plans from the three pinned LiteRT models when a graph changes.

```sh
uv run --no-project --python 3.12 --with ai-edge-litert==2.4.1 \
  --with flatbuffers==26.12.11 --with numpy==2.5.5 python \
  infra/ml/playground/optimizations/litert_chunks.py \
  --models infra/ml/playground/optimizations/models \
  --output-dir rust/crates/ml/src/inference/litert/plans
```

The generator groups elementwise operations with their producers and puts
weight dequantization next to its consumer. It balances estimated work while
minimizing the intermediate tensors carried across boundaries. It checks
a seeded input for exact CPU output equality against the complete graph.

Each compressed plan contains the stage FlatBuffer headers, offsets to
weights in the original model, and SHA-256 digests for verification and
GPU program cache keys. Android maps the verified model file once and
shares its weight pages across all stages. Only the headers use separate
memory. The ordinary GPU admission checks run on the complete chain using
the original model's golden data.

The loader writes no stage models to disk. LiteRT caches compiled GPU
programs separately. On upgrade, Photos removes the old stage files and
the obsolete whole-model GPU programs for the detector and image encoder.
