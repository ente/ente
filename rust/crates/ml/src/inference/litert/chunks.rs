use std::{
    collections::HashMap,
    fs::File,
    io::{self, Read, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
};

use ente_assets::download::sha256_file;
use flate2::read::GzDecoder;
use serde::Deserialize;
use tempfile::NamedTempFile;

use super::{
    CompiledModel, Execution, GPU_PROGRAM_CACHE_DIR, LITERT_SIGNATURE_INDEX, LiteRtError,
    LiteRtProvider, LiteRtRankedTensorType, LiteRtSession, MlError, MlResult, SessionBuildRequest,
    TensorBuffer, TensorSpec, compile, to_i32_dims,
};

pub(super) fn plan(path: &str) -> Option<&'static [u8]> {
    if !cfg!(any(target_os = "android", test)) {
        return None;
    }
    match Path::new(path).file_name()?.to_str()? {
        "yolov5s_face_640_640_rawhead.tflite" => {
            Some(include_bytes!("plans/face_detection.json.gz"))
        }
        "mobileclip_s2_image_static_fp16w.tflite" => {
            Some(include_bytes!("plans/clip_image.json.gz"))
        }
        _ => None,
    }
}

#[derive(Deserialize)]
struct Recipe {
    sha256: String,
    pieces: Vec<(Vec<u8>, u64, u64)>,
}

impl Recipe {
    fn materialize(&self, source: &mut File, directory: &Path) -> io::Result<PathBuf> {
        let path = directory.join(format!("{}.tflite", self.sha256));
        if sha256_file(&path).is_ok_and(|hash| hash == self.sha256) {
            return Ok(path);
        }
        let mut file = NamedTempFile::new_in(directory)?;
        for (header, offset, length) in &self.pieces {
            file.write_all(header)?;
            source.seek(SeekFrom::Start(*offset))?;
            if io::copy(&mut source.take(*length), &mut file)? != *length {
                return Err(io::Error::from(io::ErrorKind::UnexpectedEof));
            }
        }
        if sha256_file(file.path()).map_err(io::Error::other)? != self.sha256 {
            return Err(io::Error::other("LiteRT chunk checksum mismatch"));
        }
        file.persist(&path)?;
        Ok(path)
    }
}

#[derive(Debug)]
struct Stage {
    compiled: CompiledModel,
    inputs: Vec<usize>,
    output_count: usize,
}

#[derive(Debug, Default)]
pub(super) struct Chain {
    stages: Vec<Stage>,
    buffers: Vec<TensorBuffer>,
}

impl Chain {
    pub(super) fn run(
        &mut self,
        input: &TensorBuffer,
        output: &mut TensorBuffer,
    ) -> Result<(), LiteRtError> {
        let mut produced = 0;
        for stage in &mut self.stages {
            let (ready, free) = self.buffers.split_at_mut(produced);
            let inputs = if stage.inputs.is_empty() {
                vec![input]
            } else {
                stage.inputs.iter().map(|&index| &ready[index]).collect()
            };
            if stage.output_count == 0 {
                return stage
                    .compiled
                    .run_shared(LITERT_SIGNATURE_INDEX, &inputs, &mut [output]);
            }
            let mut outputs: Vec<_> = free[..stage.output_count].iter_mut().collect();
            stage
                .compiled
                .run_and_wait(LITERT_SIGNATURE_INDEX, &inputs, &mut outputs)?;
            produced += stage.output_count;
        }
        Err(LiteRtError::InvalidInput(
            "Missing final LiteRT chunk".into(),
        ))
    }
}

fn runtime(error: impl std::fmt::Display) -> MlError {
    MlError::Runtime(format!("LiteRT chunk setup failed: {error}"))
}

fn tensor_type(spec: &TensorSpec, layout: super::LiteRtLayout) -> MlResult<LiteRtRankedTensorType> {
    if spec.dims != layout.dims() || spec.dims.iter().any(|dim| *dim <= 0) {
        return Err(runtime("invalid chunk tensor dimensions"));
    }
    Ok(LiteRtRankedTensorType {
        element_type: spec.element_type.to_raw(),
        layout,
    })
}

