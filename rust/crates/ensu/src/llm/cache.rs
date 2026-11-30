use llama_cpp_2::context::LlamaContext;
use llama_cpp_2::context::session::{LlamaStateSeqFlags, SeqState};
use llama_cpp_2::token::LlamaToken;

use super::memory::{can_hold_checkpoint, has_required_work_reserve};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Mark {
    TurnStart,
    TurnEnd,
    Divergence,
}

struct Checkpoint<S> {
    mark: Mark,
    pos: usize,
    prefix: [u8; 32],
    bytes: usize,
    state: S,
}

pub(super) struct PromptCache<S = SeqState> {
    tokens: Vec<LlamaToken>,
    epoch: u64,
    checkpoints: Vec<Checkpoint<S>>,
    pending_divergence: Option<usize>,
}

impl<S> Default for PromptCache<S> {
    fn default() -> Self {
        Self {
            tokens: Vec::new(),
            epoch: 0,
            checkpoints: Vec::new(),
            pending_divergence: None,
        }
    }
}

impl<S> PromptCache<S> {
    pub(super) fn tokens(&self) -> &[LlamaToken] {
        &self.tokens
    }

    pub(super) fn clear(&mut self) {
        self.tokens.clear();
        self.checkpoints.clear();
        self.pending_divergence = None;
    }

    pub(super) fn truncate(&mut self, keep: usize) {
        self.tokens.truncate(keep);
        self.checkpoints.retain(|saved| saved.pos <= keep);
    }

    pub(super) fn extend(&mut self, tokens: &[LlamaToken]) {
        self.tokens.extend_from_slice(tokens);
    }

    pub(super) fn push(&mut self, token: LlamaToken) {
        self.tokens.push(token);
    }

    pub(super) fn sync(&mut self, epoch: u64) {
        if self.epoch != epoch {
            self.epoch = epoch;
            self.checkpoints.clear();
        }
    }

    pub(super) fn checkpoint_position(&self, mark: Mark) -> Option<usize> {
        self.checkpoints
            .iter()
            .find(|saved| saved.mark == mark)
            .map(|saved| saved.pos)
    }

    pub(super) fn pending_divergence(&self) -> Option<usize> {
        self.pending_divergence
    }

    pub(super) fn checkpoint_count(&self) -> usize {
        self.checkpoints.len()
    }

    pub(super) fn checkpoint_bytes(&self) -> usize {
        self.checkpoints.iter().map(|saved| saved.bytes).sum()
    }

    pub(super) fn release_on_low_memory(&mut self, available: Option<u64>) {
        if !has_required_work_reserve(available) {
            self.checkpoints.clear();
        }
    }

    pub(super) fn capture(
        &mut self,
        kv: &impl KvStore<State = S>,
        mark: Mark,
        available: Option<u64>,
    ) {
        let pos = self.tokens.len();
        if mark == Mark::Divergence {
            self.pending_divergence = None;
        }
        if pos == 0 || !kv.can_checkpoint() {
            return;
        }
        self.release_on_low_memory(available);
        let bytes = kv.state_size();
        let prefix = prefix_hash(&self.tokens);
        if bytes == 0
            || self
                .checkpoints
                .iter()
                .any(|saved| saved.mark == mark && saved.pos == pos && saved.prefix == prefix)
        {
            return;
        }
        self.checkpoints.retain(|saved| saved.mark != mark);
        if !has_required_work_reserve(available.map(|free| free.saturating_sub(bytes as u64))) {
            self.checkpoints.clear();
            return;
        }
        if !can_hold_checkpoint(bytes, 0, available) {
            return;
        }
        let eviction = match mark {
            Mark::TurnStart => &[Mark::TurnEnd, Mark::Divergence][..],
            Mark::Divergence => &[Mark::TurnEnd][..],
            Mark::TurnEnd => &[],
        };
        for mark in eviction {
            if can_hold_checkpoint(bytes, self.checkpoint_bytes(), available) {
                break;
            }
            self.checkpoints.retain(|saved| saved.mark != *mark);
        }
        if !can_hold_checkpoint(bytes, self.checkpoint_bytes(), available) {
            return;
        }
        if let Some(state) = kv.capture() {
            self.checkpoints.push(Checkpoint {
                mark,
                pos,
                prefix,
                bytes,
                state,
            });
        }
    }

