use llama_cpp_2::context::LlamaContext;
use llama_cpp_2::token::LlamaToken;

#[derive(Default)]
pub(super) struct PromptCache {
    tokens: Vec<LlamaToken>,
}

impl PromptCache {
    pub(super) fn tokens(&self) -> &[LlamaToken] {
        &self.tokens
    }

    pub(super) fn clear(&mut self) {
        self.tokens.clear();
    }

    pub(super) fn extend(&mut self, tokens: &[LlamaToken]) {
        self.tokens.extend_from_slice(tokens);
    }

    pub(super) fn push(&mut self, token: LlamaToken) {
        self.tokens.push(token);
    }

    pub(super) fn prepare(&mut self, kv: &mut impl KvStore, prompt: &[LlamaToken]) -> usize {
        let mut keep = reusable_prefix_len(&self.tokens, prompt, kv.can_rewind());
        if keep > 0 && keep < self.tokens.len() && !kv.remove_from(keep) {
            keep = 0;
        }
        if keep == 0 {
            kv.clear();
        }
        self.tokens.truncate(keep);
        keep
    }
}

pub(super) trait KvStore {
    fn can_rewind(&self) -> bool;
    fn remove_from(&mut self, pos: usize) -> bool;
    fn clear(&mut self);
}

impl KvStore for LlamaContext<'_> {
    fn can_rewind(&self) -> bool {
        !self.model.is_recurrent() && !self.model.is_hybrid() && self.kv_cache_seq_pos_min(0) == 0
    }

    fn remove_from(&mut self, pos: usize) -> bool {
        self.clear_kv_cache_seq(Some(0), Some(pos as u32), None) == Ok(true)
    }

    fn clear(&mut self) {
        self.clear_kv_cache();
    }
}

