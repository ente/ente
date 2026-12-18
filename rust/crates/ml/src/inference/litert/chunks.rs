use std::{
    collections::HashMap,
    fmt::Write as _,
    fs::File,
    io,
    os::fd::AsRawFd,
    path::Path,
    ptr::{self, NonNull},
    sync::Arc,
};

use flate2::read::GzDecoder;
use serde::Deserialize;

use super::{
    CompiledModel, Execution, LITERT_SIGNATURE_INDEX, LiteRtError, LiteRtProvider,
    LiteRtRankedTensorType, LiteRtSession, MlError, MlResult, Model, SessionBuildRequest,
    TensorBuffer, TensorSpec, compile, shared_environment, to_i32_dims,
};

pub(super) fn plan(path: &str) -> Option<&'static [u8]> {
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
struct Plan {
    model_sha256: String,
    model_size: usize,
    stages: Vec<Recipe>,
}

#[derive(Deserialize)]
struct Recipe {
    sha256: String,
    header: Vec<u8>,
    weight_offsets: Vec<usize>,
}

impl Recipe {
    fn relocate_weights(&mut self, model_offset: usize, model_size: usize) -> MlResult<()> {
        for &position in &self.weight_offsets {
            let field = self
                .header
                .get_mut(position..)
                .and_then(|bytes| bytes.first_chunk_mut::<8>())
                .ok_or_else(|| runtime("invalid weight field position"))?;
            let offset = u64::from_le_bytes(*field);
            if offset <= 1 || offset >= model_size as u64 {
                return Err(runtime("invalid weight offset"));
            }
            *field = (offset + model_offset as u64).to_le_bytes();
        }
        Ok(())
    }
}

pub(super) struct MappedModel {
    addr: NonNull<u8>,
    len: usize,
}

#[expect(unsafe_code, reason = "The mapping is read-only after construction")]
unsafe impl Send for MappedModel {}

#[expect(unsafe_code, reason = "The mapping is read-only after construction")]
unsafe impl Sync for MappedModel {}

impl Drop for MappedModel {
    #[expect(
        unsafe_code,
        reason = "Releases the complete mapping reserved during construction"
    )]
    fn drop(&mut self) {
        unsafe { libc::munmap(self.addr.as_ptr().cast(), self.len) };
    }
}

impl MappedModel {
    #[expect(
        unsafe_code,
        reason = "Overlays the validated read-only file within a dedicated mapping after its stage headers"
    )]
    fn new(source: &File, model_path: &str, plan: &mut Plan) -> MlResult<(Self, Vec<usize>)> {
        if plan.model_size == 0 {
            return Err(runtime("invalid original model size in chunk plan"));
        }
        if source.metadata().map_err(runtime)?.len() != plan.model_size as u64 {
            return Err(MlError::CorruptModel(model_path.to_owned()));
        }
        let mut headers_end = 0usize;
        let mut offsets = Vec::with_capacity(plan.stages.len());
        for stage in &plan.stages {
            offsets.push(headers_end);
            headers_end = headers_end
                .checked_add(stage.header.len())
                .and_then(|end| end.checked_next_multiple_of(8))
                .ok_or_else(|| runtime("stage headers are too large"))?;
        }
        let page_size = usize::try_from(unsafe { libc::sysconf(libc::_SC_PAGESIZE) })
            .ok()
            .filter(|size| size.is_power_of_two())
            .ok_or_else(|| runtime("invalid system page size"))?;
        let source_start = headers_end
            .max(1)
            .checked_next_multiple_of(page_size)
            .ok_or_else(|| runtime("stage headers are too large"))?;
        let len = source_start
            .checked_add(plan.model_size)
            .filter(|&len| len <= isize::MAX as usize)
            .ok_or_else(|| runtime("model mapping is too large"))?;
        let addr = unsafe {
            libc::mmap(
                ptr::null_mut(),
                len,
                libc::PROT_READ | libc::PROT_WRITE,
                libc::MAP_PRIVATE | libc::MAP_ANONYMOUS,
                -1,
                0,
            )
        };
        if addr == libc::MAP_FAILED {
            return Err(runtime(io::Error::last_os_error()));
        }
        let Some(non_null_addr) = NonNull::new(addr.cast()) else {
            unsafe { libc::munmap(addr, len) };
            return Err(runtime("invalid model mapping address"));
        };
        let mapping = Self {
            addr: non_null_addr,
            len,
        };
        let source_addr = unsafe {
            libc::mmap(
                mapping.addr.as_ptr().add(source_start).cast(),
                plan.model_size,
                libc::PROT_READ,
                libc::MAP_PRIVATE | libc::MAP_FIXED,
                source.as_raw_fd(),
                0,
            )
        };
        if source_addr == libc::MAP_FAILED {
            return Err(runtime(io::Error::last_os_error()));
        }
        let bytes =
            unsafe { std::slice::from_raw_parts(source_addr.cast::<u8>(), plan.model_size) };
        if sha256(bytes) != plan.model_sha256 {
            return Err(MlError::CorruptModel(model_path.to_owned()));
        }
        for (stage, &start) in plan.stages.iter_mut().zip(&offsets) {
            stage.relocate_weights(source_start - start, plan.model_size)?;
            unsafe {
                ptr::copy_nonoverlapping(
                    stage.header.as_ptr(),
                    mapping.addr.as_ptr().add(start),
                    stage.header.len(),
                );
            }
        }
        if unsafe { libc::mprotect(addr, source_start, libc::PROT_READ) } != 0 {
            return Err(runtime(io::Error::last_os_error()));
        }
        Ok((mapping, offsets))
    }

    #[expect(
        unsafe_code,
        reason = "Returns a pointer within the shared model mapping"
    )]
    pub(super) fn stage_buffer(&self, start: usize) -> (*const std::ffi::c_void, usize) {
        assert!(start < self.len);
        (
            unsafe { self.addr.as_ptr().add(start).cast() },
            self.len - start,
        )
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
                .run_shared(LITERT_SIGNATURE_INDEX, &inputs, &mut outputs)?;
            produced += stage.output_count;
            std::thread::sleep(std::time::Duration::from_millis(1));
        }
        Err(LiteRtError::InvalidInput(
            "Missing final LiteRT chunk".into(),
        ))
    }
}