    pub(super) fn prepare(
        &mut self,
        kv: &mut impl KvStore<State = S>,
        prompt: &[LlamaToken],
        turn_start: Option<usize>,
    ) -> usize {
        self.pending_divergence = None;
        let common = common_prefix(&self.tokens, prompt);
        if common > 0 {
            if common == self.tokens.len() {
                return common;
            }
            if kv.can_rewind() {
                if kv.remove_from(common) {
                    self.truncate(common);
                    return common;
                }
            } else if let Some(saved) = self
                .checkpoints
                .iter()
                .filter(|saved| {
                    saved.pos <= common && prefix_hash(&prompt[..saved.pos]) == saved.prefix
                })
                .max_by_key(|saved| saved.pos)
                && kv.restore(&saved.state)
                && kv.remove_from(saved.pos)
            {
                let keep = saved.pos;
                let from_divergence = saved.mark == Mark::Divergence;
                self.truncate(keep);
                if from_divergence {
                    self.schedule_divergence(keep, common, turn_start);
                }
                return keep;
            }
        }
        kv.clear();
        self.clear();
        if kv.can_checkpoint() {
            self.schedule_divergence(0, common, turn_start);
        }
        0
    }

    fn schedule_divergence(&mut self, keep: usize, common: usize, turn_start: Option<usize>) {
        if turn_start.is_some_and(|start| common < start) && common.saturating_sub(keep) > 64 {
            self.pending_divergence = Some(common);
        }
    }
}

pub(super) fn next_prompt_stop(offset: usize, len: usize, positions: [Option<usize>; 3]) -> usize {
    positions
        .into_iter()
        .flatten()
        .filter(|&pos| pos > offset)
        .min()
        .unwrap_or(len)
}

pub(super) trait KvStore {
    type State;

    fn can_rewind(&self) -> bool;
    fn can_checkpoint(&self) -> bool;
    fn remove_from(&mut self, pos: usize) -> bool;
    fn clear(&mut self);
    fn state_size(&self) -> usize;
    fn capture(&self) -> Option<Self::State>;
    fn restore(&mut self, state: &Self::State) -> bool;
}

impl KvStore for LlamaContext<'_> {
    type State = SeqState;

    fn can_rewind(&self) -> bool {
        !self.can_checkpoint() && self.kv_cache_seq_pos_min(0) == 0
    }

    fn can_checkpoint(&self) -> bool {
        self.model.is_recurrent() || self.model.is_hybrid()
    }

    fn remove_from(&mut self, pos: usize) -> bool {
        self.clear_kv_cache_seq(Some(0), Some(pos as u32), None) == Ok(true)
    }

    fn clear(&mut self) {
        self.clear_kv_cache();
    }

    fn state_size(&self) -> usize {
        self.state_seq_get_size_ext(0, LlamaStateSeqFlags::PARTIAL_ONLY)
    }

    fn capture(&self) -> Option<SeqState> {
        self.state_seq_get(0, LlamaStateSeqFlags::PARTIAL_ONLY).ok()
    }

    fn restore(&mut self, state: &SeqState) -> bool {
        self.state_seq_set(state, 0).is_ok()
    }
}

fn common_prefix(cached: &[LlamaToken], prompt: &[LlamaToken]) -> usize {
    cached
        .iter()
        .zip(prompt)
        .take_while(|(cached, prompt)| cached == prompt)
        .count()
        .min(prompt.len().saturating_sub(1))
}