fn reusable_prefix_len(cached: &[LlamaToken], prompt: &[LlamaToken], can_rewind: bool) -> usize {
    let keep = cached
        .iter()
        .zip(prompt)
        .take_while(|(cached, prompt)| cached == prompt)
        .count()
        .min(prompt.len().saturating_sub(1));
    if !can_rewind && keep < cached.len() {
        0
    } else {
        keep
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tokens(ids: &[i32]) -> Vec<LlamaToken> {
        ids.iter().copied().map(LlamaToken).collect()
    }

    #[test]
    #[ignore = "requires ENSU_TEST_SWA_MODEL"]
    fn restored_sliding_window_cache_only_reuses_retained_history() {
        use crate::llm::execution::{ExecutionContext, ExecutionState};
        use crate::llm::generate::token_batch;
        use crate::llm::{ExecutionControl, ExecutionParams, Model, ModelLoadParams, backend};
        use llama_cpp_2::context::{params::LlamaContextParams, session::LlamaStateSeqFlags};
        use std::num::NonZeroU32;
        use std::sync::{Arc, atomic::AtomicBool};

        let model = Model::load(ModelLoadParams {
            model_path: std::env::var("ENSU_TEST_SWA_MODEL").unwrap(),
            n_gpu_layers: Some(0),
            use_mmap: None,
            use_mlock: None,
        })
        .unwrap();
        assert!(!model.model().is_hybrid() && !model.model().is_recurrent());
        let params = LlamaContextParams::default()
            .with_n_ctx(NonZeroU32::new(2048))
            .with_n_threads(4)
            .with_n_threads_batch(4)
            .with_n_batch(512)
            .with_n_ubatch(512)
            .with_op_offload(false)
            .with_offload_kqv(false);
        let mut context = model
            .model()
            .new_context(backend().unwrap(), params.clone())
            .unwrap();
        let phrase = model.model().vocab().tokenize(
            b"The quick brown fox jumped over the lazy dog. ",
            true,
            true,
        );
        let mut cached: Vec<_> = phrase.into_iter().cycle().take(1024).collect();
        for (offset, chunk) in cached.chunks(512).enumerate() {
            let mut batch = token_batch(
                chunk,
                (offset * 512) as i32,
                true,
                "Failed to add test token",
            )
            .unwrap();
            context.decode(&mut batch).unwrap();
        }
        let snapshot = context
            .state_seq_get(0, LlamaStateSeqFlags::empty())
            .unwrap();
        let mut restored = model
            .model()
            .new_context(backend().unwrap(), params.clone())
            .unwrap();
        for (prefix, expected) in [(100, 0), (1024, 1024)] {
            restored.state_seq_set(&snapshot, 0).unwrap();
            assert!(restored.kv_cache_seq_pos_min(0) > 0);
            let mut prompt = cached[..prefix].to_vec();
            prompt.push(LlamaToken(cached[prefix % cached.len()].0 + 1));
            let mut reused = PromptCache {
                tokens: cached.clone(),
            };
            assert_eq!(reused.prepare(&mut restored, &prompt), expected);
            assert_eq!(reused.tokens().len(), expected);
            if expected == 0 {
                assert_eq!(restored.kv_cache_seq_pos_max(0), -1);
            }
        }

        let full = context
            .state_seq_get(-1, LlamaStateSeqFlags::empty())
            .unwrap();
        restored.state_seq_set(&full, 0).unwrap();
        let mut switching = ExecutionContext::new(restored, params, false);
        let control = Arc::new(ExecutionControl::new(|| u64::MAX));
        control
            .set_params(ExecutionParams {
                allow_gpu: false,
                n_threads: 4,
                n_threads_generation: 4,
                batch_size: 256,
            })
            .unwrap();
        switching.control = Some(control);
        let cancelled = AtomicBool::new(false);
        switching
            .run(
                false,
                ExecutionState::Replay {
                    tokens: &cached,
                    multimodal: None,
                    cancelled: &cancelled,
                },
                |_, _, _| Ok(()),
            )
            .unwrap();
        assert_eq!(switching.get().unwrap().kv_cache_seq_pos_min(0), 0);
        let start = cached.len();
        for position in start..start + 8 {
            let token = cached[position % start];
            let mut batch =
                token_batch(&[token], position as i32, true, "Failed to add test token").unwrap();
            context.decode(&mut batch).unwrap();
            switching
                .run(
                    false,
                    ExecutionState::Replay {
                        tokens: &cached,
                        multimodal: None,
                        cancelled: &cancelled,
                    },
                    |ctx, _, _| {
                        ctx.decode(&mut batch).unwrap();
                        Ok(())
                    },
                )
                .unwrap();
            assert!(
                context
                    .get_logits()
                    .iter()
                    .zip(switching.get().unwrap().get_logits())
                    .all(|(a, b)| (a - b).abs() < 1e-5)
            );
            cached.push(token);
        }
    }

    #[test]
    fn reuses_only_supported_prompt_prefixes() {
        for (cached, prompt, rewind, append_only) in [
            (vec![], vec![1], 0, 0),
            (vec![1, 2], vec![], 0, 0),
            (vec![1], vec![1], 0, 0),
            (vec![1, 2], vec![1], 0, 0),
            (vec![1, 2], vec![1, 2], 1, 0),
            (vec![1, 2, 3], vec![1, 2], 1, 0),
            (vec![1, 2, 3], vec![1, 2, 4, 5], 2, 0),
            (vec![1, 2], vec![1, 3, 4], 1, 0),
            (vec![1, 2], vec![1, 2, 3], 2, 2),
            (vec![1, 2], vec![9, 2, 3], 0, 0),
        ] {
            for (can_rewind, expected) in [(true, rewind), (false, append_only)] {
                assert_eq!(
                    reusable_prefix_len(&tokens(&cached), &tokens(&prompt), can_rewind),
                    expected,
                    "cached={cached:?}, prompt={prompt:?}, can_rewind={can_rewind}"
                );
            }
        }
    }
}