pub(super) fn build(
    request: &SessionBuildRequest<'_, LiteRtProvider>,
    plan: &[u8],
) -> MlResult<LiteRtSession> {
    let directory = GPU_PROGRAM_CACHE_DIR
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .as_ref()
        .ok_or_else(|| runtime("missing cache directory"))?
        .join("chunks");
    std::fs::create_dir_all(&directory).map_err(runtime)?;
    let recipes: Vec<Recipe> = serde_json::from_reader(GzDecoder::new(plan)).map_err(runtime)?;
    let mut source = File::open(request.model_path).map_err(runtime)?;
    let mut chain = Chain::default();
    let mut producers = HashMap::new();
    let mut model_input = None;
    let mut model_output = None;
    for (index, recipe) in recipes.iter().enumerate() {
        let path = recipe
            .materialize(&mut source, &directory)
            .map_err(runtime)?;
        let part = SessionBuildRequest {
            model_path: path.to_str().ok_or_else(|| runtime("invalid cache path"))?,
            ..*request
        };
        let (compiled, inputs, outputs) = compile(&part).map_err(runtime)?;
        let first = index == 0;
        let last = index + 1 == recipes.len();
        if (first && inputs.len() != 1) || (last && outputs.len() != 1) {
            return Err(runtime("expected single input and output"));
        }

        let mut links = Vec::with_capacity(inputs.len());
        for (i, spec) in inputs.into_iter().enumerate() {
            let layout = compiled
                .input_tensor_layout(LITERT_SIGNATURE_INDEX, i)
                .map_err(runtime)?;
            let ty = tensor_type(&spec, layout)?;
            if first {
                let buffer = compiled
                    .create_input_buffer(LITERT_SIGNATURE_INDEX, i, &ty)
                    .map_err(runtime)?;
                model_input = Some((spec, buffer));
            } else {
                let slot = *producers
                    .get(&spec.name)
                    .ok_or_else(|| runtime(format!("missing producer for {}", spec.name)))?;
                compiled
                    .validate_input_buffer(LITERT_SIGNATURE_INDEX, i, &ty, &chain.buffers[slot])
                    .map_err(runtime)?;
                links.push(slot);
            }
        }

        let output_count = outputs.len();
        let layouts = compiled
            .output_tensor_layouts(LITERT_SIGNATURE_INDEX, output_count, false)
            .map_err(runtime)?;
        for (i, (spec, layout)) in outputs.into_iter().zip(layouts).enumerate() {
            let ty = tensor_type(&spec, layout)?;
            let buffer = compiled
                .create_output_buffer(LITERT_SIGNATURE_INDEX, i, &ty)
                .map_err(runtime)?;
            if last {
                model_output = Some((spec, buffer));
            } else {
                if producers.insert(spec.name, chain.buffers.len()).is_some() {
                    return Err(runtime("multiple producers for chunk tensor"));
                }
                chain.buffers.push(buffer);
            }
        }
        chain.stages.push(Stage {
            compiled,
            inputs: links,
            output_count: if last { 0 } else { output_count },
        });
    }

    let (input, input_buffer) = model_input.ok_or_else(|| runtime("no model input"))?;
    let (output, output_buffer) = model_output.ok_or_else(|| runtime("no model output"))?;
    log::info!(
        "built LiteRT GPU chain for {} with {} chunks",
        request.model_path,
        chain.stages.len()
    );
    Ok(LiteRtSession {
        execution: Execution::Chunks(chain),
        active_input_dims: Some(vec![to_i32_dims(&input.dims)?]),
        output_dims: vec![output.dims.clone()],
        inputs: vec![input],
        outputs: vec![output],
        input_buffers: vec![input_buffer],
        output_buffers: vec![output_buffer],
    })
}

#[cfg(test)]
mod tests {
    use std::{
        fs,
        io::{Seek, Write},
    };

    use ente_assets::download::sha256_file;
    use flate2::read::GzDecoder;
    use tempfile::tempdir;

    use super::{Recipe, plan};

    #[test]
    fn only_profiled_catalog_models_have_plans() {
        let catalog: serde_json::Value = serde_json::from_str(include_str!(
            "../../../../../../infra/ml/test/ml_indexing/assets.json"
        ))
        .unwrap();
        for (name, model) in catalog["models"].as_object().unwrap() {
            let filename = model["file_name"].as_str().unwrap();
            let count = match name.as_str() {
                "face_detection_litert" => 16,
                "clip_image_litert" => 8,
                _ => {
                    assert!(plan(filename).is_none());
                    continue;
                }
            };
            let recipes: Vec<Recipe> =
                serde_json::from_reader(GzDecoder::new(plan(filename).unwrap())).unwrap();
            assert_eq!(recipes.len(), count);
            for recipe in recipes {
                assert_eq!(recipe.sha256.len(), 64);
                assert!(recipe.sha256.bytes().all(|b| b.is_ascii_hexdigit()));
                for (_, offset, length) in recipe.pieces {
                    assert!(offset + length <= model["size"].as_u64().unwrap());
                }
            }
        }
    }

    #[test]
    fn cache_rebuilds_corrupt_chunks_and_rejects_invalid_sources() {
        let directory = tempdir().unwrap();
        let root = directory.path();
        let expected = root.join("expected");
        fs::write(&expected, b"hello world!").unwrap();
        let mut source = tempfile::tempfile().unwrap();
        source.write_all(b"----world").unwrap();
        let mut recipe = Recipe {
            sha256: sha256_file(&expected).unwrap(),
            pieces: vec![(b"hello ".to_vec(), 4, 5), (b"!".to_vec(), 0, 0)],
        };
        let path = recipe.materialize(&mut source, root).unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"hello world!");
        source.set_len(0).unwrap();
        assert_eq!(recipe.materialize(&mut source, root).unwrap(), path);
        fs::write(&path, b"bad cache").unwrap();
        assert!(recipe.materialize(&mut source, root).is_err());
        source.rewind().unwrap();
        source.write_all(b"----world").unwrap();
        recipe.pieces[0].1 = 0;
        assert!(recipe.materialize(&mut source, root).is_err());
        source.rewind().unwrap();
        recipe.pieces[0].1 = 4;
        recipe.materialize(&mut source, root).unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"hello world!");
    }
}