fn runtime(error: impl std::fmt::Display) -> MlError {
    MlError::Runtime(format!("LiteRT chunk setup failed: {error}"))
}

fn sha256(bytes: &[u8]) -> String {
    let mut hex = String::with_capacity(64);
    for byte in ente_core::crypto::hash::sha256(bytes) {
        let _ = write!(hex, "{byte:02x}");
    }
    hex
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
    let mut plan: Plan = serde_json::from_reader(GzDecoder::new(plan)).map_err(runtime)?;
    let source = File::open(request.model_path).map_err(runtime)?;
    let (mapping, offsets) = MappedModel::new(&source, request.model_path, &mut plan)?;
    let mapping = Arc::new(mapping);
    let env = shared_environment().map_err(runtime)?;
    let mut chain = Chain::default();
    let mut producers = HashMap::new();
    let mut model_input = None;
    let mut model_output = None;
    for (index, (recipe, offset)) in plan.stages.iter().zip(offsets).enumerate() {
        let first = index == 0;
        let last = index + 1 == plan.stages.len();
        let model =
            Model::from_buffer(Arc::clone(&env), Arc::clone(&mapping), offset).map_err(runtime)?;
        let (compiled, inputs, outputs) =
            compile(request, model, Some(&recipe.sha256)).map_err(runtime)?;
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
    use flate2::read::GzDecoder;
    use std::{fs::File, io::Write};

    use super::{MappedModel, MlError, Plan, Recipe, plan, sha256};

    #[test]
    fn mismatched_chunk_source_is_corrupt() {
        let contents = b"original weights";
        let mut source = tempfile::NamedTempFile::new().unwrap();
        source.write_all(contents).unwrap();
        let file = File::open(source.path()).unwrap();
        let model_path = source.path().to_str().unwrap();
        let mut plan = Plan {
            model_sha256: sha256(b"modified weights"),
            model_size: contents.len() + 1,
            stages: Vec::new(),
        };
        assert!(matches!(
            MappedModel::new(&file, model_path, &mut plan),
            Err(MlError::CorruptModel(path)) if path == model_path
        ));
        plan.model_size = contents.len();
        assert!(matches!(
            MappedModel::new(&file, model_path, &mut plan),
            Err(MlError::CorruptModel(path)) if path == model_path
        ));
    }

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
            let mut plan: Plan =
                serde_json::from_reader(GzDecoder::new(plan(filename).unwrap())).unwrap();
            assert_eq!(plan.model_sha256, model["sha256"].as_str().unwrap());
            assert_eq!(plan.model_size, model["size"].as_u64().unwrap() as usize);
            assert_eq!(plan.stages.len(), count);
            for recipe in &mut plan.stages {
                assert_eq!(recipe.sha256.len(), 64);
                assert!(recipe.sha256.bytes().all(|b| b.is_ascii_hexdigit()));
                assert_eq!(&recipe.header[4..8], b"TFL3");
                recipe.relocate_weights(65536, plan.model_size).unwrap();
            }
        }
    }

    #[test]
    #[expect(
        unsafe_code,
        reason = "Checks that both stage offsets point to the same mapped weights"
    )]
    fn stages_share_one_original_weight_mapping() {
        let contents = b"----weights";
        let mut source = tempfile::NamedTempFile::new().unwrap();
        source.write_all(contents).unwrap();
        let file = File::open(source.path()).unwrap();
        let stages = (0..2)
            .map(|_| Recipe {
                sha256: String::new(),
                header: 4u64.to_le_bytes().to_vec(),
                weight_offsets: vec![0],
            })
            .collect();
        let mut plan = Plan {
            model_sha256: String::new(),
            model_size: contents.len(),
            stages,
        };
        let model_path = source.path().to_str().unwrap();
        plan.model_sha256 = sha256(contents);
        let (mapping, offsets) = MappedModel::new(&file, model_path, &mut plan).unwrap();
        drop(file);
        drop(source);
        let addresses = offsets
            .into_iter()
            .map(|start| {
                let (ptr, _) = mapping.stage_buffer(start);
                let ptr = ptr.cast::<u8>();
                let offset = unsafe { ptr.cast::<u64>().read() };
                unsafe { ptr.add(u64::from_le(offset) as usize) }
            })
            .collect::<Vec<_>>();
        assert_eq!(addresses[0], addresses[1]);
        assert_eq!(
            unsafe { std::slice::from_raw_parts(addresses[0], 7) },
            b"weights"
        );
    }
}