fn prefix_hash(tokens: &[LlamaToken]) -> [u8; 32] {
    let mut bytes = Vec::with_capacity(tokens.len().saturating_mul(4));
    for token in tokens {
        bytes.extend_from_slice(&token.0.to_le_bytes());
    }
    ente_ensu_crypto::sha256(&bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Debug, PartialEq, Eq)]
    enum Operation {
        Restore(usize),
        RemoveFrom(usize),
        Clear,
    }

    #[derive(Default)]
    struct FakeKv {
        rewindable: bool,
        checkpoint: Option<usize>,
        fail_restore: bool,
        fail_trim: bool,
        operations: Vec<Operation>,
    }

    impl KvStore for FakeKv {
        type State = usize;

        fn can_rewind(&self) -> bool {
            self.rewindable
        }
        fn can_checkpoint(&self) -> bool {
            !self.rewindable
        }
        fn state_size(&self) -> usize {
            usize::from(self.checkpoint.is_some())
        }
        fn capture(&self) -> Option<usize> {
            self.checkpoint
        }
        fn restore(&mut self, state: &usize) -> bool {
            self.operations.push(Operation::Restore(*state));
            !self.fail_restore
        }
        fn remove_from(&mut self, pos: usize) -> bool {
            self.operations.push(Operation::RemoveFrom(pos));
            !self.fail_trim
        }
        fn clear(&mut self) {
            self.operations.push(Operation::Clear);
        }
    }

    fn hybrid_cache() -> (PromptCache<usize>, FakeKv) {
        let mut cache = PromptCache::default();
        let kv = FakeKv {
            checkpoint: Some(2),
            ..Default::default()
        };
        cache.extend(&tokens(&[1, 2]));
        cache.capture(&kv, Mark::TurnStart, None);
        cache.extend(&tokens(&[3, 4, 5]));
        (cache, kv)
    }

    #[test]
    fn append_keeps_everything() {
        let (mut cache, mut kv) = hybrid_cache();
        assert_eq!(
            cache.prepare(&mut kv, &tokens(&[1, 2, 3, 4, 5, 6]), None),
            5
        );
        assert!(kv.operations.is_empty());
        assert_eq!(cache.checkpoint_count(), 1);
    }

    #[test]
    fn a_valid_checkpoint_is_restored_then_trimmed() {
        let (mut cache, mut kv) = hybrid_cache();
        assert_eq!(cache.prepare(&mut kv, &tokens(&[1, 2, 3, 9]), None), 2);
        assert_eq!(
            kv.operations,
            [Operation::Restore(2), Operation::RemoveFrom(2)]
        );
        assert_eq!(cache.tokens(), tokens(&[1, 2]));
        assert_eq!(cache.checkpoint_count(), 1);
    }

    #[test]
    fn a_checkpoint_beyond_the_common_prefix_is_never_used() {
        let (mut cache, mut kv) = hybrid_cache();
        assert_eq!(cache.prepare(&mut kv, &tokens(&[1, 9, 2]), None), 0);
        assert_eq!(kv.operations, [Operation::Clear]);
        assert_eq!(cache.checkpoint_count(), 0);
    }

    #[test]
    fn a_changed_prefix_is_rejected_by_identity() {
        let (mut cache, mut kv) = hybrid_cache();
        cache.tokens[0] = LlamaToken(10);
        assert_eq!(cache.prepare(&mut kv, &tokens(&[10, 2, 3, 9]), None), 0);
        assert_eq!(kv.operations, [Operation::Clear]);
    }

    #[test]
    fn a_failed_restore_or_trim_clears_everything() {
        for fail_restore in [true, false] {
            let (mut cache, mut kv) = hybrid_cache();
            kv.fail_restore = fail_restore;
            kv.fail_trim = !fail_restore;
            assert_eq!(cache.prepare(&mut kv, &tokens(&[1, 2, 3, 9]), None), 0);
            assert_eq!(kv.operations.last(), Some(&Operation::Clear));
            assert!(cache.tokens().is_empty());
            assert_eq!(cache.checkpoint_count(), 0);
        }
    }

    #[test]
    fn clear_truncate_and_a_new_epoch_drop_checkpoints() {
        for method in 0..3 {
            let (mut cache, _) = hybrid_cache();
            match method {
                0 => cache.clear(),
                1 => cache.truncate(1),
                _ => cache.sync(1),
            }
            assert_eq!(cache.checkpoint_count(), 0);
        }
    }

    #[test]
    fn rewindable_models_store_nothing() {
        let (mut cache, _) = hybrid_cache();
        cache.sync(1);
        let kv = FakeKv {
            rewindable: true,
            checkpoint: Some(cache.tokens().len()),
            ..Default::default()
        };
        cache.capture(&kv, Mark::TurnStart, None);
        assert_eq!(cache.checkpoint_count(), 0);
    }

    #[test]
    fn an_empty_token_list_still_clears_the_kv() {
        let (mut cache, mut kv) = hybrid_cache();
        cache.clear();
        assert_eq!(cache.prepare(&mut kv, &tokens(&[1, 2]), None), 0);
        assert_eq!(kv.operations, [Operation::Clear]);
    }

    #[test]
    fn checkpoints_are_dropped_when_the_reserve_would_fail() {
        let (mut cache, kv) = hybrid_cache();
        cache.capture(&kv, Mark::TurnStart, Some(0));
        assert_eq!(cache.checkpoint_count(), 0);
        assert_eq!(cache.tokens().len(), 5);
    }

    #[test]
    fn the_highest_valid_checkpoint_wins() {
        let mut cache = PromptCache::default();
        let mut kv = FakeKv::default();
        for (id, mark) in [
            (1, Mark::Divergence),
            (2, Mark::TurnStart),
            (3, Mark::TurnEnd),
        ] {
            kv.checkpoint = Some(id as usize);
            cache.push(LlamaToken(id));
            cache.capture(&kv, mark, None);
        }
        cache.extend(&tokens(&[4, 5]));
        assert_eq!(
            cache.prepare(&mut kv, &tokens(&[1, 2, 3, 4, 99]), Some(4)),
            3
        );
        assert_eq!(
            kv.operations,
            [Operation::Restore(3), Operation::RemoveFrom(3)]
        );
    }

    #[test]
    fn a_costly_rewind_schedules_a_divergence_stop() {
        let mut cache = PromptCache::default();
        let mut kv = FakeKv {
            checkpoint: Some(2),
            ..Default::default()
        };
        cache.extend(&tokens(&[1, 2]));
        cache.capture(&kv, Mark::Divergence, None);
        cache.extend(&[LlamaToken(3); 100]);
        let mut prompt = cache.tokens()[..96].to_vec();
        prompt.extend_from_slice(&tokens(&[4, 5, 6]));
        assert_eq!(cache.prepare(&mut kv, &prompt, Some(98)), 2);
        assert_eq!(cache.pending_divergence(), Some(96));
    }

    #[test]
    fn a_full_clear_before_the_turn_mark_schedules_a_divergence_stop() {
        let mut cache = PromptCache::default();
        let mut kv = FakeKv {
            checkpoint: Some(99),
            ..Default::default()
        };
        cache.extend(&[LlamaToken(1); 99]);
        cache.capture(&kv, Mark::TurnStart, None);
        cache.push(LlamaToken(2));
        let mut prompt = cache.tokens()[..96].to_vec();
        prompt.extend_from_slice(&tokens(&[4, 5, 6]));
        assert_eq!(cache.prepare(&mut kv, &prompt, Some(98)), 0);
        assert_eq!(cache.pending_divergence(), Some(96));
        assert_eq!(kv.operations, [Operation::Clear]);
    }

    #[test]
    fn a_turn_checkpoint_restart_schedules_nothing() {
        let (mut cache, mut kv) = hybrid_cache();
        cache.extend(&[LlamaToken(1); 100]);
        let mut prompt = cache.tokens()[..96].to_vec();
        prompt.extend_from_slice(&tokens(&[4, 5, 6]));
        assert_eq!(cache.prepare(&mut kv, &prompt, Some(98)), 2);
        assert_eq!(cache.pending_divergence(), None);
    }

    #[test]
    fn a_decode_call_ends_at_the_next_stop() {
        let positions = [Some(10), Some(20), Some(5)];
        for (offset, stop) in [(0, 5), (5, 10), (11, 20), (20, 30)] {
            assert_eq!(next_prompt_stop(offset, 30, positions), stop);
        }
    }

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
                ..Default::default()
            };
            assert_eq!(reused.prepare(&mut restored, &prompt, None), expected);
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
                    PromptCache {
                        tokens: tokens(&cached),
                        ..Default::default()
                    }
                    .prepare(
                        &mut FakeKv {
                            rewindable: can_rewind,
                            ..Default::default()
                        },
                        &tokens(&prompt),
                        None
                    ),
                    expected,
                    "cached={cached:?}, prompt={prompt:?}, can_rewind={can_rewind}"
                );
            }
        }
    }
}
