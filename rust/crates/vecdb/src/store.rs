use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{
    Arc, LazyLock, Mutex, MutexGuard, PoisonError, RwLock, RwLockReadGuard, RwLockWriteGuard, Weak,
};
use std::time::{Duration, Instant};

use ente_core::crypto::Key;

use super::arena::{UpsertOutcome, VectorArena};
use super::cipher::{Cipher, encryption_mismatch};
use super::graph::{Graph, search as graph_search, search_stored, uses_graph};
use super::kernel::{StoredVector, VectorPayload, quantize_for};
use super::lock::WriterLock;
use super::log::{
    Log, LogCheckpoint, LogEntry, LogRecord, add_record_len, header_is_complete, header_len,
    open_writer_file, remove_if_present, remove_stale_temp_sibling, sync_parent_dir,
    validate_entry, validate_log_dims,
};
use super::snapshot::{
    LoadedSnapshot, load_snapshot, remove_snapshot, snapshot_path, write_snapshot,
};
use super::{AttrValue, Attribute, KeyMatches, Match, SearchParams, StorageKind, VecDbError};

const SNAPSHOT_HARD_CAP: usize = 5000;
const SNAPSHOT_QUIET_THRESHOLD: usize = 1000;
const SNAPSHOT_QUIET_GAP: Duration = Duration::from_secs(10);
const COMPACTION_MIN_DEAD_RECORDS: u64 = 64;
const COMPACTION_MIN_RETIRED_VECTORS: usize = 64;
const COMPACTION_DEAD_RATIO: u64 = 10;
const COMPACTION_BATCH_SIZE: usize = 1000;
const HANDOFF_WAIT_ROUNDS: u32 = 750;
const HANDOFF_CLOSE_WAIT_ROUNDS: u32 = 2500;
const HANDOFF_WAIT_PARK: Duration = Duration::from_millis(2);
const KEY_TABLE_COPIES: usize = 2;
const KEY_ENTRY_OVERHEAD_BYTES: usize = 48;
const GRAPH_BUILD_CHUNK: usize = 128;

static REGISTRY: LazyLock<Mutex<HashMap<PathBuf, Arc<Mutex<PathSlot>>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

static EMPTY_GRAPH: LazyLock<Graph> = LazyLock::new(Graph::new);

struct PathSlot {
    live: Option<Weak<Shared>>,
}

impl PathSlot {
    fn holds_live(&self) -> bool {
        self.live
            .as_ref()
            .is_some_and(|weak| weak.strong_count() > 0)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Stats {
    pub live_count: usize,
    pub dead_count: usize,
    pub dims: usize,
    pub storage: StorageKind,
    pub log_bytes: u64,
    pub records_since_snapshot: usize,
    pub approximate_memory_bytes: usize,
}

pub struct VecDb {
    shared: Arc<Shared>,
    read_only: bool,
}

struct Shared {
    path: PathBuf,
    dims: usize,
    storage: StorageKind,
    cipher: Option<Cipher>,
    registry_key: Option<PathBuf>,
    closed: AtomicBool,
    graph_unsaved: AtomicBool,
    writer: Mutex<WriterHalf>,
    state: RwLock<SearchState>,
    graph: RwLock<Graph>,
}

struct SearchState {
    arena: VectorArena,
    attrs: AttrTable,
    total_records: u64,
    live_log_bytes: u64,
}

struct SearchView<'a> {
    state: RwLockReadGuard<'a, SearchState>,
    graph: Option<RwLockReadGuard<'a, Graph>>,
}

impl SearchView<'_> {
    fn graph(&self) -> &Graph {
        self.graph.as_deref().unwrap_or(&EMPTY_GRAPH)
    }
}

impl std::ops::Deref for SearchView<'_> {
    type Target = SearchState;

    fn deref(&self) -> &SearchState {
        &self.state
    }
}

impl SearchState {
    fn entry_matches(&self, key: &str, vector: VectorPayload<'_>, attrs: &[Attribute]) -> bool {
        self.arena.slot_of_key(key).is_some_and(|slot| {
            self.arena.matches_payload(slot, vector)
                && attrs_match(self.attrs.get(slot).unwrap_or(&[]), attrs)
        })
    }
}

fn attrs_match(first: &[Attribute], second: &[Attribute]) -> bool {
    first.len() == second.len()
        && first.iter().zip(second).all(|(a, b)| {
            a.name == b.name
                && match (&a.value, &b.value) {
                    (AttrValue::F64(a), AttrValue::F64(b)) => a.to_bits() == b.to_bits(),
                    _ => a.value == b.value,
                }
        })
}

#[derive(Default)]
struct AttrTable(Option<Vec<Option<Box<[Attribute]>>>>);

impl AttrTable {
    fn set(&mut self, slot: u32, attrs: &[Attribute]) {
        if attrs.is_empty() {
            self.clear(slot);
            return;
        }
        let table = self.0.get_or_insert_with(Vec::new);
        let index = slot as usize;
        if table.len() <= index {
            table.resize_with(index + 1, || None);
        }
        table[index] = Some(attrs.to_vec().into_boxed_slice());
    }

    fn clear(&mut self, slot: u32) {
        if let Some(table) = &mut self.0
            && let Some(entry) = table.get_mut(slot as usize)
        {
            *entry = None;
        }
    }

    fn get(&self, slot: u32) -> Option<&[Attribute]> {
        self.0.as_ref()?.get(slot as usize)?.as_deref()
    }

    fn repack(&mut self, live_slots: impl Iterator<Item = u32>) {
        let Some(table) = &mut self.0 else {
            return;
        };
        let mut dense = 0usize;
        for slot in live_slots {
            let moved = table.get_mut(slot as usize).and_then(Option::take);
            match table.get_mut(dense) {
                Some(entry) => *entry = moved,
                None => debug_assert!(moved.is_none()),
            }
            dense += 1;
        }
        table.truncate(dense);
        table.shrink_to_fit();
    }

    fn reset(&mut self) {
        self.0 = None;
    }

    fn memory_bytes(&self) -> usize {
        let Some(table) = &self.0 else {
            return 0;
        };
        let mut bytes = table.capacity() * size_of::<Option<Box<[Attribute]>>>();
        for entry in table.iter().flatten() {
            bytes += entry.len() * size_of::<Attribute>();
            for attr in entry.iter() {
                bytes += attr.name.len();
                if let AttrValue::Str(value) = &attr.value {
                    bytes += value.len();
                }
            }
        }
        bytes
    }
}

fn slot_of_outcome(outcome: UpsertOutcome) -> u32 {
    match outcome {
        UpsertOutcome::NewSlot(slot) | UpsertOutcome::Unchanged(slot) => slot,
    }
}

struct WriterHalf {
    compaction_retry_at_dead: u64,
    mode: WriterMode,
}

enum WriterMode {
    Active(WriterState),
    ReadOnly { log_bytes: u64 },
}

struct WriterState {
    log: Log,
    lock: WriterLock,
    mutations_since_snapshot: usize,
    last_write: Option<Instant>,
}

impl Shared {
    fn writer_half(&self) -> MutexGuard<'_, WriterHalf> {
        self.writer.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn state_read(&self) -> RwLockReadGuard<'_, SearchState> {
        self.state.read().unwrap_or_else(PoisonError::into_inner)
    }

    fn state_write(&self) -> RwLockWriteGuard<'_, SearchState> {
        self.state.write().unwrap_or_else(PoisonError::into_inner)
    }

    fn graph_read(&self) -> RwLockReadGuard<'_, Graph> {
        self.graph.read().unwrap_or_else(PoisonError::into_inner)
    }

    fn graph_write(&self) -> RwLockWriteGuard<'_, Graph> {
        self.graph.write().unwrap_or_else(PoisonError::into_inner)
    }

    fn pending_graph_slots(&self) -> usize {
        let st = self.state_read();
        let graph = self.graph_read();
        st.arena.slot_count().saturating_sub(graph.indexed_slots())
    }

    fn is_closed(&self) -> bool {
        self.closed.load(Ordering::Acquire)
    }

    fn ensure_open(&self) -> Result<(), VecDbError> {
        if self.closed.load(Ordering::Acquire) {
            Err(VecDbError::Closed)
        } else {
            Ok(())
        }
    }
}

impl Drop for Shared {
    fn drop(&mut self) {
        let half = self
            .writer
            .get_mut()
            .unwrap_or_else(PoisonError::into_inner);
        half.mode = WriterMode::ReadOnly { log_bytes: 0 };
        let Some(key) = &self.registry_key else {
            return;
        };
        let mut registry = registry();
        let Some(slot) = registry.get(key).map(Arc::clone) else {
            return;
        };
        let mut guard = lock_slot(&slot);
        if guard
            .live
            .as_ref()
            .is_some_and(|weak| std::ptr::eq(weak.as_ptr(), self))
        {
            guard.live = None;
        }
        let removable = !guard.holds_live() && Arc::strong_count(&slot) == 2;
        drop(guard);
        if removable {
            registry.remove(key);
        }
    }
}

fn registry() -> MutexGuard<'static, HashMap<PathBuf, Arc<Mutex<PathSlot>>>> {
    REGISTRY.lock().unwrap_or_else(PoisonError::into_inner)
}

fn lock_slot(slot: &Mutex<PathSlot>) -> MutexGuard<'_, PathSlot> {
    slot.lock().unwrap_or_else(PoisonError::into_inner)
}

fn path_slot(key: &Path) -> Arc<Mutex<PathSlot>> {
    let mut registry = registry();
    match registry.get(key) {
        Some(slot) => Arc::clone(slot),
        None => {
            let slot = Arc::new(Mutex::new(PathSlot { live: None }));
            registry.insert(key.to_path_buf(), Arc::clone(&slot));
            slot
        }
    }
}

fn existing_path_slot(key: &Path) -> Option<Arc<Mutex<PathSlot>>> {
    registry().get(key).map(Arc::clone)
}

fn remove_path_slot_if_unused(key: &Path) {
    let mut registry = registry();
    let Some(slot) = registry.get(key).map(Arc::clone) else {
        return;
    };
    let removable = !lock_slot(&slot).holds_live() && Arc::strong_count(&slot) == 2;
    if removable {
        registry.remove(key);
    }
}

fn registry_key_for(path: &Path) -> Result<PathBuf, VecDbError> {
    if let Ok(canonical) = std::fs::canonicalize(path) {
        return Ok(canonical);
    }
    let file_name = path.file_name().ok_or_else(|| {
        VecDbError::io(
            path,
            std::io::Error::new(ErrorKind::InvalidInput, "path has no file name"),
        )
    })?;
    let parent = match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent,
        _ => Path::new("."),
    };
    let canonical_parent =
        std::fs::canonicalize(parent).map_err(|source| VecDbError::io(path, source))?;
    Ok(canonical_parent.join(file_name))
}

fn join_live(
    shared: Arc<Shared>,
    dims: usize,
    storage: StorageKind,
    cipher: Option<&Cipher>,
    read_only: bool,
) -> Result<VecDb, VecDbError> {
    if let Some(mismatch) = encryption_mismatch(shared.cipher.as_ref(), cipher) {
        return Err(VecDbError::encryption_mismatch(&shared.path, mismatch));
    }
    if shared.dims != dims {
        return Err(VecDbError::DimensionMismatch {
            expected: dims,
            actual: shared.dims,
        });
    }
    if storage != shared.storage {
        return Err(VecDbError::StorageMismatch {
            expected: storage,
            actual: shared.storage,
        });
    }
    Ok(VecDb { shared, read_only })
}

enum SlotHandoff<'a> {
    Join(Arc<Shared>),
    Released(MutexGuard<'a, PathSlot>),
    Expired(MutexGuard<'a, PathSlot>),
}

fn wait_for_teardown_handoff<'a>(slot: &'a Mutex<PathSlot>, path: &Path) -> SlotHandoff<'a> {
    let mut dead_rounds = HANDOFF_WAIT_ROUNDS;
    let mut close_rounds = HANDOFF_CLOSE_WAIT_ROUNDS;
    loop {
        let guard = lock_slot(slot);
        let observed = match &guard.live {
            None => return SlotHandoff::Released(guard),
            Some(weak) => weak.upgrade(),
        };
        match observed {
            Some(shared) if !shared.is_closed() => return SlotHandoff::Join(shared),
            Some(closing) => {
                drop(guard);
                drop(closing);
                if close_rounds == 0 {
                    warn_handoff_cap(path);
                    return SlotHandoff::Expired(lock_slot(slot));
                }
                close_rounds -= 1;
            }
            None => {
                if dead_rounds == 0 {
                    warn_handoff_cap(path);
                    return SlotHandoff::Expired(guard);
                }
                drop(guard);
                dead_rounds -= 1;
            }
        }
        std::thread::sleep(HANDOFF_WAIT_PARK);
    }
}

fn warn_handoff_cap(path: &Path) {
    log::warn!(
        "teardown handoff for {} did not complete within the wait cap; acquiring directly",
        path.display()
    );
}

impl VecDb {
    pub fn open(
        path: &Path,
        dims: usize,
        storage: Option<StorageKind>,
    ) -> Result<Self, VecDbError> {
        Self::open_writer(path, dims, storage, None)
    }

    pub fn open_encrypted(
        path: &Path,
        dims: usize,
        storage: Option<StorageKind>,
        encryption_key: &Key,
    ) -> Result<Self, VecDbError> {
        Self::open_writer(path, dims, storage, Some(Cipher::new(encryption_key)))
    }

    pub fn open_read_only(
        path: &Path,
        dims: usize,
        storage: Option<StorageKind>,
    ) -> Result<Self, VecDbError> {
        Self::open_reader(path, dims, storage, None)
    }

    pub fn open_read_only_encrypted(
        path: &Path,
        dims: usize,
        storage: Option<StorageKind>,
        encryption_key: &Key,
    ) -> Result<Self, VecDbError> {
        Self::open_reader(path, dims, storage, Some(Cipher::new(encryption_key)))
    }

    fn open_writer(
        path: &Path,
        dims: usize,
        storage: Option<StorageKind>,
        cipher: Option<Cipher>,
    ) -> Result<Self, VecDbError> {
        let storage = storage.unwrap_or(StorageKind::I8);
        let key = registry_key_for(path)?;
        let slot = path_slot(&key);
        let mut guard = lock_slot(&slot);
        if guard.live.is_some() {
            let observed = guard.live.as_ref().and_then(Weak::upgrade);
            drop(guard);
            match observed {
                Some(shared) if !shared.is_closed() => {
                    return join_live(shared, dims, storage, cipher.as_ref(), false);
                }
                observed => drop(observed),
            }
            match wait_for_teardown_handoff(&slot, &key) {
                SlotHandoff::Join(shared) => {
                    return join_live(shared, dims, storage, cipher.as_ref(), false);
                }
                SlotHandoff::Released(reacquired) | SlotHandoff::Expired(reacquired) => {
                    guard = reacquired;
                }
            }
        }
        let shared = match build_writer(&key, key.clone(), dims, storage, cipher) {
            Ok(shared) => Arc::new(shared),
            Err(error) => {
                drop(guard);
                drop(slot);
                remove_path_slot_if_unused(&key);
                return Err(error);
            }
        };
        guard.live = Some(Arc::downgrade(&shared));
        drop(guard);
        Ok(Self {
            shared,
            read_only: false,
        })
    }

    fn open_reader(
        path: &Path,
        dims: usize,
        storage: Option<StorageKind>,
        cipher: Option<Cipher>,
    ) -> Result<Self, VecDbError> {
        let storage = storage.unwrap_or(StorageKind::I8);
        let resolved = registry_key_for(path).unwrap_or_else(|_| path.to_path_buf());
        if let Some(slot) = existing_path_slot(&resolved) {
            let observed = lock_slot(&slot).live.as_ref().and_then(Weak::upgrade);
            match observed {
                Some(shared) if !shared.is_closed() => {
                    return join_live(shared, dims, storage, cipher.as_ref(), true);
                }
                Some(closing) => {
                    drop(closing);
                    match wait_for_teardown_handoff(&slot, &resolved) {
                        SlotHandoff::Join(shared) => {
                            return join_live(shared, dims, storage, cipher.as_ref(), true);
                        }
                        SlotHandoff::Released(released) | SlotHandoff::Expired(released) => {
                            drop(released);
                        }
                    }
                }
                None => {}
            }
        }
        Ok(Self {
            shared: Arc::new(build_read_only(&resolved, dims, storage, cipher)?),
            read_only: true,
        })
    }

    pub fn add(&self, key: &str, vector: &[f32]) -> Result<(), VecDbError> {
        self.add_with_attrs(key, vector, &[])
    }

    pub fn add_with_attrs(
        &self,
        key: &str,
        vector: &[f32],
        attrs: &[Attribute],
    ) -> Result<(), VecDbError> {
        let now = Instant::now();
        let mut half = self.writable_half()?;
        let state = active_state(&mut half)?;
        ensure_finite(key, vector)?;
        let quantized = quantize_for(self.shared.storage, vector);
        let payload = quantized
            .as_ref()
            .map_or(VectorPayload::F32(vector), StoredVector::as_payload);
        let entry = LogEntry::Add {
            key,
            vector: payload,
            attrs,
        };
        validate_entry(&entry, self.shared.dims, self.shared.storage)?;
        if self.shared.state_read().entry_matches(key, payload, attrs) {
            return Ok(());
        }
        state.log.append(&[entry])?;
        apply_add(&self.shared, key, payload, attrs)?;
        apply_policy(&self.shared, &mut half, 1, now)
    }

    pub fn bulk_add(&self, keys: &[String], vectors: &[Vec<f32>]) -> Result<(), VecDbError> {
        self.bulk_add_internal(keys, vectors, None)
    }

    pub fn bulk_add_with_attrs(
        &self,
        keys: &[String],
        vectors: &[Vec<f32>],
        attrs: &[Option<Vec<Attribute>>],
    ) -> Result<(), VecDbError> {
        if attrs.len() != keys.len() {
            return Err(VecDbError::LengthMismatch {
                keys: keys.len(),
                vectors: attrs.len(),
            });
        }
        self.bulk_add_internal(keys, vectors, Some(attrs))
    }

    fn bulk_add_internal(
        &self,
        keys: &[String],
        vectors: &[Vec<f32>],
        attrs: Option<&[Option<Vec<Attribute>>]>,
    ) -> Result<(), VecDbError> {
        if keys.len() != vectors.len() {
            return Err(VecDbError::LengthMismatch {
                keys: keys.len(),
                vectors: vectors.len(),
            });
        }
        let attrs_of = |index: usize| -> &[Attribute] {
            attrs
                .and_then(|entries| entries[index].as_deref())
                .unwrap_or(&[])
        };
        let now = Instant::now();
        let mut half = self.writable_half()?;
        let state = active_state(&mut half)?;
        if keys.is_empty() {
            return Ok(());
        }
        for (key, vector) in keys.iter().zip(vectors) {
            ensure_finite(key, vector)?;
        }
        let quantized: Option<Vec<StoredVector>> = match self.shared.storage {
            StorageKind::F32 => None,
            StorageKind::I8 => Some(
                vectors
                    .iter()
                    .map(|vector| StoredVector::quantize(vector))
                    .collect(),
            ),
        };
        let payload_of = |index: usize| match &quantized {
            Some(stored) => stored[index].as_payload(),
            None => VectorPayload::F32(&vectors[index]),
        };
        let scheduled = {
            let st = self.shared.state_read();
            let mut previous = HashMap::<&str, usize>::new();
            let mut scheduled = Vec::new();
            for (index, key) in keys.iter().enumerate() {
                let entry = LogEntry::Add {
                    key,
                    vector: payload_of(index),
                    attrs: attrs_of(index),
                };
                validate_entry(&entry, self.shared.dims, self.shared.storage)?;
                let unchanged = match previous.insert(key, index) {
                    Some(prior) => {
                        payload_of(prior).bitwise_eq(payload_of(index))
                            && attrs_match(attrs_of(prior), attrs_of(index))
                    }
                    None => st.entry_matches(key, payload_of(index), attrs_of(index)),
                };
                if !unchanged {
                    scheduled.push(index);
                }
            }
            scheduled
        };
        if scheduled.is_empty() {
            return Ok(());
        }
        let records: Vec<LogEntry<'_>> = scheduled
            .iter()
            .map(|&index| LogEntry::Add {
                key: &keys[index],
                vector: payload_of(index),
                attrs: attrs_of(index),
            })
            .collect();
        state.log.append(&records)?;
        for &index in &scheduled {
            apply_add(
                &self.shared,
                &keys[index],
                payload_of(index),
                attrs_of(index),
            )?;
        }
        apply_policy(&self.shared, &mut half, scheduled.len(), now)
    }

    pub fn remove(&self, key: &str) -> Result<bool, VecDbError> {
        let now = Instant::now();
        let mut half = self.writable_half()?;
        let state = active_state(&mut half)?;
        if self.shared.state_read().arena.slot_of_key(key).is_none() {
            return Ok(false);
        }
        state.log.append(&[LogEntry::Tombstone { key }])?;
        apply_remove(&self.shared, key);
        apply_policy(&self.shared, &mut half, 1, now)?;
        Ok(true)
    }

    pub fn bulk_remove(&self, keys: &[String]) -> Result<usize, VecDbError> {
        let now = Instant::now();
        let mut half = self.writable_half()?;
        let state = active_state(&mut half)?;
        let scheduled: Vec<&str> = {
            let st = self.shared.state_read();
            let mut scheduled: Vec<&str> = Vec::new();
            let mut seen: HashSet<&str> = HashSet::new();
            for key in keys {
                if st.arena.slot_of_key(key).is_some() && seen.insert(key.as_str()) {
                    scheduled.push(key);
                }
            }
            scheduled
        };
        if scheduled.is_empty() {
            return Ok(0);
        }
        let records: Vec<LogEntry<'_>> = scheduled
            .iter()
            .map(|key| LogEntry::Tombstone { key })
            .collect();
        state.log.append(&records)?;
        for key in &scheduled {
            apply_remove(&self.shared, key);
        }
        let count = scheduled.len();
        apply_policy(&self.shared, &mut half, count, now)?;
        Ok(count)
    }

    pub fn contains(&self, key: &str) -> Result<bool, VecDbError> {
        Ok(self.open_state()?.arena.slot_of_key(key).is_some())
    }

    pub fn get(&self, key: &str) -> Result<Option<Vec<f32>>, VecDbError> {
        let st = self.open_state()?;
        Ok(st
            .arena
            .slot_of_key(key)
            .map(|slot| st.arena.vector_values(slot)))
    }

    pub fn get_attrs(&self, key: &str) -> Result<Option<Vec<Attribute>>, VecDbError> {
        let st = self.open_state()?;
        Ok(st
            .arena
            .slot_of_key(key)
            .and_then(|slot| st.attrs.get(slot).map(<[Attribute]>::to_vec)))
    }

    pub fn bulk_get_attrs(
        &self,
        keys: &[String],
    ) -> Result<Vec<Option<Vec<Attribute>>>, VecDbError> {
        let st = self.open_state()?;
        Ok(keys
            .iter()
            .map(|key| {
                let slot = st.arena.slot_of_key(key)?;
                st.attrs.get(slot).map(<[Attribute]>::to_vec)
            })
            .collect())
    }

    pub fn search(&self, query: &[f32], params: &SearchParams) -> Result<Vec<Match>, VecDbError> {
        self.shared.ensure_open()?;
        if degenerate_distance_cut(params)? {
            return Ok(Vec::new());
        }
        let view = self.search_view(uses_graph(params))?;
        let allowed_slots = resolve_allowed_slots(&view, params.allowed_keys.as_deref());
        search_in_state(&view, view.graph(), query, params, allowed_slots.as_ref())
    }

    pub fn bulk_search(
        &self,
        queries: &[Vec<f32>],
        params: &SearchParams,
    ) -> Result<Vec<Vec<Match>>, VecDbError> {
        self.shared.ensure_open()?;
        if degenerate_distance_cut(params)? {
            return Ok(queries.iter().map(|_| Vec::new()).collect());
        }
        let view = self.search_view(uses_graph(params))?;
        let allowed_slots = resolve_allowed_slots(&view, params.allowed_keys.as_deref());
        queries
            .iter()
            .map(|query| {
                search_in_state(&view, view.graph(), query, params, allowed_slots.as_ref())
            })
            .collect()
    }

    pub fn bulk_search_varied(
        &self,
        queries: &[Vec<f32>],
        params: &[SearchParams],
    ) -> Result<Vec<Vec<Match>>, VecDbError> {
        if queries.len() != params.len() {
            return Err(VecDbError::LengthMismatch {
                keys: queries.len(),
                vectors: params.len(),
            });
        }
        let view = self.search_view(params.iter().any(uses_graph))?;
        queries
            .iter()
            .zip(params)
            .map(|(query, query_params)| {
                if degenerate_distance_cut(query_params)? {
                    return Ok(Vec::new());
                }
                let allowed_slots =
                    resolve_allowed_slots(&view, query_params.allowed_keys.as_deref());
                search_in_state(
                    &view,
                    view.graph(),
                    query,
                    query_params,
                    allowed_slots.as_ref(),
                )
            })
            .collect()
    }

    pub fn bulk_search_stored(
        &self,
        keys: &[String],
        count: usize,
        max_distance: Option<f32>,
        exact: bool,
        restrict_to_input: bool,
    ) -> Result<Vec<KeyMatches>, VecDbError> {
        let mut results = Vec::new();
        self.for_each_stored_search(
            keys,
            count,
            max_distance,
            exact,
            restrict_to_input,
            |key, matches| {
                results.push(KeyMatches {
                    key: key.to_owned(),
                    matches,
                });
            },
        )?;
        Ok(results)
    }

    pub fn for_each_stored_search(
        &self,
        keys: &[String],
        count: usize,
        max_distance: Option<f32>,
        exact: bool,
        restrict_to_input: bool,
        visit: impl FnMut(&str, Vec<Match>),
    ) -> Result<(), VecDbError> {
        let view = self.search_view(!exact)?;
        let resolved = resolve_keys(&view, keys);
        let allowed_slots: Option<HashSet<u32>> =
            restrict_to_input.then(|| resolved.iter().map(|(_, slot)| *slot).collect());
        stored_search_in(
            &view,
            resolved,
            count,
            max_distance,
            exact,
            allowed_slots,
            visit,
        );
        Ok(())
    }

    pub fn for_each_stored_search_among(
        &self,
        keys: &[String],
        candidates: &[String],
        count: usize,
        exact: bool,
        visit: impl FnMut(&str, Vec<Match>),
    ) -> Result<(), VecDbError> {
        let view = self.search_view(!exact)?;
        let resolved = resolve_keys(&view, keys);
        let allowed_slots = resolve_allowed_slots(&view, Some(candidates));
        stored_search_in(&view, resolved, count, None, exact, allowed_slots, visit);
        Ok(())
    }

    pub fn flush(&self) -> Result<(), VecDbError> {
        let mut half = self.writable_half()?;
        let state = active_state(&mut half)?;
        if state.mutations_since_snapshot == 0 && !self.shared.graph_unsaved.load(Ordering::Acquire)
        {
            return Ok(());
        }
        write_snapshot_now(&self.shared, &mut half)
    }

    pub fn build_pending_graph(&self, max_vectors: usize) -> Result<usize, VecDbError> {
        self.shared.ensure_open()?;
        let processed = build_pending_graph(&self.shared, max_vectors);
        if self.shared.pending_graph_slots() == 0 && !self.read_only {
            self.flush()?;
        }
        Ok(processed)
    }

    pub fn reset(&self) -> Result<(), VecDbError> {
        let mut half = self.writable_half()?;
        let WriterState {
            lock,
            log,
            mutations_since_snapshot,
            ..
        } = take_writer_state(&mut half)?;
        let old_checkpoint = log.checkpoint();
        drop(log);
        let dims = self.shared.dims;
        let storage = self.shared.storage;
        let recreated = remove_data_files(&self.shared.path).and_then(|()| {
            Log::create(
                &self.shared.path,
                dims,
                storage,
                self.shared.cipher.as_ref(),
            )
        });
        let log = match recreated {
            Ok(log) => log,
            Err(error) => {
                recover_after_failed_reset(
                    &self.shared,
                    &mut half,
                    lock,
                    old_checkpoint,
                    mutations_since_snapshot,
                );
                return Err(error);
            }
        };
        let arena = VectorArena::with_storage(dims, storage)?;
        {
            let mut st = self.shared.state_write();
            st.arena = arena;
            st.attrs.reset();
            st.total_records = 0;
            st.live_log_bytes = 0;
            *self.shared.graph_write() = Graph::new();
        }
        self.shared.graph_unsaved.store(false, Ordering::Release);
        half.compaction_retry_at_dead = 0;
        half.mode = WriterMode::Active(WriterState {
            lock,
            log,
            mutations_since_snapshot: 0,
            last_write: None,
        });
        Ok(())
    }

    pub fn delete(self) -> Result<(), VecDbError> {
        self.shared.ensure_open()?;
        if self.read_only {
            return Err(VecDbError::ReadOnly);
        }
        close_live_instance(&self.shared)
    }

    pub fn purge(path: &Path) -> Result<(), VecDbError> {
        let key = match registry_key_for(path) {
            Ok(key) => key,
            Err(VecDbError::Io { source, .. }) if source.kind() == ErrorKind::NotFound => {
                return Ok(());
            }
            Err(error) => return Err(error),
        };
        if let Some(slot) = existing_path_slot(&key) {
            for _ in 0..3 {
                let guard = lock_slot(&slot);
                if guard.live.is_none() {
                    break;
                }
                let observed = guard.live.as_ref().and_then(Weak::upgrade);
                drop(guard);
                match observed {
                    Some(shared) if !shared.is_closed() => match close_live_instance(&shared) {
                        Ok(()) => return Ok(()),
                        Err(VecDbError::Closed) => {}
                        Err(error) => return Err(error),
                    },
                    observed => {
                        drop(observed);
                        match wait_for_teardown_handoff(&slot, &key) {
                            SlotHandoff::Join(joined) => drop(joined),
                            SlotHandoff::Released(reacquired)
                            | SlotHandoff::Expired(reacquired) => {
                                drop(reacquired);
                                break;
                            }
                        }
                    }
                }
            }
        }
        let lock = WriterLock::acquire(&key)?;
        remove_data_files(&key)?;
        drop(lock);
        Ok(())
    }

    pub fn stats(&self) -> Result<Stats, VecDbError> {
        self.shared.ensure_open()?;
        let half = self.shared.writer_half();
        self.shared.ensure_open()?;
        let (log_bytes, records_since_snapshot) = match &half.mode {
            WriterMode::Active(state) => (
                state.log.current_end_offset(),
                state.mutations_since_snapshot,
            ),
            WriterMode::ReadOnly { log_bytes } => (*log_bytes, 0),
        };
        let st = self.shared.state_read();
        let live_count = st.arena.live_count();
        Ok(Stats {
            live_count,
            dead_count: st.total_records.saturating_sub(live_count as u64) as usize,
            dims: st.arena.dims(),
            storage: self.shared.storage,
            log_bytes,
            records_since_snapshot,
            approximate_memory_bytes: approximate_memory_bytes(&st, &self.shared.graph_read()),
        })
    }

    pub fn len(&self) -> Result<usize, VecDbError> {
        Ok(self.open_state()?.arena.live_count())
    }

    pub fn is_empty(&self) -> Result<bool, VecDbError> {
        Ok(self.open_state()?.arena.is_empty())
    }

    pub fn is_closed(&self) -> bool {
        self.shared.is_closed()
    }

    fn search_view(&self, approximate: bool) -> Result<SearchView<'_>, VecDbError> {
        self.shared.ensure_open()?;
        if approximate {
            build_pending_graph(&self.shared, usize::MAX);
        }
        let state = self.open_state()?;
        let graph = approximate.then(|| self.shared.graph_read());
        Ok(SearchView { state, graph })
    }

    fn open_state(&self) -> Result<RwLockReadGuard<'_, SearchState>, VecDbError> {
        self.shared.ensure_open()?;
        let st = self.shared.state_read();
        self.shared.ensure_open()?;
        Ok(st)
    }

    fn writable_half(&self) -> Result<MutexGuard<'_, WriterHalf>, VecDbError> {
        self.shared.ensure_open()?;
        if self.read_only {
            return Err(VecDbError::ReadOnly);
        }
        let half = self.shared.writer_half();
        self.shared.ensure_open()?;
        Ok(half)
    }
}

fn active_state(half: &mut WriterHalf) -> Result<&mut WriterState, VecDbError> {
    match &mut half.mode {
        WriterMode::Active(state) => Ok(state),
        WriterMode::ReadOnly { .. } => Err(VecDbError::ReadOnly),
    }
}

fn take_writer_state(half: &mut WriterHalf) -> Result<WriterState, VecDbError> {
    match std::mem::replace(&mut half.mode, WriterMode::ReadOnly { log_bytes: 0 }) {
        WriterMode::Active(state) => Ok(state),
        WriterMode::ReadOnly { log_bytes } => {
            half.mode = WriterMode::ReadOnly { log_bytes };
            Err(VecDbError::ReadOnly)
        }
    }
}

fn degenerate_distance_cut(params: &SearchParams) -> Result<bool, VecDbError> {
    if params.limit.is_none() && params.max_distance.is_none() {
        return Err(VecDbError::UnboundedSearch);
    }
    Ok(params
        .max_distance
        .is_some_and(|max_distance| !max_distance.is_finite() || max_distance < 0.0))
}

fn resolve_allowed_slots(
    state: &SearchState,
    allowed_keys: Option<&[String]>,
) -> Option<HashSet<u32>> {
    allowed_keys.map(|keys| {
        keys.iter()
            .filter_map(|key| state.arena.slot_of_key(key))
            .collect()
    })
}

fn resolve_keys<'k>(state: &SearchState, keys: &'k [String]) -> Vec<(&'k String, u32)> {
    keys.iter()
        .filter_map(|key| state.arena.slot_of_key(key).map(|slot| (key, slot)))
        .collect()
}

fn stored_search_in(
    view: &SearchView<'_>,
    resolved: Vec<(&String, u32)>,
    count: usize,
    max_distance: Option<f32>,
    exact: bool,
    allowed_slots: Option<HashSet<u32>>,
    mut visit: impl FnMut(&str, Vec<Match>),
) {
    let degenerate = max_distance.is_some_and(|distance| !distance.is_finite() || distance < 0.0);
    let params = SearchParams {
        limit: Some(count),
        max_distance: None,
        exact,
        allowed_keys: None,
    };
    for (key, slot) in resolved {
        if degenerate {
            visit(key, Vec::new());
            continue;
        }
        let mut matches = search_stored(
            view.graph(),
            &view.arena,
            slot,
            &params,
            allowed_slots.as_ref(),
        );
        if let Some(cap) = max_distance {
            let keep = matches.partition_point(|entry| entry.distance <= cap);
            matches.truncate(keep);
            matches.shrink_to_fit();
        }
        visit(key, matches);
    }
}

fn build_pending_graph(shared: &Shared, max_vectors: usize) -> usize {
    if shared.pending_graph_slots() == 0 {
        return 0;
    }
    let mut processed = 0;
    while processed < max_vectors {
        let st = shared.state_read();
        let mut graph = shared.graph_write();
        let pending = st.arena.slot_count().saturating_sub(graph.indexed_slots());
        if pending == 0 {
            break;
        }
        let step = pending.min(max_vectors - processed).min(GRAPH_BUILD_CHUNK);
        let end = graph.indexed_slots() + step;
        graph.index_slots_until(&st.arena, end);
        processed += step;
        shared.graph_unsaved.store(true, Ordering::Release);
    }
    processed
}

fn search_in_state(
    state: &SearchState,
    graph: &Graph,
    query: &[f32],
    params: &SearchParams,
    allowed_slots: Option<&HashSet<u32>>,
) -> Result<Vec<Match>, VecDbError> {
    let packed = state.arena.pack_query(query)?;
    Ok(graph_search(
        graph,
        &state.arena,
        &packed,
        params,
        allowed_slots,
    ))
}

fn close_live_instance(shared: &Arc<Shared>) -> Result<(), VecDbError> {
    let mut half = shared.writer_half();
    shared.ensure_open()?;
    let (lock, log) = match take_writer_state(&mut half) {
        Ok(WriterState { lock, log, .. }) => (lock, Some(log)),
        Err(VecDbError::ReadOnly) => (WriterLock::acquire(&shared.path)?, None),
        Err(error) => return Err(error),
    };
    let mut st = shared.state_write();
    shared.closed.store(true, Ordering::Release);
    drop(log);
    let removed = remove_data_files(&shared.path);
    if let Ok(empty) = VectorArena::with_storage(shared.dims, shared.storage) {
        st.arena = empty;
        st.attrs.reset();
        st.total_records = 0;
        st.live_log_bytes = 0;
        *shared.graph_write() = Graph::new();
    }
    drop(lock);
    if let Some(key) = &shared.registry_key
        && let Some(slot) = existing_path_slot(key)
    {
        let mut guard = lock_slot(&slot);
        if guard
            .live
            .as_ref()
            .is_some_and(|weak| std::ptr::eq(weak.as_ptr(), Arc::as_ptr(shared)))
        {
            guard.live = None;
        }
    }
    drop(st);
    drop(half);
    removed
}

fn apply_add(
    shared: &Shared,
    key: &str,
    vector: VectorPayload<'_>,
    attrs: &[Attribute],
) -> Result<(), VecDbError> {
    let mut st = shared.state_write();
    let SearchState {
        arena,
        attrs: attr_table,
        total_records,
        live_log_bytes,
        ..
    } = &mut *st;
    upsert_entry(arena, attr_table, live_log_bytes, key, vector, attrs)?;
    *total_records += 1;
    Ok(())
}

fn apply_remove(shared: &Shared, key: &str) {
    let mut st = shared.state_write();
    let SearchState {
        arena,
        attrs,
        live_log_bytes,
        ..
    } = &mut *st;
    remove_entry(arena, attrs, live_log_bytes, key);
    st.total_records += 1;
}

fn upsert_entry(
    arena: &mut VectorArena,
    attrs: &mut AttrTable,
    live_log_bytes: &mut u64,
    key: &str,
    vector: VectorPayload<'_>,
    new_attrs: &[Attribute],
) -> Result<UpsertOutcome, VecDbError> {
    let previous = arena.slot_of_key(key);
    let outcome = arena.upsert_payload(key, vector)?;
    if let Some(slot) = previous {
        *live_log_bytes -= add_record_len(
            key,
            arena.dims(),
            arena.storage_kind(),
            attrs.get(slot).unwrap_or(&[]),
        );
        attrs.clear(slot);
    }
    attrs.set(slot_of_outcome(outcome), new_attrs);
    *live_log_bytes += add_record_len(key, arena.dims(), arena.storage_kind(), new_attrs);
    Ok(outcome)
}

fn remove_entry(
    arena: &mut VectorArena,
    attrs: &mut AttrTable,
    live_log_bytes: &mut u64,
    key: &str,
) {
    if let Some(slot) = arena.remove(key) {
        *live_log_bytes -= add_record_len(
            key,
            arena.dims(),
            arena.storage_kind(),
            attrs.get(slot).unwrap_or(&[]),
        );
        attrs.clear(slot);
    }
}

fn apply_policy(
    shared: &Shared,
    half: &mut WriterHalf,
    count: usize,
    now: Instant,
) -> Result<(), VecDbError> {
    let (dead, retired, slots, live_count, live_record_bytes) = {
        let st = shared.state_read();
        (
            st.total_records
                .saturating_sub(st.arena.live_count() as u64),
            st.arena.dead_count(),
            st.arena.slot_count(),
            st.arena.live_count() as u64,
            st.live_log_bytes,
        )
    };
    let (quiet, mutations, log_bytes, live_log_bytes) = {
        let state = active_state(half)?;
        state.mutations_since_snapshot += count;
        let quiet = state
            .last_write
            .is_some_and(|previous| now.duration_since(previous) >= SNAPSHOT_QUIET_GAP);
        state.last_write = Some(now);
        (
            quiet,
            state.mutations_since_snapshot,
            state
                .log
                .current_end_offset()
                .saturating_sub(state.log.header_len()),
            live_record_bytes + live_count * state.log.record_overhead(),
        )
    };
    let retired_budget_reached = retired >= COMPACTION_MIN_RETIRED_VECTORS
        && (retired as u64).saturating_mul(COMPACTION_DEAD_RATIO) >= slots as u64;
    let log_budget_reached = dead >= COMPACTION_MIN_DEAD_RECORDS
        && log_bytes
            .saturating_sub(live_log_bytes)
            .saturating_mul(COMPACTION_DEAD_RATIO)
            >= log_bytes;
    if (retired_budget_reached || log_budget_reached) && dead >= half.compaction_retry_at_dead {
        match compact(shared, half) {
            Ok(()) => half.compaction_retry_at_dead = 0,
            Err(error) => {
                log::warn!("compaction of {} failed: {error}", shared.path.display());
                half.compaction_retry_at_dead = dead + COMPACTION_MIN_DEAD_RECORDS;
            }
        }
        return Ok(());
    }
    if (mutations >= SNAPSHOT_HARD_CAP || (mutations >= SNAPSHOT_QUIET_THRESHOLD && quiet))
        && let Err(error) = write_snapshot_now(shared, half)
    {
        log::warn!("snapshot of {} failed: {error}", shared.path.display());
    }
    Ok(())
}

fn write_snapshot_now(shared: &Shared, half: &mut WriterHalf) -> Result<(), VecDbError> {
    let state = active_state(half)?;
    {
        let graph = shared.graph_read();
        write_snapshot(
            state.log.path(),
            state.log.generation(),
            state.log.current_end_offset(),
            &graph,
            state.log.cipher(),
        )?;
        shared.graph_unsaved.store(false, Ordering::Release);
    }
    state.mutations_since_snapshot = 0;
    Ok(())
}

fn compact(shared: &Shared, half: &mut WriterHalf) -> Result<(), VecDbError> {
    active_state(half)?;
    let (mut temp_log, temp_path) = Log::create_temp_sibling(
        &shared.path,
        shared.dims,
        shared.storage,
        shared.cipher.as_ref(),
    )?;
    let staged = {
        let st = shared.state_read();
        stage_live_entries(&st, &mut temp_log)
    };
    if let Err(error) = staged {
        drop(temp_log);
        let _ = std::fs::remove_file(&temp_path);
        return Err(error);
    }
    let compacted_checkpoint = temp_log.checkpoint();
    if let Err(error) = temp_log.sync_all() {
        drop(temp_log);
        let _ = std::fs::remove_file(&temp_path);
        return Err(error);
    }
    drop(temp_log);
    let WriterState {
        lock,
        log,
        mutations_since_snapshot,
        last_write,
    } = take_writer_state(half)?;
    let old_checkpoint = log.checkpoint();
    drop(log);
    let promoted = promote_compacted_log(&temp_path, &shared.path);
    let (pending, expected_checkpoint) = if temp_path.exists() {
        let _ = std::fs::remove_file(&temp_path);
        (mutations_since_snapshot, old_checkpoint)
    } else {
        let mut st = shared.state_write();
        let SearchState {
            arena,
            attrs,
            total_records,
            ..
        } = &mut *st;
        if arena.dead_count() > 0 {
            attrs.repack(arena.live_slots());
            arena.compact_in_place();
            *shared.graph_write() = Graph::new();
        }
        *total_records = arena.live_count() as u64;
        (*total_records as usize, compacted_checkpoint)
    };
    let restored =
        restore_writer_mode(shared, half, lock, last_write, pending, expected_checkpoint);
    promoted?;
    restored?;
    write_snapshot_now(shared, half)
}

fn restore_writer_mode(
    shared: &Shared,
    half: &mut WriterHalf,
    lock: WriterLock,
    last_write: Option<Instant>,
    mutations_since_snapshot: usize,
    expected_checkpoint: LogCheckpoint,
) -> Result<(), VecDbError> {
    let restored = (|| {
        let file = open_writer_file(&shared.path, false)?;
        if file
            .metadata()
            .map_err(|source| VecDbError::io(&shared.path, source))?
            .len()
            < header_len(shared.cipher.as_ref()) as u64
        {
            return Err(VecDbError::Corrupt(
                "log header was truncated while the writer was closed".to_string(),
            ));
        }
        let mut log = Log::open(
            file,
            &shared.path,
            shared.dims,
            shared.storage,
            shared.cipher.as_ref(),
        )?;
        let mut pending = mutations_since_snapshot;
        if log.checkpoint() != expected_checkpoint {
            let replayed = replay(&mut log, shared.dims, ReplayMode::Writer)?;
            log.truncate_to(replayed.recoverable_end)?;
            pending = replayed.total_records as usize;
            let mut st = shared.state_write();
            *st = SearchState {
                arena: replayed.arena,
                attrs: replayed.attrs,
                total_records: replayed.total_records,
                live_log_bytes: replayed.live_log_bytes,
            };
            *shared.graph_write() = Graph::new();
            drop(st);
            half.compaction_retry_at_dead = 0;
        }
        Ok((log, pending))
    })();
    match restored {
        Ok((log, pending)) => {
            half.mode = WriterMode::Active(WriterState {
                lock,
                log,
                mutations_since_snapshot: pending,
                last_write,
            });
            Ok(())
        }
        Err(error) => {
            let log_bytes = std::fs::metadata(&shared.path)
                .map(|meta| meta.len())
                .unwrap_or(0);
            log::warn!(
                "degrading {} to read-only after failing to restore its writer: {error}",
                shared.path.display()
            );
            half.mode = WriterMode::ReadOnly { log_bytes };
            Err(error)
        }
    }
}

fn recover_after_failed_reset(
    shared: &Shared,
    half: &mut WriterHalf,
    lock: WriterLock,
    old_checkpoint: LogCheckpoint,
    old_pending: usize,
) {
    if restore_writer_mode(shared, half, lock, None, old_pending, old_checkpoint).is_ok() {
        return;
    }
    if let Ok(empty) = VectorArena::with_storage(shared.dims, shared.storage) {
        let mut st = shared.state_write();
        st.arena = empty;
        st.attrs.reset();
        st.total_records = 0;
        st.live_log_bytes = 0;
        *shared.graph_write() = Graph::new();
        half.compaction_retry_at_dead = 0;
    }
}

fn build_writer(
    path: &Path,
    registry_key: PathBuf,
    dims: usize,
    storage: StorageKind,
    cipher: Option<Cipher>,
) -> Result<Shared, VecDbError> {
    let lock = WriterLock::acquire(path)?;
    let mut log = if std::fs::metadata(path).is_ok() {
        open_existing_writer_log(path, dims, storage, cipher.as_ref())?
    } else {
        match Log::create(path, dims, storage, cipher.as_ref()) {
            Ok(created) => created,
            Err(VecDbError::Io { source, .. }) if source.kind() == ErrorKind::AlreadyExists => {
                open_existing_writer_log(path, dims, storage, cipher.as_ref())?
            }
            Err(error) => return Err(error),
        }
    };
    let storage = log.storage();
    remove_stale_temp_sibling(path)?;
    let snapshot_present = std::fs::metadata(snapshot_path(path)).is_ok();
    let replayed = replay(&mut log, dims, ReplayMode::Writer)?;
    if replayed.recoverable_end < log.current_end_offset() {
        log.truncate_to(replayed.recoverable_end)?;
    }
    let ReplayedState {
        arena,
        graph,
        attrs,
        total_records,
        live_log_bytes,
        tail_records,
        ..
    } = replayed;
    let (graph, unsnapshotted_records, snapshot_stale) = match graph {
        Some(graph) => (graph, tail_records, tail_records > 0),
        None => (
            Graph::new(),
            total_records,
            total_records > 0 || snapshot_present,
        ),
    };
    let mut mutations_since_snapshot = 0;
    if snapshot_stale
        && let Err(error) = write_snapshot(
            log.path(),
            log.generation(),
            log.current_end_offset(),
            &graph,
            log.cipher(),
        )
    {
        log::warn!(
            "continuing without an open-time snapshot for {}: {error}",
            path.display()
        );
        mutations_since_snapshot = (unsnapshotted_records as usize).max(1);
    }
    Ok(writer_shared(
        path,
        registry_key,
        dims,
        storage,
        WriterState {
            lock,
            log,
            mutations_since_snapshot,
            last_write: None,
        },
        SearchState {
            arena,
            attrs,
            total_records,
            live_log_bytes,
        },
        graph,
    ))
}

fn writer_shared(
    path: &Path,
    registry_key: PathBuf,
    dims: usize,
    storage: StorageKind,
    writer: WriterState,
    state: SearchState,
    graph: Graph,
) -> Shared {
    Shared {
        path: path.to_path_buf(),
        dims,
        storage,
        cipher: writer.log.cipher().cloned(),
        registry_key: Some(registry_key),
        closed: AtomicBool::new(false),
        graph_unsaved: AtomicBool::new(false),
        writer: Mutex::new(WriterHalf {
            compaction_retry_at_dead: 0,
            mode: WriterMode::Active(writer),
        }),
        state: RwLock::new(state),
        graph: RwLock::new(graph),
    }
}

fn build_read_only(
    path: &Path,
    dims: usize,
    storage: StorageKind,
    cipher: Option<Cipher>,
) -> Result<Shared, VecDbError> {
    let mut file = match File::open(path) {
        Ok(file) => file,
        Err(error) if error.kind() == ErrorKind::NotFound => {
            return empty_read_only(path, dims, storage, cipher);
        }
        Err(source) => return Err(VecDbError::io(path, source)),
    };
    let file_len = file
        .metadata()
        .map_err(|source| VecDbError::io(path, source))?
        .len();
    if !header_is_complete(&mut file, path, file_len, cipher.as_ref())? {
        return empty_read_only(path, dims, storage, cipher);
    }
    let mut log = Log::open(file, path, dims, storage, cipher.as_ref())?;
    let replayed = replay(&mut log, dims, ReplayMode::ReadOnly)?;
    drop(log);
    let ReplayedState {
        arena,
        graph,
        attrs,
        total_records,
        live_log_bytes,
        recoverable_end,
        ..
    } = replayed;
    Ok(read_only_shared(
        path,
        cipher,
        SearchState {
            arena,
            attrs,
            total_records,
            live_log_bytes,
        },
        graph.unwrap_or_else(Graph::new),
        recoverable_end,
    ))
}

fn empty_read_only(
    path: &Path,
    dims: usize,
    storage: StorageKind,
    cipher: Option<Cipher>,
) -> Result<Shared, VecDbError> {
    validate_log_dims(dims, storage, cipher.as_ref())?;
    Ok(read_only_shared(
        path,
        cipher,
        SearchState {
            arena: VectorArena::with_storage(dims, storage)?,
            attrs: AttrTable::default(),
            total_records: 0,
            live_log_bytes: 0,
        },
        Graph::new(),
        0,
    ))
}

fn read_only_shared(
    path: &Path,
    cipher: Option<Cipher>,
    state: SearchState,
    graph: Graph,
    log_bytes: u64,
) -> Shared {
    Shared {
        path: path.to_path_buf(),
        dims: state.arena.dims(),
        storage: state.arena.storage_kind(),
        cipher,
        registry_key: None,
        closed: AtomicBool::new(false),
        graph_unsaved: AtomicBool::new(false),
        writer: Mutex::new(WriterHalf {
            compaction_retry_at_dead: 0,
            mode: WriterMode::ReadOnly { log_bytes },
        }),
        state: RwLock::new(state),
        graph: RwLock::new(graph),
    }
}

fn approximate_memory_bytes(state: &SearchState, graph: &Graph) -> usize {
    let vector_bytes = state.arena.vector_memory_bytes();
    let key_bytes: usize = state
        .arena
        .live_slots()
        .filter_map(|slot| state.arena.key_of_slot(slot))
        .map(|key| KEY_TABLE_COPIES * (key.len() + KEY_ENTRY_OVERHEAD_BYTES))
        .sum();
    let graph_bytes = graph.memory_bytes();
    let retired_key_slots = state.arena.dead_count() * size_of::<Box<str>>();
    vector_bytes + key_bytes + retired_key_slots + graph_bytes + state.attrs.memory_bytes()
}

struct ReplayedState {
    arena: VectorArena,
    graph: Option<Graph>,
    attrs: AttrTable,
    total_records: u64,
    live_log_bytes: u64,
    recoverable_end: u64,
    tail_records: u64,
}

enum ReplayMode {
    Writer,
    ReadOnly,
}

fn replay(log: &mut Log, dims: usize, mode: ReplayMode) -> Result<ReplayedState, VecDbError> {
    let mut snapshot = load_snapshot(log.path(), log.generation(), log.cipher());
    if let Some(loaded) = &snapshot
        && loaded.covered_log_offset > log.current_end_offset()
    {
        match mode {
            ReplayMode::Writer => {}
            ReplayMode::ReadOnly => log.extend_end_offset_to(loaded.covered_log_offset)?,
        }
        if loaded.covered_log_offset > log.current_end_offset() {
            return Err(VecDbError::Corrupt(format!(
                "{}: snapshot covers {} bytes but the log is only {} bytes; preserving the file",
                log.path().display(),
                loaded.covered_log_offset,
                log.current_end_offset()
            )));
        }
    }
    let snapshot_covered = snapshot.as_ref().map(|loaded| loaded.covered_log_offset);
    let covered = snapshot_covered.unwrap_or(u64::MAX);
    let path = log.path().to_path_buf();
    let mut arena = VectorArena::with_storage(dims, log.storage())?;
    let mut attrs = AttrTable::default();
    let mut graph: Option<Graph> = None;
    let mut tail_records = 0u64;
    let mut total_records = 0u64;
    let mut live_log_bytes = 0u64;
    let recoverable_end;
    {
        let mut scanner = log.scan()?;
        while let Some((record, offset)) = scanner.next_record()? {
            total_records += 1;
            if offset >= covered {
                attach_snapshot_graph(&mut graph, &mut snapshot, &arena, &path);
                tail_records += 1;
            }
            match record {
                LogRecord::Add {
                    key,
                    vector,
                    attrs: record_attrs,
                } => {
                    upsert_entry(
                        &mut arena,
                        &mut attrs,
                        &mut live_log_bytes,
                        &key,
                        vector.as_payload(),
                        &record_attrs,
                    )?;
                }
                LogRecord::Tombstone { key } => {
                    remove_entry(&mut arena, &mut attrs, &mut live_log_bytes, &key);
                }
            }
        }
        recoverable_end = scanner.recoverable_end();
    }
    let physical_end = log.current_end_offset();
    if recoverable_end < physical_end {
        if let Some(snapshot_covered) = snapshot_covered
            && snapshot_covered > recoverable_end
        {
            return Err(VecDbError::Corrupt(format!(
                "{}: log unreadable past offset {recoverable_end}, but its snapshot covers {snapshot_covered} of {physical_end} bytes; preserving the file",
                log.path().display()
            )));
        }
        if log.tail_contains_valid_record(recoverable_end)? {
            return Err(VecDbError::Corrupt(format!(
                "{}: log unreadable at offset {recoverable_end} despite intact records before the end at {physical_end}; preserving the file",
                log.path().display()
            )));
        }
    }
    if covered <= recoverable_end {
        attach_snapshot_graph(&mut graph, &mut snapshot, &arena, &path);
    }
    Ok(ReplayedState {
        arena,
        graph,
        attrs,
        total_records,
        live_log_bytes,
        recoverable_end,
        tail_records,
    })
}

fn attach_snapshot_graph(
    graph: &mut Option<Graph>,
    snapshot: &mut Option<LoadedSnapshot>,
    arena: &VectorArena,
    path: &Path,
) {
    let Some(loaded) = snapshot.take() else {
        return;
    };
    match Graph::from_parts(
        loaded.entry_point,
        loaded.parts,
        arena.slot_count(),
        loaded.insert_ordinal,
    ) {
        Ok(mut attached) => {
            attached.resume_from_first_unindexed(arena);
            *graph = Some(attached);
        }
        Err(error) => {
            log::debug!("discarding snapshot for {}: {error}", path.display());
        }
    }
}

fn ensure_finite(key: &str, vector: &[f32]) -> Result<(), VecDbError> {
    if let Some(index) = vector.iter().position(|value| !value.is_finite()) {
        return Err(VecDbError::InvalidVector(format!(
            "component {index} of the vector for key {key:?} is not finite"
        )));
    }
    Ok(())
}

fn open_existing_writer_log(
    path: &Path,
    dims: usize,
    storage: StorageKind,
    cipher: Option<&Cipher>,
) -> Result<Log, VecDbError> {
    let file = open_writer_file(path, false)?;
    Log::open(file, path, dims, storage, cipher)
}

fn promote_compacted_log(temp_path: &Path, path: &Path) -> Result<(), VecDbError> {
    std::fs::rename(temp_path, path).map_err(|source| VecDbError::io(temp_path, source))?;
    sync_parent_dir(path)
}

fn remove_data_files(path: &Path) -> Result<(), VecDbError> {
    remove_if_present(path)?;
    remove_snapshot(path)?;
    remove_stale_temp_sibling(path)?;
    sync_parent_dir(path)
}

fn stage_live_entries(source: &SearchState, log: &mut Log) -> Result<(), VecDbError> {
    let mut batch: Vec<(String, StoredVector, Vec<Attribute>)> =
        Vec::with_capacity(COMPACTION_BATCH_SIZE);
    for slot in source.arena.live_slots() {
        let Some(key) = source.arena.key_of_slot(slot) else {
            continue;
        };
        batch.push((
            key.to_string(),
            source.arena.stored_vector(slot),
            source
                .attrs
                .get(slot)
                .map(<[Attribute]>::to_vec)
                .unwrap_or_default(),
        ));
        if batch.len() == COMPACTION_BATCH_SIZE {
            flush_stage_batch(&mut batch, log)?;
        }
    }
    flush_stage_batch(&mut batch, log)
}

fn flush_stage_batch(
    batch: &mut Vec<(String, StoredVector, Vec<Attribute>)>,
    log: &mut Log,
) -> Result<(), VecDbError> {
    if batch.is_empty() {
        return Ok(());
    }
    let records: Vec<LogEntry<'_>> = batch
        .iter()
        .map(|(key, vector, attrs)| LogEntry::Add {
            key,
            vector: vector.as_payload(),
            attrs,
        })
        .collect();
    log.append_unsynced_for_staging(&records)?;
    batch.clear();
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::sync::Barrier;
    use std::thread;

    use tempfile::TempDir;

    use super::super::EncryptionMismatch;
    use super::super::crc::crc32;
    use super::super::kernel::splitmix64;
    use super::super::lock::lock_path;
    use super::super::log::{ENCODE_FLUSH_BYTES, HEADER_LEN, SEALED_HEADER_LEN};
    use super::super::test_support;
    use super::*;

    const DIMS: usize = 16;
    const ADD_RECORD_LEN: u64 = 3 + 5 + (DIMS as u64) * 4 + 1 + 4;
    const TOMBSTONE_RECORD_LEN: u64 = 3 + 5 + 4;

    #[test]
    fn unchanged_writes_preserve_the_log_graph_and_snapshot() {
        for storage in [StorageKind::F32, StorageKind::I8] {
            let dir = TempDir::new().unwrap();
            let path = dir.path().join("db");
            let db = VecDb::open(&path, 32, Some(storage)).unwrap();
            let vector = seeded_unit_vector(1, 32);
            let attrs = sample_attrs(7);
            db.add_with_attrs("key", &vector, &attrs).unwrap();
            db.flush().unwrap();
            let before = db.stats().unwrap();
            let snapshot = fs::read(snapshot_path(&path)).unwrap();
            db.add_with_attrs("key", &vector, &attrs).unwrap();
            db.bulk_add_with_attrs(
                &["key".into(), "key".into()],
                &[vector.clone(), vector.clone()],
                &[Some(attrs.clone()), Some(attrs)],
            )
            .unwrap();
            db.flush().unwrap();
            assert_eq!(db.stats().unwrap(), before);
            assert_eq!(fs::read(snapshot_path(&path)).unwrap(), snapshot);
            let invalid = vec![attr("", AttrValue::Bool(true))];
            assert!(matches!(
                db.add_with_attrs("key", &vector, &invalid),
                Err(VecDbError::InvalidAttributes(_))
            ));
            assert_eq!(db.stats().unwrap(), before);
        }
    }

    #[test]
    fn unchanged_i8_payloads_skip_writes_but_scale_changes_append_versions() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = VecDb::open(&path, 32, Some(StorageKind::I8)).unwrap();
        let mut vector = vec![0.0; 32];
        vector[0] = 1.0;
        vector[1] = 0.1;
        db.add("key", &vector).unwrap();
        let before = db.stats().unwrap();
        vector[1] += 0.00001;
        db.add("key", &vector).unwrap();
        assert_eq!(db.stats().unwrap(), before);
        let previous = db.shared.state_read().arena.stored_vector(0);
        for value in &mut vector {
            *value *= 2.0;
        }
        db.add("key", &vector).unwrap();
        let state = db.shared.state_read();
        assert_eq!(state.arena.slot_of_key("key"), Some(1));
        assert_eq!(state.arena.stored_vector(0), previous);
        assert_ne!(state.arena.stored_vector(1), previous);
    }

    #[test]
    fn repeated_equivalent_vectors_remain_searchable_across_replay() {
        for storage in [StorageKind::F32, StorageKind::I8] {
            let dir = TempDir::new().unwrap();
            let path = dir.path().join("db");
            let replay_path = dir.path().join("replay");
            let db = VecDb::open(&path, 32, Some(storage)).unwrap();
            let keys: Vec<_> = (0..3000).map(|index| format!("key-{index}")).collect();
            let vectors: Vec<_> = (1..=3000)
                .map(|index| seeded_unit_vector(index, 32))
                .collect();
            db.bulk_add(&keys, &vectors).unwrap();
            for round in 0..48 {
                let scale = if round % 2 == 0 { 2.0 } else { 1.0 };
                for (key, vector) in keys.iter().zip(&vectors).take(3) {
                    let scaled: Vec<_> = vector.iter().map(|value| value * scale).collect();
                    db.add(key, &scaled).unwrap();
                }
                if round == 23 {
                    db.flush().unwrap();
                }
            }
            let verify = |db: &VecDb| {
                for key in keys.iter().take(3) {
                    let query = db.get(key).unwrap().unwrap();
                    let nearest = db.search(&query, &limit_params(1)).unwrap();
                    assert_eq!(nearest[0].key, *key, "storage={storage:?}");
                    let nearby = db
                        .search(
                            &query,
                            &SearchParams {
                                max_distance: Some(0.2),
                                ..SearchParams::default()
                            },
                        )
                        .unwrap();
                    assert!(
                        nearby.iter().any(|hit| hit.key == *key),
                        "storage={storage:?}, key={key}",
                    );
                }
                let state = db.shared.state_read();
                assert_eq!(state.arena.dead_count(), 144);
                assert_eq!(state.arena.live_count(), 3000);
                assert_eq!(db.shared.graph_read().insert_ordinal(), 3000);
            };
            verify(&db);
            fs::copy(&path, &replay_path).unwrap();
            fs::copy(snapshot_path(&path), snapshot_path(&replay_path)).unwrap();
            let read_only = VecDb::open_read_only(&replay_path, 32, Some(storage)).unwrap();
            verify(&read_only);
            test_support::assert_identical_graphs(
                &db.shared.graph_read(),
                &read_only.shared.graph_read(),
            );
            drop(read_only);
            let replayed = VecDb::open(&replay_path, 32, Some(storage)).unwrap();
            verify(&replayed);
            test_support::assert_identical_graphs(
                &db.shared.graph_read(),
                &replayed.shared.graph_read(),
            );
            db.flush().unwrap();
            drop(db);
            let reopened = VecDb::open(&path, 32, Some(storage)).unwrap();
            verify(&reopened);
            test_support::assert_identical_graphs(
                &reopened.shared.graph_read(),
                &replayed.shared.graph_read(),
            );
        }
    }

    #[test]
    fn f32_replacement_preserves_distinct_stored_bits() {
        let dir = TempDir::new().unwrap();
        let db = open_writer(&dir.path().join("db"));
        let mut vector = basis_vector(0);
        db.add("key", &vector).unwrap();
        vector[1] = -0.0;
        db.add("key", &vector).unwrap();
        let state = db.shared.state_read();
        assert_eq!(state.arena.slot_of_key("key"), Some(1));
        assert_eq!(state.arena.vector_values(0)[1].to_bits(), 0.0f32.to_bits());
        assert_eq!(
            state.arena.vector_values(1)[1].to_bits(),
            (-0.0f32).to_bits()
        );
    }

    #[test]
    fn batch_noops_follow_prior_entries_and_replay_the_same_versions() {
        for storage in [StorageKind::F32, StorageKind::I8] {
            let dir = TempDir::new().unwrap();
            let path = dir.path().join("db");
            let db = VecDb::open(&path, 32, Some(storage)).unwrap();
            let first = seeded_unit_vector(1, 32);
            let second = seeded_unit_vector(2, 32);
            let attrs = sample_attrs(7);
            db.add("key", &first).unwrap();
            db.flush().unwrap();
            db.bulk_add_with_attrs(
                &vec!["key".to_string(); 5],
                &[first.clone(), first.clone(), second, first.clone(), first],
                &[None, Some(attrs), None, None, None],
            )
            .unwrap();
            let verify = |db: &VecDb| {
                db.build_pending_graph(usize::MAX).unwrap();
                let state = db.shared.state_read();
                assert_eq!(state.total_records, 4);
                assert_eq!(state.arena.slot_of_key("key"), Some(2));
                assert_eq!(state.arena.dead_count(), 2);
                assert_eq!(db.shared.graph_read().insert_ordinal(), 1);
                assert_eq!(
                    state.live_log_bytes,
                    add_record_len("key", 32, storage, &[])
                );
                assert!(state.attrs.get(0).is_none());
                assert!(state.attrs.get(1).is_none());
                assert!(state.attrs.get(2).is_none());
            };
            verify(&db);
            drop(db);
            let reopened = VecDb::open(&path, 32, Some(storage)).unwrap();
            verify(&reopened);
            drop(reopened);
            let read_only = VecDb::open_read_only(&path, 32, Some(storage)).unwrap();
            verify(&read_only);
        }
    }

    #[test]
    fn attribute_only_compaction_preserves_graph_slots_and_levels() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        let entries = bulk_entries(0, 100, 733);
        bulk_add(&db, &entries).unwrap();
        db.build_pending_graph(usize::MAX).unwrap();
        let generation = generation_of(&path);
        let loaded = load_snapshot(&path, generation, None).unwrap();
        let graph = Graph::from_parts(loaded.entry_point, loaded.parts, 100, loaded.insert_ordinal)
            .unwrap();
        for (index, (key, vector)) in entries.iter().take(64).enumerate() {
            db.add_with_attrs(key, vector, &sample_attrs(index as i64))
                .unwrap();
        }
        assert_ne!(generation_of(&path), generation);
        let state = db.shared.state_read();
        assert_eq!(state.arena.dead_count(), 0);
        assert_eq!(state.total_records, 100);
        assert_eq!(db.shared.graph_read().insert_ordinal(), 100);
        test_support::assert_identical_graphs(&graph, &db.shared.graph_read());
        for (index, (key, _)) in entries.iter().enumerate() {
            assert_eq!(state.arena.slot_of_key(key), Some(index as u32));
        }
        drop(state);
        let compacted_bytes = db.stats().unwrap().log_bytes - HEADER_LEN as u64;
        assert_eq!(db.shared.state_read().live_log_bytes, compacted_bytes);
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.shared.state_read().live_log_bytes, compacted_bytes);
        assert_eq!(
            reopened.get_attrs("key-63").unwrap(),
            Some(sample_attrs(63))
        );
    }

    #[test]
    fn maintenance_accounts_for_log_bytes_and_retired_slots_separately() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        let (keys, vectors): (Vec<_>, Vec<_>) = bulk_entries(0, 1000, 888).into_iter().unzip();
        let large_attrs = vec![attr("padding", AttrValue::Str("x".repeat(1024)))];
        let attrs: Vec<_> = (0..1000)
            .map(|index| (index >= 200).then(|| large_attrs.clone()))
            .collect();
        db.bulk_add_with_attrs(&keys, &vectors, &attrs).unwrap();
        let generation = generation_of(&path);
        let small_attrs = vec![Some(vec![attr("flag", AttrValue::Bool(true))]); 112];
        db.bulk_add_with_attrs(&keys[..112], &vectors[..112], &small_attrs)
            .unwrap();
        assert_eq!(generation_of(&path), generation);
        assert_eq!(db.stats().unwrap().dead_count, 112);
        assert_eq!(db.shared.state_read().arena.dead_count(), 0);
        db.bulk_remove(&keys[..99]).unwrap();
        assert_eq!(generation_of(&path), generation);
        assert_eq!(db.shared.state_read().arena.dead_count(), 99);
        db.remove(&keys[99]).unwrap();
        assert_ne!(generation_of(&path), generation);
        assert_eq!(db.shared.state_read().arena.dead_count(), 0);
        assert_eq!(db.stats().unwrap().dead_count, 0);
        assert_eq!(db.len().unwrap(), 900);
    }

    fn churn_vectors(clusters: usize) -> (Vec<String>, Vec<Vec<f32>>) {
        let mut seed = 2;
        let keys = (0..3000).map(|index| format!("key-{index}")).collect();
        let vectors = (0..3000)
            .map(|index| {
                let mut vector: Vec<_> = (0..32)
                    .map(|_| {
                        ((splitmix64(&mut seed) >> 40) as f32 / (1u64 << 24) as f32 * 2.0 - 1.0)
                            * 0.01
                    })
                    .collect();
                vector[index % clusters] += 1.0;
                let norm = vector.iter().map(|v| v * v).sum::<f32>().sqrt();
                for value in &mut vector {
                    *value /= norm;
                }
                vector
            })
            .collect();
        (keys, vectors)
    }

    fn assert_cluster_recall(db: &VecDb, vectors: &[Vec<f32>], survivors: &[usize]) {
        let approx = limit_params(10);
        let exact = SearchParams {
            exact: true,
            ..approx.clone()
        };
        let range = SearchParams {
            max_distance: Some(0.01),
            ..SearchParams::default()
        };
        let exact_range = SearchParams {
            exact: true,
            ..range.clone()
        };
        for &index in survivors {
            assert_eq!(
                db.search(&vectors[index], &approx).unwrap(),
                db.search(&vectors[index], &exact).unwrap()
            );
            assert_eq!(
                db.search(&vectors[index], &range).unwrap(),
                db.search(&vectors[index], &exact_range).unwrap()
            );
        }
    }

    #[test]
    fn concentrated_changes_preserve_recall_before_compaction_and_across_reopen() {
        for storage in [StorageKind::F32, StorageKind::I8] {
            for delete_first in [false, true] {
                let clusters = if delete_first { 20 } else { 10 };
                let victims = if delete_first { 140 } else { 270 };
                let (keys, vectors) = churn_vectors(clusters);
                let dir = TempDir::new().unwrap();
                let path = dir.path().join("db");
                let db = VecDb::open(&path, 32, Some(storage)).unwrap();
                db.bulk_add(&keys, &vectors).unwrap();
                db.flush().unwrap();
                let survivors: Vec<_> = (victims * clusters..3000).step_by(clusters).collect();
                assert_cluster_recall(&db, &vectors, &survivors);
                let changed_keys: Vec<_> = (0..victims)
                    .map(|index| keys[index * clusters].clone())
                    .collect();
                let changed_vectors: Vec<_> = (0..victims)
                    .map(|index| vectors[index * clusters + 1].clone())
                    .collect();
                let unchanged_vectors: Vec<_> = (0..victims)
                    .map(|index| vectors[index * clusters].clone())
                    .collect();
                let before = db.stats().unwrap();
                db.bulk_add(&changed_keys, &unchanged_vectors).unwrap();
                assert_eq!(db.stats().unwrap(), before);
                let all = SearchParams {
                    max_distance: Some(2.5),
                    ..SearchParams::default()
                };
                assert_eq!(db.search(&vectors[survivors[0]], &all).unwrap().len(), 3000);
                if delete_first {
                    db.bulk_remove(&changed_keys).unwrap();
                    assert_cluster_recall(&db, &vectors, &survivors);
                }
                db.bulk_add(&changed_keys, &changed_vectors).unwrap();
                assert_eq!(db.shared.state_read().arena.dead_count(), victims);
                assert_cluster_recall(&db, &vectors, &survivors);
                let stored_keys: Vec<_> =
                    survivors.iter().map(|&index| keys[index].clone()).collect();
                let stored_before = db
                    .bulk_search_stored(&stored_keys, 10, None, false, false)
                    .unwrap();
                assert_eq!(
                    stored_before,
                    db.bulk_search_stored(&stored_keys, 10, None, true, false)
                        .unwrap()
                );
                db.flush().unwrap();
                drop(db);
                let reopened = VecDb::open(&path, 32, Some(storage)).unwrap();
                assert_cluster_recall(&reopened, &vectors, &survivors);
                assert_eq!(
                    reopened
                        .bulk_search_stored(&stored_keys, 10, None, false, false)
                        .unwrap(),
                    stored_before
                );
                reopened.flush().unwrap();
                drop(reopened);
                let reopened = VecDb::open(&path, 32, Some(storage)).unwrap();
                assert_cluster_recall(&reopened, &vectors, &survivors);
                let exact = SearchParams {
                    exact: true,
                    ..limit_params(10)
                };
                let queries: Vec<_> = survivors
                    .iter()
                    .map(|&index| vectors[index].clone())
                    .collect();
                let truth = reopened.bulk_search(&queries, &exact).unwrap();
                compact(&reopened.shared, &mut reopened.shared.writer_half()).unwrap();
                assert_eq!(reopened.shared.state_read().arena.dead_count(), 0);
                assert_eq!(reopened.bulk_search(&queries, &exact).unwrap(), truth);
                let fresh_path = dir.path().join("fresh");
                fs::copy(&path, &fresh_path).unwrap();
                let fresh = VecDb::open(&fresh_path, 32, Some(storage)).unwrap();
                assert_eq!(
                    reopened.bulk_search(&queries, &limit_params(10)).unwrap(),
                    fresh.bulk_search(&queries, &limit_params(10)).unwrap()
                );
            }
        }
    }

    #[test]
    fn omitted_storage_requires_i8_for_creation_and_every_reopen() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("index");
        let reader = VecDb::open_read_only(&path, 32, None).unwrap();
        assert_eq!(reader.stats().unwrap().storage, StorageKind::I8);
        assert!(!path.exists());
        drop(reader);
        let db = VecDb::open(&path, 32, None).unwrap();
        db.add("kept", &seeded_unit_vector(1, 32)).unwrap();
        db.flush().unwrap();
        let verify = || {
            for open in [VecDb::open, VecDb::open_read_only] {
                let reopened = open(&path, 32, None).unwrap();
                assert_eq!(reopened.stats().unwrap().storage, StorageKind::I8);
                assert!(reopened.contains("kept").unwrap());
            }
        };
        verify();
        drop(db);
        verify();
        let f32_path = dir.path().join("f32");
        let db = VecDb::open(&f32_path, 32, Some(StorageKind::F32)).unwrap();
        let reject = || {
            let before = fs::read(&f32_path).unwrap();
            for open in [VecDb::open, VecDb::open_read_only] {
                assert!(matches!(
                    open(&f32_path, 32, None),
                    Err(VecDbError::StorageMismatch {
                        expected: StorageKind::I8,
                        actual: StorageKind::F32
                    })
                ));
            }
            assert_eq!(fs::read(&f32_path).unwrap(), before);
        };
        reject();
        drop(db);
        reject();
        let path = dir.path().join("invalid");
        for open in [VecDb::open, VecDb::open_read_only] {
            assert!(matches!(
                open(&path, 8, None),
                Err(VecDbError::InvalidDimensions {
                    dims: 8,
                    storage: StorageKind::I8,
                    ..
                })
            ));
            assert!(!path.exists());
        }
    }

    #[test]
    fn explicit_configuration_is_verified_on_live_and_disk_opens() {
        let dir = TempDir::new().unwrap();
        for storage in [StorageKind::F32, StorageKind::I8] {
            let path = dir.path().join(storage.to_string());
            let other_storage = match storage {
                StorageKind::F32 => StorageKind::I8,
                StorageKind::I8 => StorageKind::F32,
            };
            let db = VecDb::open(&path, 32, Some(storage)).unwrap();
            db.add("kept", &seeded_unit_vector(1, 32)).unwrap();
            db.flush().unwrap();
            let verify = |live: Option<&VecDb>| {
                let before = fs::read(&path).unwrap();
                let snapshot_before = fs::read(snapshot_path(&path)).unwrap();
                for open in [VecDb::open, VecDb::open_read_only] {
                    assert!(matches!(open(&path, 32, Some(other_storage)),
                        Err(VecDbError::StorageMismatch { expected, actual })
                            if expected == other_storage && actual == storage));
                    assert!(matches!(
                        open(&path, 64, Some(storage)),
                        Err(VecDbError::DimensionMismatch {
                            expected: 64,
                            actual: 32
                        })
                    ));
                    assert_eq!(fs::read(&path).unwrap(), before);
                    assert_eq!(fs::read(snapshot_path(&path)).unwrap(), snapshot_before);
                    let reopened = open(&path, 32, Some(storage)).unwrap();
                    assert_eq!(reopened.stats().unwrap().storage, storage);
                    assert!(reopened.contains("kept").unwrap());
                    if let Some(live) = live {
                        assert!(Arc::ptr_eq(&live.shared, &reopened.shared));
                    }
                }
            };
            verify(Some(&db));
            drop(db);
            verify(None);
        }
    }

    #[test]
    fn missing_and_incomplete_indexes_use_the_explicit_configuration() {
        let dir = TempDir::new().unwrap();
        for storage in [StorageKind::F32, StorageKind::I8] {
            for incomplete in [false, true] {
                let path = dir.path().join(format!("{storage}-{incomplete}"));
                let dims = storage.lane_width();
                if incomplete {
                    fs::write(&path, [1, 2, 3]).unwrap();
                }
                let reader = VecDb::open_read_only(&path, dims, Some(storage)).unwrap();
                let stats = reader.stats().unwrap();
                assert_eq!(stats.dims, dims);
                assert_eq!(stats.storage, storage);
                assert!(reader.is_empty().unwrap());
                assert!(matches!(
                    reader.add("no", &seeded_unit_vector(1, dims)),
                    Err(VecDbError::ReadOnly)
                ));
                if incomplete {
                    assert_eq!(fs::read(&path).unwrap(), [1, 2, 3]);
                } else {
                    assert!(!path.exists());
                }
                drop(reader);
                let writer = VecDb::open(&path, dims, Some(storage)).unwrap();
                assert_eq!(writer.stats().unwrap().storage, storage);
                writer.add("kept", &seeded_unit_vector(1, dims)).unwrap();
                drop(writer);
                let reopened = VecDb::open_read_only(&path, dims, Some(storage)).unwrap();
                assert!(reopened.contains("kept").unwrap());
                assert_eq!(reopened.stats().unwrap().storage, storage);
            }
        }
        for open in [VecDb::open, VecDb::open_read_only] {
            let path = dir.path().join("invalid");
            assert!(matches!(
                open(&path, 8, Some(StorageKind::I8)),
                Err(VecDbError::InvalidDimensions {
                    dims: 8,
                    storage: StorageKind::I8,
                    ..
                })
            ));
            assert!(!path.exists());
        }
    }

    #[test]
    fn cosine_scores_unnormalized_vectors_in_every_search_path() {
        let dir = TempDir::new().unwrap();
        for storage in [StorageKind::F32, StorageKind::I8] {
            let db = VecDb::open(&dir.path().join(storage.to_string()), 32, Some(storage)).unwrap();
            let vector = |x, y| {
                let mut values = vec![0.0; 32];
                values[0] = x;
                values[1] = y;
                values
            };
            db.add("aligned", &vector(2.0, 0.0)).unwrap();
            db.add("angled", &vector(30.0, 40.0)).unwrap();
            db.add("orthogonal", &vector(0.0, 3.0)).unwrap();
            db.add("opposite", &vector(-4.0, 0.0)).unwrap();
            db.add("zero", &vector(0.0, 0.0)).unwrap();
            for exact in [false, true] {
                let params = SearchParams {
                    limit: Some(5),
                    exact,
                    ..Default::default()
                };
                for scale in [0.125, 1.0, 100.0] {
                    let query = vector(scale, 0.0);
                    let matches = db.search(&query, &params).unwrap();
                    assert_eq!(matches[0].key, "aligned");
                    for (key, distance) in [
                        ("aligned", 0.0),
                        ("angled", 0.4),
                        ("orthogonal", 1.0),
                        ("opposite", 2.0),
                        ("zero", 1.0),
                    ] {
                        let found = matches.iter().find(|found| found.key == key).unwrap();
                        assert!(
                            (found.distance - distance).abs() < 0.005,
                            "{storage}: {found:?}"
                        );
                    }
                    assert_eq!(
                        db.bulk_search(&[query.clone(), query.clone()], &params)
                            .unwrap(),
                        vec![matches.clone(), matches]
                    );
                    for limit in [None, Some(5)] {
                        let filtered = SearchParams {
                            limit,
                            max_distance: Some(0.5),
                            exact,
                            allowed_keys: Some(vec!["angled".into(), "orthogonal".into()]),
                        };
                        let matches = db.search(&query, &filtered).unwrap();
                        assert_eq!(matches.len(), 1);
                        assert_eq!(matches[0].key, "angled");
                        let threshold = SearchParams {
                            allowed_keys: None,
                            ..filtered
                        };
                        assert_eq!(db.search(&query, &threshold).unwrap().len(), 2);
                    }
                }
                let stored = db
                    .bulk_search_stored(&["aligned".into()], 4, Some(0.5), exact, false)
                    .unwrap();
                assert_eq!(stored[0].matches.len(), 1);
                assert_eq!(stored[0].matches[0].key, "angled");
                assert!((stored[0].matches[0].distance - 0.4).abs() < 0.005);
                assert!(
                    db.search(&vector(0.0, 0.0), &params)
                        .unwrap()
                        .iter()
                        .all(|found| found.distance == 1.0)
                );
            }
            assert_eq!(db.get("aligned").unwrap().unwrap(), vector(2.0, 0.0));
        }
    }

    #[test]
    fn cosine_scores_survive_replacement_compaction_snapshot_replay_and_reset() {
        let dir = TempDir::new().unwrap();
        for storage in [StorageKind::F32, StorageKind::I8] {
            let path = dir.path().join(storage.to_string());
            let db = VecDb::open(&path, 32, Some(storage)).unwrap();
            let mut vector = vec![0.0; 32];
            vector[0] = 1.0;
            db.add("removed", &vector).unwrap();
            db.add("kept", &vector).unwrap();
            db.remove("removed").unwrap();
            vector[0] = 0.0;
            vector[1] = 1.0;
            db.add("kept", &vector).unwrap();
            let mut recycled = vec![0.0; 32];
            recycled[2] = 1.0;
            db.add("recycled", &recycled).unwrap();
            db.remove("recycled").unwrap();
            compact(&db.shared, &mut db.shared.writer_half()).unwrap();
            db.flush().unwrap();
            let query = scaled(&vector, 2.0);
            let assert_score = |db: &VecDb| {
                for exact in [false, true] {
                    let found = db
                        .search(
                            &query,
                            &SearchParams {
                                limit: Some(1),
                                exact,
                                ..Default::default()
                            },
                        )
                        .unwrap();
                    assert_eq!(found[0].key, "kept");
                    assert!(found[0].distance.abs() < 1.0e-5);
                }
            };
            assert_score(&db);
            drop(db);
            for snapshot in [true, false] {
                if !snapshot {
                    remove_snapshot(&path).unwrap();
                }
                assert_score(&VecDb::open_read_only(&path, 32, Some(storage)).unwrap());
                assert_score(&VecDb::open(&path, 32, Some(storage)).unwrap());
            }
            let db = VecDb::open(&path, 32, Some(storage)).unwrap();
            db.reset().unwrap();
            db.add("kept", &vector).unwrap();
            assert_score(&db);
            drop(db);
            assert_score(&VecDb::open(&path, 32, Some(storage)).unwrap());
        }
    }

    #[test]
    fn cosine_f32_handles_extreme_finite_magnitudes() {
        let dir = TempDir::new().unwrap();
        let db = VecDb::open(&dir.path().join("db"), 8, Some(StorageKind::F32)).unwrap();
        for magnitude in [f32::MAX, f32::MIN_POSITIVE, f32::from_bits(1)] {
            let vector = vec![magnitude; 8];
            db.add("same", &vector).unwrap();
            db.add("opposite", &[-magnitude; 8]).unwrap();
            let found = db
                .search(
                    &vector,
                    &SearchParams {
                        limit: Some(2),
                        exact: true,
                        ..Default::default()
                    },
                )
                .unwrap();
            assert_eq!(found[0].key, "same");
            assert!(found[0].distance.abs() < 1.0e-6);
            assert_eq!(found[1].distance, 2.0);
        }
    }

    fn seeded_unit_vector(seed: u64, dims: usize) -> Vec<f32> {
        let mut state = seed;
        let mut values: Vec<f32> = (0..dims)
            .map(|_| {
                let unit = (splitmix64(&mut state) >> 40) as f32 / (1u64 << 24) as f32;
                unit * 2.0 - 1.0
            })
            .collect();
        let norm = values.iter().map(|value| value * value).sum::<f32>().sqrt();
        for value in &mut values {
            *value /= norm;
        }
        values
    }

    fn basis_vector(axis: usize) -> Vec<f32> {
        let mut values = vec![0.0; DIMS];
        values[axis] = 1.0;
        values
    }

    fn scaled(values: &[f32], factor: f32) -> Vec<f32> {
        values.iter().map(|value| value * factor).collect()
    }

    fn negated(values: &[f32]) -> Vec<f32> {
        values.iter().map(|value| -value).collect()
    }

    fn bulk_entries(start: usize, count: usize, seed: u64) -> Vec<(String, Vec<f32>)> {
        (start..start + count)
            .map(|index| {
                (
                    format!("key-{index}"),
                    seeded_unit_vector(seed + index as u64, DIMS),
                )
            })
            .collect()
    }

    fn bulk_add(db: &VecDb, entries: &[(String, Vec<f32>)]) -> Result<(), VecDbError> {
        let (keys, vectors): (Vec<String>, Vec<Vec<f32>>) = entries.iter().cloned().unzip();
        db.bulk_add(&keys, &vectors)
    }

    fn limit_params(limit: usize) -> SearchParams {
        SearchParams {
            limit: Some(limit),
            ..SearchParams::default()
        }
    }

    fn open_writer(path: &Path) -> VecDb {
        VecDb::open(path, DIMS, Some(StorageKind::F32)).unwrap()
    }

    fn generation_of(path: &Path) -> [u8; 16] {
        fs::read(path).unwrap()[12..28].try_into().unwrap()
    }

    fn temp_sibling(path: &Path) -> PathBuf {
        PathBuf::from(format!("{}.tmp", path.display()))
    }

    fn snapshot_exists(path: &Path) -> bool {
        snapshot_path(path).exists()
    }

    fn set_mutations(db: &VecDb, value: usize) {
        let mut half = db.shared.writer_half();
        match &mut half.mode {
            WriterMode::Active(state) => state.mutations_since_snapshot = value,
            WriterMode::ReadOnly { .. } => panic!("expected a writer instance"),
        }
    }

    fn mutations(db: &VecDb) -> usize {
        let half = db.shared.writer_half();
        match &half.mode {
            WriterMode::Active(state) => state.mutations_since_snapshot,
            WriterMode::ReadOnly { .. } => panic!("expected a writer instance"),
        }
    }

    fn record(db: &VecDb, count: usize, now: Instant) -> Result<(), VecDbError> {
        let mut half = db.shared.writer_half();
        apply_policy(&db.shared, &mut half, count, now)
    }

    fn take_writer(db: &VecDb) -> WriterState {
        let mut half = db.shared.writer_half();
        take_writer_state(&mut half).unwrap()
    }

    fn is_degraded(db: &VecDb) -> bool {
        matches!(db.shared.writer_half().mode, WriterMode::ReadOnly { .. })
    }

    fn assert_own_nearest(db: &VecDb, key: &str, vector: &[f32]) {
        let matches = db.search(vector, &limit_params(1)).unwrap();
        assert_eq!(matches[0].key, key);
        assert!(matches[0].distance.abs() < 1.0e-3);
    }

    fn assert_key_reads_open(db: &VecDb, key: &str, live: usize) {
        assert!(!db.is_closed());
        assert_eq!(db.len().unwrap(), live);
        assert!(!db.is_empty().unwrap());
        assert!(db.contains(key).unwrap());
        assert!(db.get(key).unwrap().is_some());
        assert!(db.get_attrs(key).unwrap().is_none());
        assert_eq!(db.bulk_get_attrs(&[key.to_string()]).unwrap(), vec![None]);
    }

    fn assert_key_reads_closed(db: &VecDb) {
        assert!(db.is_closed());
        assert!(matches!(db.contains("key-0"), Err(VecDbError::Closed)));
        assert!(matches!(db.get("key-0"), Err(VecDbError::Closed)));
        assert!(matches!(db.get_attrs("key-0"), Err(VecDbError::Closed)));
        assert!(matches!(
            db.bulk_get_attrs(&["key-0".to_string()]),
            Err(VecDbError::Closed)
        ));
        assert!(matches!(db.len(), Err(VecDbError::Closed)));
        assert!(matches!(db.is_empty(), Err(VecDbError::Closed)));
    }

    fn search_shapes(allowed: Vec<String>) -> Vec<SearchParams> {
        vec![
            SearchParams {
                limit: Some(8),
                ..SearchParams::default()
            },
            SearchParams {
                limit: Some(8),
                exact: true,
                ..SearchParams::default()
            },
            SearchParams {
                max_distance: Some(1.05),
                ..SearchParams::default()
            },
            SearchParams {
                max_distance: Some(1.05),
                exact: true,
                ..SearchParams::default()
            },
            SearchParams {
                limit: Some(4),
                max_distance: Some(1.2),
                ..SearchParams::default()
            },
            SearchParams {
                limit: Some(4),
                max_distance: Some(1.2),
                exact: true,
                ..SearchParams::default()
            },
            SearchParams {
                limit: Some(6),
                allowed_keys: Some(allowed.clone()),
                ..SearchParams::default()
            },
            SearchParams {
                limit: None,
                max_distance: Some(1.5),
                exact: true,
                allowed_keys: Some(allowed),
            },
        ]
    }

    #[test]
    fn lifecycle_round_trip_preserves_search_results() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let probe = seeded_unit_vector(777, DIMS);
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 150, 100)).unwrap();
        db.add("probe", &probe).unwrap();
        assert_eq!(db.len().unwrap(), 151);
        assert!(!db.is_empty().unwrap());
        assert!(db.contains("probe").unwrap());
        assert!(db.contains("key-42").unwrap());
        assert!(!db.contains("key-999").unwrap());
        assert_eq!(db.get("probe").unwrap().unwrap(), probe);
        assert_eq!(
            db.get("key-7").unwrap().unwrap(),
            seeded_unit_vector(107, DIMS)
        );
        assert!(db.get("missing").unwrap().is_none());
        let stats = db.stats().unwrap();
        assert_eq!(stats.live_count, 151);
        assert_eq!(stats.dead_count, 0);
        assert_eq!(stats.dims, DIMS);
        assert_eq!(stats.records_since_snapshot, 151);
        assert!(stats.log_bytes > 32);
        assert!(stats.approximate_memory_bytes > 151 * DIMS * 4);
        let allowed = vec![
            "probe".to_string(),
            "key-3".to_string(),
            "key-77".to_string(),
            "absent".to_string(),
        ];
        let queries = [probe.clone(), seeded_unit_vector(555, DIMS)];
        let shapes = search_shapes(allowed);
        let mut expected = Vec::new();
        for query in &queries {
            for shape in &shapes {
                expected.push(db.search(query, shape).unwrap());
            }
        }
        assert!(expected.iter().any(|matches| !matches.is_empty()));
        assert_eq!(db.search(&probe, &limit_params(1)).unwrap()[0].key, "probe");
        db.flush().unwrap();
        assert_eq!(db.stats().unwrap().records_since_snapshot, 0);
        drop(db);
        let read_only = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        let reopened = open_writer(&path);
        let mut index = 0;
        for query in &queries {
            for shape in &search_shapes(vec![
                "probe".to_string(),
                "key-3".to_string(),
                "key-77".to_string(),
                "absent".to_string(),
            ]) {
                assert_eq!(reopened.search(query, shape).unwrap(), expected[index]);
                assert_eq!(read_only.search(query, shape).unwrap(), expected[index]);
                index += 1;
            }
        }
        assert_eq!(reopened.len().unwrap(), 151);
        assert_eq!(read_only.len().unwrap(), 151);
    }

    #[test]
    fn search_parameter_validation() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 5, 10)).unwrap();
        let query = seeded_unit_vector(1, DIMS);
        assert!(matches!(
            db.search(&query, &SearchParams::default()),
            Err(VecDbError::UnboundedSearch)
        ));
        for bad_distance in [f32::NAN, f32::INFINITY, -0.5] {
            let params = SearchParams {
                limit: Some(3),
                max_distance: Some(bad_distance),
                ..SearchParams::default()
            };
            assert!(db.search(&query, &params).unwrap().is_empty());
        }
        assert!(matches!(
            db.search(&seeded_unit_vector(1, 8), &limit_params(3)),
            Err(VecDbError::DimensionMismatch {
                expected: DIMS,
                actual: 8
            })
        ));
        assert!(db.search(&query, &limit_params(0)).unwrap().is_empty());
        let empty_filter = SearchParams {
            limit: Some(3),
            allowed_keys: Some(Vec::new()),
            ..SearchParams::default()
        };
        assert!(db.search(&query, &empty_filter).unwrap().is_empty());
        let missing_filter = SearchParams {
            limit: Some(3),
            allowed_keys: Some(vec!["nope".to_string(), "nada".to_string()]),
            ..SearchParams::default()
        };
        assert!(db.search(&query, &missing_filter).unwrap().is_empty());
        let empty_db = open_writer(&dir.path().join("empty"));
        assert!(
            empty_db
                .search(&query, &limit_params(3))
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn acknowledged_writes_survive_drop_without_flush() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        for index in 0..4 {
            db.add(
                &format!("solo-{index}"),
                &seeded_unit_vector(index as u64, DIMS),
            )
            .unwrap();
        }
        bulk_add(&db, &bulk_entries(0, 6, 40)).unwrap();
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 10);
        for index in 0..4u64 {
            assert_eq!(
                reopened.get(&format!("solo-{index}")).unwrap().unwrap(),
                seeded_unit_vector(index, DIMS)
            );
        }
        assert_own_nearest(&reopened, "key-2", &seeded_unit_vector(42, DIMS));
        assert_own_nearest(&reopened, "solo-3", &seeded_unit_vector(3, DIMS));
    }

    #[test]
    fn log_copy_taken_mid_session_opens_with_all_acknowledged_writes() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let copy = dir.path().join("copy");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 6, 60)).unwrap();
        fs::copy(&path, &copy).unwrap();
        let copied = open_writer(&copy);
        assert_eq!(copied.len().unwrap(), 6);
        for index in 0..6 {
            assert_eq!(
                copied.get(&format!("key-{index}")).unwrap().unwrap(),
                seeded_unit_vector(60 + index as u64, DIMS)
            );
        }
        db.add("late", &seeded_unit_vector(999, DIMS)).unwrap();
        assert!(db.contains("late").unwrap());
        assert!(!copied.contains("late").unwrap());
    }

    #[test]
    fn torn_tail_garbage_is_truncated_and_data_survives() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 4, 20)).unwrap();
        drop(db);
        let clean_len = fs::metadata(&path).unwrap().len();
        let mut bytes = fs::read(&path).unwrap();
        bytes.extend_from_slice(&[0xFF; 41]);
        fs::write(&path, &bytes).unwrap();
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 4);
        assert_own_nearest(&reopened, "key-1", &seeded_unit_vector(21, DIMS));
        drop(reopened);
        assert_eq!(fs::metadata(&path).unwrap().len(), clean_len);
    }

    #[test]
    fn torn_tail_partial_record_is_truncated_and_data_survives() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 4, 30)).unwrap();
        db.flush().unwrap();
        drop(db);
        let clean_len = fs::metadata(&path).unwrap().len();
        let mut bytes = fs::read(&path).unwrap();
        bytes.extend_from_slice(&[1, 6, 0, b'a', b'b']);
        fs::write(&path, &bytes).unwrap();
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 4);
        assert!(reopened.contains("key-3").unwrap());
        drop(reopened);
        assert_eq!(fs::metadata(&path).unwrap().len(), clean_len);
    }

    fn assert_corrupt_open_preserves(path: &Path) {
        let log_bytes = fs::read(path).unwrap();
        let snapshot_bytes = snapshot_exists(path).then(|| fs::read(snapshot_path(path)).unwrap());
        assert!(matches!(
            VecDb::open(path, DIMS, Some(StorageKind::F32)),
            Err(VecDbError::Corrupt(_))
        ));
        assert!(matches!(
            VecDb::open_read_only(path, DIMS, Some(StorageKind::F32)),
            Err(VecDbError::Corrupt(_))
        ));
        assert_eq!(fs::read(path).unwrap(), log_bytes);
        assert_eq!(
            snapshot_exists(path).then(|| fs::read(snapshot_path(path)).unwrap()),
            snapshot_bytes
        );
    }

    #[test]
    fn externally_shortened_log_below_the_snapshot_frontier_is_preserved() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("first", &seeded_unit_vector(1, DIMS)).unwrap();
        let boundary = db.stats().unwrap().log_bytes;
        db.add("second", &seeded_unit_vector(2, DIMS)).unwrap();
        db.flush().unwrap();
        drop(db);
        let clean = fs::read(&path).unwrap();
        fs::write(&path, &clean[..boundary as usize]).unwrap();
        assert_corrupt_open_preserves(&path);
        fs::write(&path, &clean).unwrap();
        let recovered = open_writer(&path);
        assert_eq!(recovered.len().unwrap(), 2);
        assert!(recovered.contains("second").unwrap());
    }

    #[test]
    fn read_only_replay_adopts_records_a_foreign_writer_appended_after_capture() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 2, 500)).unwrap();
        db.flush().unwrap();
        drop(db);
        let mut captured_for_read_only = Log::open(
            File::open(&path).unwrap(),
            &path,
            DIMS,
            StorageKind::F32,
            None,
        )
        .unwrap();
        let mut captured_for_writer = Log::open(
            File::open(&path).unwrap(),
            &path,
            DIMS,
            StorageKind::F32,
            None,
        )
        .unwrap();
        let stale_end = captured_for_read_only.current_end_offset();
        let racer = open_writer(&path);
        bulk_add(&racer, &bulk_entries(2, 2, 500)).unwrap();
        racer.flush().unwrap();
        drop(racer);
        let grown_end = fs::metadata(&path).unwrap().len();
        assert!(grown_end > stale_end);
        let replayed = replay(&mut captured_for_read_only, DIMS, ReplayMode::ReadOnly).unwrap();
        assert_eq!(replayed.total_records, 4);
        assert_eq!(replayed.arena.live_count(), 4);
        assert_eq!(replayed.recoverable_end, grown_end);
        assert!(replayed.graph.is_some());
        for index in 0..4 {
            assert!(
                replayed
                    .arena
                    .slot_of_key(&format!("key-{index}"))
                    .is_some()
            );
        }
        assert!(matches!(
            replay(&mut captured_for_writer, DIMS, ReplayMode::Writer),
            Err(VecDbError::Corrupt(_))
        ));
    }

    #[test]
    fn read_only_replay_stops_at_the_snapshot_frontier_not_the_file_length() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 2, 700)).unwrap();
        db.flush().unwrap();
        drop(db);
        let mut captured_for_read_only = Log::open(
            File::open(&path).unwrap(),
            &path,
            DIMS,
            StorageKind::F32,
            None,
        )
        .unwrap();
        let stale_end = captured_for_read_only.current_end_offset();
        let racer = open_writer(&path);
        bulk_add(&racer, &bulk_entries(2, 2, 700)).unwrap();
        racer.flush().unwrap();
        let covered_end = fs::metadata(&path).unwrap().len();
        bulk_add(&racer, &bulk_entries(4, 2, 700)).unwrap();
        drop(racer);
        let grown_end = fs::metadata(&path).unwrap().len();
        assert!(covered_end > stale_end);
        assert!(grown_end > covered_end);
        assert_eq!(
            load_snapshot(&path, generation_of(&path), None)
                .unwrap()
                .covered_log_offset,
            covered_end
        );
        let replayed = replay(&mut captured_for_read_only, DIMS, ReplayMode::ReadOnly).unwrap();
        assert_eq!(replayed.total_records, 4);
        assert_eq!(replayed.arena.live_count(), 4);
        assert_eq!(replayed.recoverable_end, covered_end);
        assert_eq!(replayed.tail_records, 0);
        assert!(replayed.graph.is_some());
        for index in 0..4 {
            assert!(
                replayed
                    .arena
                    .slot_of_key(&format!("key-{index}"))
                    .is_some()
            );
        }
        for index in 4..6 {
            assert!(
                replayed
                    .arena
                    .slot_of_key(&format!("key-{index}"))
                    .is_none()
            );
        }
    }

    #[test]
    fn shortened_log_copy_beside_a_newer_snapshot_is_corrupt_in_both_modes() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("first", &seeded_unit_vector(1, DIMS)).unwrap();
        let boundary = db.stats().unwrap().log_bytes;
        db.add("second", &seeded_unit_vector(2, DIMS)).unwrap();
        db.flush().unwrap();
        drop(db);
        let stale = dir.path().join("stale");
        let full = fs::read(&path).unwrap();
        fs::write(&stale, &full[..boundary as usize]).unwrap();
        fs::copy(snapshot_path(&path), snapshot_path(&stale)).unwrap();
        assert_corrupt_open_preserves(&stale);
    }

    #[test]
    fn mid_log_corruption_below_the_snapshot_frontier_is_preserved() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 5, 300)).unwrap();
        db.flush().unwrap();
        drop(db);
        let clean = fs::read(&path).unwrap();
        let mut bytes = clean.clone();
        bytes[HEADER_LEN + ADD_RECORD_LEN as usize + 10] ^= 0x01;
        fs::write(&path, &bytes).unwrap();
        assert_corrupt_open_preserves(&path);
        fs::write(&path, &clean).unwrap();
        let recovered = open_writer(&path);
        assert_eq!(recovered.len().unwrap(), 5);
        assert_own_nearest(&recovered, "key-1", &seeded_unit_vector(301, DIMS));
    }

    #[test]
    fn corruption_at_the_first_record_with_a_snapshot_is_preserved() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 3, 420)).unwrap();
        db.flush().unwrap();
        drop(db);
        let mut bytes = fs::read(&path).unwrap();
        bytes[HEADER_LEN + 10] ^= 0x01;
        fs::write(&path, &bytes).unwrap();
        assert_corrupt_open_preserves(&path);
    }

    #[test]
    fn mid_log_corruption_in_the_unsnapshotted_tail_is_preserved() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 4, 320)).unwrap();
        drop(db);
        assert!(!snapshot_exists(&path));
        let clean = fs::read(&path).unwrap();
        let mut bytes = clean.clone();
        bytes[HEADER_LEN + ADD_RECORD_LEN as usize + 10] ^= 0x01;
        fs::write(&path, &bytes).unwrap();
        assert_corrupt_open_preserves(&path);
        assert!(!snapshot_exists(&path));
        fs::write(&path, &clean).unwrap();
        assert_eq!(open_writer(&path).len().unwrap(), 4);
    }

    #[test]
    fn mid_log_corruption_above_the_snapshot_frontier_is_preserved() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 2, 340)).unwrap();
        db.flush().unwrap();
        bulk_add(&db, &bulk_entries(2, 2, 340)).unwrap();
        drop(db);
        let mut bytes = fs::read(&path).unwrap();
        bytes[HEADER_LEN + 2 * ADD_RECORD_LEN as usize + 10] ^= 0x01;
        fs::write(&path, &bytes).unwrap();
        assert_corrupt_open_preserves(&path);
    }

    #[test]
    fn unknown_record_type_mid_log_with_valid_records_after_is_preserved() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 3, 360)).unwrap();
        drop(db);
        let clean = fs::read(&path).unwrap();
        let first_end = HEADER_LEN + ADD_RECORD_LEN as usize;
        let mut bytes = clean[..first_end].to_vec();
        bytes.extend_from_slice(&[3, 5, 0, b'j', b'u', b'n', b'k', b'y', 9, 9, 9, 9]);
        bytes.extend_from_slice(&clean[first_end..]);
        fs::write(&path, &bytes).unwrap();
        assert_corrupt_open_preserves(&path);
    }

    #[test]
    fn damaged_final_record_truncates_even_with_a_snapshot_below_the_stop() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 3, 380)).unwrap();
        db.flush().unwrap();
        db.add("key-3", &seeded_unit_vector(383, DIMS)).unwrap();
        drop(db);
        let mut bytes = fs::read(&path).unwrap();
        let last_start = bytes.len() - ADD_RECORD_LEN as usize;
        bytes[last_start + 10] ^= 0x01;
        fs::write(&path, &bytes).unwrap();
        let read_only = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert_eq!(read_only.len().unwrap(), 3);
        assert!(!read_only.contains("key-3").unwrap());
        drop(read_only);
        assert_eq!(fs::read(&path).unwrap(), bytes);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 3);
        assert!(!reopened.contains("key-3").unwrap());
        assert_own_nearest(&reopened, "key-2", &seeded_unit_vector(382, DIMS));
        drop(reopened);
        assert_eq!(fs::metadata(&path).unwrap().len(), last_start as u64);
    }

    #[test]
    fn future_format_version_is_rejected_with_the_file_preserved() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 3, 400)).unwrap();
        db.flush().unwrap();
        drop(db);
        let clean = fs::read(&path).unwrap();
        let mut bytes = clean.clone();
        bytes[4..6].copy_from_slice(&2u16.to_le_bytes());
        let crc = crc32(&bytes[0..28]);
        bytes[28..32].copy_from_slice(&crc.to_le_bytes());
        fs::write(&path, &bytes).unwrap();
        let snapshot_bytes = fs::read(snapshot_path(&path)).unwrap();
        assert!(matches!(
            VecDb::open(&path, DIMS, Some(StorageKind::F32)),
            Err(VecDbError::Corrupt(message)) if message.contains("version")
        ));
        assert!(matches!(
            VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)),
            Err(VecDbError::Corrupt(message)) if message.contains("version")
        ));
        assert_eq!(fs::read(&path).unwrap(), bytes);
        assert_eq!(fs::read(snapshot_path(&path)).unwrap(), snapshot_bytes);
        fs::write(&path, &clean).unwrap();
        assert_eq!(open_writer(&path).len().unwrap(), 3);
    }

    #[test]
    fn deleted_snapshot_recovers_by_rebuild() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 8, 50)).unwrap();
        db.flush().unwrap();
        drop(db);
        fs::remove_file(snapshot_path(&path)).unwrap();
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 8);
        assert_own_nearest(&reopened, "key-5", &seeded_unit_vector(55, DIMS));
        assert!(snapshot_exists(&path));
    }

    #[test]
    fn snapshot_from_an_older_generation_is_discarded() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 3, 70)).unwrap();
        db.flush().unwrap();
        drop(db);
        let stale_snapshot = fs::read(snapshot_path(&path)).unwrap();
        fs::remove_file(&path).unwrap();
        let db = open_writer(&path);
        assert!(db.is_empty().unwrap());
        db.add("fresh", &seeded_unit_vector(1, DIMS)).unwrap();
        drop(db);
        fs::write(snapshot_path(&path), &stale_snapshot).unwrap();
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 1);
        assert!(reopened.contains("fresh").unwrap());
        assert!(!reopened.contains("key-0").unwrap());
        assert_own_nearest(&reopened, "fresh", &seeded_unit_vector(1, DIMS));
    }

    #[test]
    fn corrupted_snapshot_bytes_are_discarded() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 5, 90)).unwrap();
        db.flush().unwrap();
        drop(db);
        let mut bytes = fs::read(snapshot_path(&path)).unwrap();
        bytes[20] ^= 0x5A;
        fs::write(snapshot_path(&path), &bytes).unwrap();
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 5);
        assert_own_nearest(&reopened, "key-4", &seeded_unit_vector(94, DIMS));
    }

    #[test]
    fn stale_compaction_temp_files_are_removed_at_open() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 5, 110)).unwrap();
        db.flush().unwrap();
        drop(db);
        fs::write(temp_sibling(&path), [0xAB; 100]).unwrap();
        let db = open_writer(&path);
        assert!(!temp_sibling(&path).exists());
        assert_eq!(db.len().unwrap(), 5);
        drop(db);
        fs::copy(&path, temp_sibling(&path)).unwrap();
        let db = open_writer(&path);
        assert!(!temp_sibling(&path).exists());
        assert_eq!(db.len().unwrap(), 5);
        assert!(db.contains("key-2").unwrap());
    }

    #[test]
    fn second_open_joins_the_live_instance() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 3, 120)).unwrap();
        let joined = VecDb::open(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert!(Arc::ptr_eq(&db.shared, &joined.shared));
        assert_eq!(joined.len().unwrap(), 3);
        joined.add("joined", &seeded_unit_vector(9, DIMS)).unwrap();
        assert!(db.contains("joined").unwrap());
        assert!(matches!(
            WriterLock::acquire(&path),
            Err(VecDbError::Locked(_))
        ));
        drop(db);
        drop(joined);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 4);
        assert!(reopened.contains("joined").unwrap());
    }

    #[test]
    fn open_handles_alias_one_live_instance() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let first = open_writer(&path);
        let second = VecDb::open(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert!(Arc::ptr_eq(&first.shared, &second.shared));
        let via_first = seeded_unit_vector(11, DIMS);
        let via_second = seeded_unit_vector(22, DIMS);
        first.add("via-first", &via_first).unwrap();
        assert!(second.contains("via-first").unwrap());
        assert_eq!(second.get("via-first").unwrap().unwrap(), via_first);
        assert_eq!(
            second.search(&via_first, &limit_params(1)).unwrap()[0].key,
            "via-first"
        );
        second.add("via-second", &via_second).unwrap();
        assert!(first.contains("via-second").unwrap());
        assert_eq!(first.len().unwrap(), 2);
        assert!(matches!(
            VecDb::open(&path, DIMS + 8, Some(StorageKind::F32)),
            Err(VecDbError::DimensionMismatch {
                expected,
                actual
            }) if expected == DIMS + 8 && actual == DIMS
        ));
    }

    #[cfg(any(unix, windows))]
    #[test]
    fn hard_link_cannot_admit_a_second_writer() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let alias = dir.path().join("alias");
        let first = open_writer(&path);
        fs::hard_link(&path, &alias).unwrap();
        let bytes = fs::read(&path).unwrap();
        assert!(matches!(
            VecDb::open(&alias, DIMS, Some(StorageKind::F32)),
            Err(VecDbError::Locked(_))
        ));
        assert_eq!(fs::read(&path).unwrap(), bytes);
        let second = open_writer(&path);
        let reader = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        first.add("first", &basis_vector(0)).unwrap();
        second.add("second", &basis_vector(1)).unwrap();
        assert!(reader.contains("first").unwrap());
        assert!(reader.contains("second").unwrap());
        drop(reader);
        drop(second);
        drop(first);
        let reopened = open_writer(&path);
        assert!(reopened.contains("first").unwrap());
        assert!(reopened.contains("second").unwrap());
    }

    #[cfg(unix)]
    #[test]
    fn writer_lock_contention_preserves_incomplete_logs() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let alias = dir.path().join("alias");
        let partial = b"EVDB";
        fs::write(&path, partial).unwrap();
        let holder = File::options().read(true).write(true).open(&path).unwrap();
        holder.try_lock().unwrap();
        fs::hard_link(&path, &alias).unwrap();
        for name in [&path, &alias] {
            assert!(matches!(
                VecDb::open(name, DIMS, Some(StorageKind::F32)),
                Err(VecDbError::Locked(_))
            ));
        }
        assert_eq!(fs::read(&path).unwrap(), partial);
        assert!(
            VecDb::open_read_only(&alias, I8_DIMS, Some(StorageKind::I8))
                .unwrap()
                .is_empty()
                .unwrap()
        );
        holder.unlock().unwrap();
        drop(holder);
        let writer = open_writer(&alias);
        assert!(writer.is_empty().unwrap());
        writer.add("first", &basis_vector(0)).unwrap();
    }

    #[cfg(any(unix, windows))]
    #[test]
    fn hard_link_writer_process() {
        let Some(path) = std::env::var_os("VECDB_HARD_LINK_TEST_PATH") else {
            return;
        };
        let path = PathBuf::from(path);
        match std::env::var("VECDB_HARD_LINK_TEST_ACTION")
            .unwrap()
            .as_str()
        {
            "blocked" => {
                let result = VecDb::open(&path, DIMS, Some(StorageKind::F32));
                assert!(matches!(result, Err(VecDbError::Locked(_))));
                let reader = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
                assert!(reader.contains("first").unwrap());
            }
            "write" => {
                let writer = open_writer(&path);
                assert!(writer.contains("first").unwrap());
                writer.add("next", &basis_vector(1)).unwrap();
            }
            action => panic!("unexpected hard-link test action: {action}"),
        }
    }

    #[cfg(any(unix, windows))]
    fn run_hard_link_writer_process(path: &Path, action: &str) {
        let output = std::process::Command::new(std::env::current_exe().unwrap())
            .arg("--exact")
            .arg(format!(
                "{}::hard_link_writer_process",
                module_path!().split_once("::").unwrap().1
            ))
            .arg("--nocapture")
            .env("VECDB_HARD_LINK_TEST_PATH", path)
            .env("VECDB_HARD_LINK_TEST_ACTION", action)
            .output()
            .unwrap();
        assert!(output.status.success(), "{output:?}");
        assert!(
            String::from_utf8_lossy(&output.stdout).contains("1 passed"),
            "{output:?}"
        );
    }

    #[cfg(any(unix, windows))]
    #[test]
    fn hard_link_exclusion_and_writer_handoff_work_across_processes() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let alias = dir.path().join("alias");
        let first = open_writer(&path);
        first.add("first", &basis_vector(0)).unwrap();
        fs::hard_link(&path, &alias).unwrap();
        run_hard_link_writer_process(&alias, "blocked");
        assert_eq!(first.len().unwrap(), 1);
        drop(first);
        run_hard_link_writer_process(&alias, "write");
        let reader = VecDb::open_read_only(&alias, DIMS, Some(StorageKind::F32)).unwrap();
        assert_eq!(reader.len().unwrap(), 2);
        assert!(reader.contains("first").unwrap());
        assert!(reader.contains("next").unwrap());
    }

    #[cfg(unix)]
    #[test]
    fn writer_exclusion_survives_removing_or_renaming_the_original_name() {
        use std::os::unix::fs::MetadataExt;

        for reopen in [false, true] {
            for unlink in [false, true] {
                let dir = TempDir::new().unwrap();
                let path = dir.path().join("db");
                let alias = dir.path().join("alias");
                let mut first = open_writer(&path);
                first.add("first", &basis_vector(0)).unwrap();
                if reopen {
                    drop(first);
                    first = open_writer(&path);
                }
                if unlink {
                    fs::hard_link(&path, &alias).unwrap();
                    fs::remove_file(&path).unwrap();
                } else {
                    fs::rename(&path, &alias).unwrap();
                }
                assert_eq!(fs::metadata(&alias).unwrap().nlink(), 1);
                assert!(matches!(
                    VecDb::open(&alias, DIMS, Some(StorageKind::F32)),
                    Err(VecDbError::Locked(_))
                ));
                let reader = VecDb::open_read_only(&alias, DIMS, Some(StorageKind::F32)).unwrap();
                assert!(reader.contains("first").unwrap());
                drop(reader);
                run_hard_link_writer_process(&alias, "blocked");
                first.add("after", &basis_vector(2)).unwrap();
                drop(first);
                run_hard_link_writer_process(&alias, "write");
                let reopened = open_writer(&alias);
                assert_eq!(reopened.len().unwrap(), 3);
                assert!(reopened.contains("first").unwrap());
                assert!(reopened.contains("after").unwrap());
                assert!(reopened.contains("next").unwrap());
            }
        }
    }

    #[cfg(any(unix, windows))]
    #[test]
    fn a_late_hard_link_does_not_interrupt_writer_maintenance() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let alias = dir.path().join("alias");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 10, 800)).unwrap();
        fs::hard_link(&path, &alias).unwrap();
        let observer = VecDb::open_read_only(&alias, DIMS, Some(StorageKind::F32)).unwrap();
        assert_eq!(observer.len().unwrap(), 10);
        compact(&db.shared, &mut db.shared.writer_half()).unwrap();
        assert_eq!(db.len().unwrap(), 10);
        fs::remove_file(&alias).unwrap();
        fs::hard_link(&path, &alias).unwrap();
        assert!(matches!(
            VecDb::open(&alias, DIMS, Some(StorageKind::F32)),
            Err(VecDbError::Locked(_))
        ));
        db.reset().unwrap();
        db.add("after", &basis_vector(0)).unwrap();
        fs::remove_file(&alias).unwrap();
        fs::hard_link(&path, &alias).unwrap();
        assert!(matches!(
            VecDb::open(&alias, DIMS, Some(StorageKind::F32)),
            Err(VecDbError::Locked(_))
        ));
        assert_eq!(db.len().unwrap(), 1);
        assert_eq!(observer.len().unwrap(), 10);
    }

    #[test]
    fn dotted_and_plain_paths_share_one_instance() {
        let dir = TempDir::new().unwrap();
        let subdir = dir.path().join("indexes");
        fs::create_dir(&subdir).unwrap();
        let plain = subdir.join("db");
        let dotted = subdir.join("..").join("indexes").join("db");
        let first = open_writer(&plain);
        let second = VecDb::open(&dotted, DIMS, Some(StorageKind::F32)).unwrap();
        assert!(Arc::ptr_eq(&first.shared, &second.shared));
        let vector = seeded_unit_vector(5, DIMS);
        first.add("shared", &vector).unwrap();
        assert!(second.contains("shared").unwrap());
        assert_eq!(second.get("shared").unwrap().unwrap(), vector);
    }

    #[test]
    fn dropping_every_handle_releases_the_instance() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let first = open_writer(&path);
        let second = VecDb::open(&path, DIMS, Some(StorageKind::F32)).unwrap();
        first.add("kept", &seeded_unit_vector(3, DIMS)).unwrap();
        drop(first);
        assert!(second.contains("kept").unwrap());
        second
            .add("still-open", &seeded_unit_vector(4, DIMS))
            .unwrap();
        drop(second);
        let key = registry_key_for(&path).unwrap();
        assert!(!registry().contains_key(&key));
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 2);
        assert!(reopened.contains("kept").unwrap());
        assert!(reopened.contains("still-open").unwrap());
        let again = VecDb::open(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert!(Arc::ptr_eq(&reopened.shared, &again.shared));
    }

    #[test]
    fn racing_open_and_drop_churn_never_reports_locked() {
        const CYCLES: usize = 300;
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        open_writer(&path)
            .add("seed", &seeded_unit_vector(1, DIMS))
            .unwrap();
        let barrier = Arc::new(Barrier::new(2));
        let churners: Vec<_> = (0..2)
            .map(|_| {
                let path = path.clone();
                let barrier = Arc::clone(&barrier);
                thread::spawn(move || {
                    barrier.wait();
                    for _ in 0..CYCLES {
                        let db = VecDb::open(&path, DIMS, Some(StorageKind::F32)).unwrap();
                        assert!(db.contains("seed").unwrap());
                        drop(db);
                    }
                })
            })
            .collect();
        for churner in churners {
            churner.join().unwrap();
        }
        let reopened = open_writer(&path);
        assert!(reopened.contains("seed").unwrap());
    }

    #[test]
    fn handoff_helper_joins_a_live_slot() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        let key = registry_key_for(&path).unwrap();
        let slot = existing_path_slot(&key).unwrap();
        match wait_for_teardown_handoff(&slot, &key) {
            SlotHandoff::Join(shared) => assert!(Arc::ptr_eq(&shared, &db.shared)),
            SlotHandoff::Released(_) => panic!("expected a join, saw a released slot"),
            SlotHandoff::Expired(_) => panic!("expected a join, saw an expired wait"),
        }
    }

    #[test]
    fn handoff_helper_proceeds_on_a_retired_slot() {
        let slot = Arc::new(Mutex::new(PathSlot { live: None }));
        match wait_for_teardown_handoff(&slot, Path::new("retired")) {
            SlotHandoff::Released(guard) => assert!(guard.live.is_none()),
            SlotHandoff::Join(_) => panic!("expected a release, saw a join"),
            SlotHandoff::Expired(_) => panic!("expected a release, saw an expired wait"),
        }
    }

    #[test]
    fn handoff_helper_caps_out_on_a_leaked_dead_marker() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        let weak = Arc::downgrade(&db.shared);
        drop(db);
        assert_eq!(weak.strong_count(), 0);
        let slot = Arc::new(Mutex::new(PathSlot { live: Some(weak) }));
        let started = Instant::now();
        let outcome = wait_for_teardown_handoff(&slot, &path);
        let waited = started.elapsed();
        match outcome {
            SlotHandoff::Expired(guard) => assert!(!guard.holds_live()),
            SlotHandoff::Join(_) => panic!("expected an expired wait, saw a join"),
            SlotHandoff::Released(_) => panic!("expected an expired wait, saw a release"),
        }
        assert!(waited >= HANDOFF_WAIT_PARK * HANDOFF_WAIT_ROUNDS);
        assert!(waited < HANDOFF_WAIT_PARK * HANDOFF_WAIT_ROUNDS * 2);
    }

    fn closed_instance(path: &Path) -> Arc<Shared> {
        let db = open_writer(path);
        db.add("doomed", &seeded_unit_vector(77, DIMS)).unwrap();
        let shared = Arc::clone(&db.shared);
        db.delete().unwrap();
        assert!(shared.is_closed());
        shared
    }

    fn plant_closed_marker(key: &Path, closed: &Arc<Shared>) -> Arc<Mutex<PathSlot>> {
        let slot = path_slot(key);
        lock_slot(&slot).live = Some(Arc::downgrade(closed));
        slot
    }

    #[test]
    fn handoff_helper_keeps_waiting_on_a_closed_instance() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let closed = closed_instance(&path);
        let slot = Arc::new(Mutex::new(PathSlot {
            live: Some(Arc::downgrade(&closed)),
        }));
        let started = Instant::now();
        let outcome = wait_for_teardown_handoff(&slot, &path);
        let waited = started.elapsed();
        match outcome {
            SlotHandoff::Expired(guard) => assert!(guard.holds_live()),
            SlotHandoff::Join(_) => panic!("expected an expired wait, saw a join"),
            SlotHandoff::Released(_) => panic!("expected an expired wait, saw a release"),
        }
        assert!(waited >= HANDOFF_WAIT_PARK * HANDOFF_CLOSE_WAIT_ROUNDS);
    }

    #[test]
    fn open_waits_out_a_planted_closed_marker_and_builds_a_usable_handle() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let closed = closed_instance(&path);
        let key = registry_key_for(&path).unwrap();
        let slot = plant_closed_marker(&key, &closed);
        let reopened = open_writer(&path);
        assert!(!Arc::ptr_eq(&reopened.shared, &closed));
        reopened
            .add("fresh", &seeded_unit_vector(78, DIMS))
            .unwrap();
        assert_eq!(reopened.len().unwrap(), 1);
        assert!(lock_slot(&slot).holds_live());
    }

    #[test]
    fn purge_waits_out_a_planted_closed_marker_and_stays_ok() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let closed = closed_instance(&path);
        let key = registry_key_for(&path).unwrap();
        let slot = plant_closed_marker(&key, &closed);
        VecDb::purge(&path).unwrap();
        assert!(!path.exists());
        assert!(!snapshot_exists(&path));
        drop(closed);
        assert!(lock_slot(&slot).live.is_none());
        let fresh = open_writer(&path);
        fresh.add("anew", &seeded_unit_vector(79, DIMS)).unwrap();
        assert_eq!(fresh.len().unwrap(), 1);
    }

    #[test]
    fn open_racing_a_parked_close_always_gets_a_usable_handle() {
        for _ in 0..5 {
            let dir = TempDir::new().unwrap();
            let path = dir.path().join("db");
            let db = open_writer(&path);
            db.add("doomed", &seeded_unit_vector(80, DIMS)).unwrap();
            let key = registry_key_for(&path).unwrap();
            let slot = existing_path_slot(&key).unwrap();
            let frozen = lock_slot(&slot);
            let deleter = thread::spawn(move || db.delete());
            let deadline = Instant::now() + Duration::from_secs(30);
            while path.exists() {
                assert!(Instant::now() < deadline);
                thread::yield_now();
            }
            let opener = thread::spawn(move || VecDb::open(&path, DIMS, Some(StorageKind::F32)));
            thread::sleep(Duration::from_millis(5));
            drop(frozen);
            deleter.join().unwrap().unwrap();
            let reopened = opener.join().unwrap().unwrap();
            reopened
                .add("fresh", &seeded_unit_vector(81, DIMS))
                .unwrap();
            assert_eq!(reopened.len().unwrap(), 1);
        }
    }

    #[test]
    fn dropping_the_last_handle_retires_the_marker_before_eviction() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        let key = registry_key_for(&path).unwrap();
        let slot = existing_path_slot(&key).unwrap();
        assert!(lock_slot(&slot).holds_live());
        drop(db);
        assert!(lock_slot(&slot).live.is_none());
        assert!(registry().contains_key(&key));
        drop(slot);
        remove_path_slot_if_unused(&key);
        assert!(!registry().contains_key(&key));
    }

    #[test]
    fn a_stalled_open_on_one_path_blocks_neither_other_paths_nor_forks_its_own() {
        let dir = TempDir::new().unwrap();
        let stalled_path = dir.path().join("stalled");
        let other_path = dir.path().join("other");
        let key = registry_key_for(&stalled_path).unwrap();
        let slot = path_slot(&key);
        let build_in_progress = lock_slot(&slot);
        #[expect(
            clippy::needless_collect,
            reason = "Start both worker threads before releasing the slot lock"
        )]
        let stalled_openers: Vec<_> = (0..2)
            .map(|_| {
                let path = stalled_path.clone();
                thread::spawn(move || open_writer(&path))
            })
            .collect();
        let other = open_writer(&other_path);
        other.add("other", &seeded_unit_vector(1, DIMS)).unwrap();
        assert_eq!(other.len().unwrap(), 1);
        drop(build_in_progress);
        let handles: Vec<VecDb> = stalled_openers
            .into_iter()
            .map(|opener| opener.join().unwrap())
            .collect();
        assert!(Arc::ptr_eq(&handles[0].shared, &handles[1].shared));
        assert!(!Arc::ptr_eq(&handles[0].shared, &other.shared));
        handles[0]
            .add("stalled", &seeded_unit_vector(2, DIMS))
            .unwrap();
        assert!(handles[1].contains("stalled").unwrap());
        assert!(!other.contains("stalled").unwrap());
    }

    #[test]
    fn failed_open_leaves_no_registry_residue() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("dir-in-the-way");
        fs::create_dir(&path).unwrap();
        let key = registry_key_for(&path).unwrap();
        assert!(matches!(
            VecDb::open(&path, DIMS, Some(StorageKind::F32)),
            Err(VecDbError::Io { .. })
        ));
        assert!(!registry().contains_key(&key));
    }

    #[test]
    fn writer_stays_locked_across_a_completed_compaction() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 120, 340)).unwrap();
        let generation_before = generation_of(&path);
        let removals: Vec<String> = (0..64).map(|index| format!("key-{index}")).collect();
        assert_eq!(db.bulk_remove(&removals).unwrap(), 64);
        assert_ne!(generation_of(&path), generation_before);
        assert_eq!(db.stats().unwrap().dead_count, 0);
        assert!(matches!(
            WriterLock::acquire(&path),
            Err(VecDbError::Locked(_))
        ));
        db.add("post", &seeded_unit_vector(7, DIMS)).unwrap();
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 57);
        assert!(reopened.contains("post").unwrap());
        assert!(!reopened.contains("key-0").unwrap());
    }

    #[test]
    fn stale_lock_file_with_garbage_bytes_is_reused_at_open() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        fs::write(lock_path(&path), [0xAB; 24]).unwrap();
        let db = open_writer(&path);
        db.add("fresh", &seeded_unit_vector(3, DIMS)).unwrap();
        assert!(matches!(
            WriterLock::acquire(&path),
            Err(VecDbError::Locked(_))
        ));
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 1);
        assert!(reopened.contains("fresh").unwrap());
    }

    #[test]
    fn read_only_open_aliases_a_live_writer() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 3, 130)).unwrap();
        let read_only = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert!(Arc::ptr_eq(&db.shared, &read_only.shared));
        assert_eq!(read_only.len().unwrap(), 3);
        assert!(read_only.contains("key-1").unwrap());
        let later = seeded_unit_vector(9, DIMS);
        db.add("later", &later).unwrap();
        assert!(read_only.contains("later").unwrap());
        assert_eq!(read_only.get("later").unwrap().unwrap(), later);
        assert_own_nearest(&read_only, "later", &later);
        assert!(matches!(
            read_only.add("x", &later),
            Err(VecDbError::ReadOnly)
        ));
        assert!(matches!(
            read_only.remove("later"),
            Err(VecDbError::ReadOnly)
        ));
        assert!(matches!(
            read_only.bulk_remove(&["later".to_string()]),
            Err(VecDbError::ReadOnly)
        ));
        assert!(matches!(read_only.flush(), Err(VecDbError::ReadOnly)));
        assert!(matches!(read_only.reset(), Err(VecDbError::ReadOnly)));
        let another = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert!(matches!(another.delete(), Err(VecDbError::ReadOnly)));
        assert!(db.contains("later").unwrap());
        assert!(path.exists());
    }

    #[test]
    fn read_only_open_of_missing_file_is_empty() {
        const DIMS: usize = I8_DIMS;
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("absent");
        let db = VecDb::open_read_only(&path, DIMS, Some(StorageKind::I8)).unwrap();
        assert_eq!(db.len().unwrap(), 0);
        assert!(db.is_empty().unwrap());
        assert!(!db.contains("anything").unwrap());
        assert!(db.get("anything").unwrap().is_none());
        assert!(
            db.search(&seeded_unit_vector(1, DIMS), &limit_params(3))
                .unwrap()
                .is_empty()
        );
        assert_eq!(
            db.stats().unwrap(),
            Stats {
                live_count: 0,
                dead_count: 0,
                dims: DIMS,
                storage: StorageKind::I8,
                log_bytes: 0,
                records_since_snapshot: 0,
                approximate_memory_bytes: 0,
            }
        );
        assert!(!path.exists());
        assert!(!snapshot_exists(&path));
        assert!(!lock_path(&path).exists());
    }

    #[test]
    fn read_only_instance_rejects_writes() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("kept", &seeded_unit_vector(3, DIMS)).unwrap();
        drop(db);
        let read_only = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        let vector = seeded_unit_vector(4, DIMS);
        assert!(matches!(
            read_only.add("x", &vector),
            Err(VecDbError::ReadOnly)
        ));
        assert!(matches!(
            bulk_add(&read_only, &bulk_entries(0, 2, 5)),
            Err(VecDbError::ReadOnly)
        ));
        assert!(matches!(
            bulk_add(&read_only, &[]),
            Err(VecDbError::ReadOnly)
        ));
        assert!(matches!(
            read_only.remove("kept"),
            Err(VecDbError::ReadOnly)
        ));
        assert!(matches!(
            read_only.bulk_remove(&["kept".to_string()]),
            Err(VecDbError::ReadOnly)
        ));
        assert!(matches!(read_only.flush(), Err(VecDbError::ReadOnly)));
        assert!(matches!(read_only.reset(), Err(VecDbError::ReadOnly)));
        assert!(read_only.contains("kept").unwrap());
        assert!(matches!(read_only.delete(), Err(VecDbError::ReadOnly)));
        assert!(path.exists());
    }

    #[test]
    fn standalone_read_only_stays_point_in_time() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 100, 140)).unwrap();
        drop(db);
        let snapshot_view = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert_eq!(snapshot_view.len().unwrap(), 100);
        let db = open_writer(&path);
        assert!(!Arc::ptr_eq(&snapshot_view.shared, &db.shared));
        let generation_before = generation_of(&path);
        for index in 0..32 {
            assert!(db.remove(&format!("key-{index}")).unwrap());
        }
        assert_ne!(generation_of(&path), generation_before);
        assert_eq!(db.len().unwrap(), 68);
        assert_eq!(db.stats().unwrap().dead_count, 0);
        db.add("fresh", &seeded_unit_vector(7, DIMS)).unwrap();
        assert_own_nearest(&db, "key-50", &seeded_unit_vector(190, DIMS));
        assert_eq!(snapshot_view.len().unwrap(), 100);
        assert!(snapshot_view.contains("key-5").unwrap());
        assert!(!snapshot_view.contains("fresh").unwrap());
        assert_own_nearest(&snapshot_view, "key-5", &seeded_unit_vector(145, DIMS));
        let live_view = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert!(Arc::ptr_eq(&live_view.shared, &db.shared));
        assert!(live_view.contains("fresh").unwrap());
        drop(db);
        let fresh_view = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert_eq!(fresh_view.len().unwrap(), 69);
        assert!(!fresh_view.contains("key-5").unwrap());
        assert!(fresh_view.contains("fresh").unwrap());
    }

    #[test]
    fn upsert_changes_search_position_across_reopen() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("near", &basis_vector(0)).unwrap();
        for axis in 1..11 {
            db.add(&format!("other-{axis}"), &basis_vector(axis))
                .unwrap();
        }
        let query = basis_vector(0);
        assert_own_nearest(&db, "near", &query);
        db.add("near", &negated(&basis_vector(0))).unwrap();
        assert_eq!(db.len().unwrap(), 11);
        assert_eq!(db.get("near").unwrap().unwrap(), negated(&basis_vector(0)));
        let checks = |db: &VecDb| {
            assert_ne!(db.search(&query, &limit_params(1)).unwrap()[0].key, "near");
            let exact = SearchParams {
                limit: Some(1),
                exact: true,
                ..SearchParams::default()
            };
            assert_ne!(db.search(&query, &exact).unwrap()[0].key, "near");
            let threshold = SearchParams {
                max_distance: Some(1.5),
                ..SearchParams::default()
            };
            let within = db.search(&query, &threshold).unwrap();
            assert_eq!(within.len(), 10);
            assert!(within.iter().all(|found| found.key != "near"));
        };
        checks(&db);
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(
            reopened.get("near").unwrap().unwrap(),
            negated(&basis_vector(0))
        );
        checks(&reopened);
    }

    #[test]
    fn removed_keys_are_hidden_everywhere_and_can_be_readded() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        for axis in 0..10 {
            db.add(&format!("key-{axis}"), &basis_vector(axis)).unwrap();
        }
        let query = basis_vector(4);
        assert_own_nearest(&db, "key-4", &query);
        assert!(db.remove("key-4").unwrap());
        assert!(!db.remove("key-4").unwrap());
        assert_eq!(db.len().unwrap(), 9);
        assert!(!db.contains("key-4").unwrap());
        assert!(db.get("key-4").unwrap().is_none());
        assert_eq!(db.stats().unwrap().dead_count, 2);
        assert_ne!(db.search(&query, &limit_params(1)).unwrap()[0].key, "key-4");
        let exact_all = SearchParams {
            limit: Some(10),
            exact: true,
            ..SearchParams::default()
        };
        let exact = db.search(&query, &exact_all).unwrap();
        assert_eq!(exact.len(), 9);
        assert!(exact.iter().all(|found| found.key != "key-4"));
        let threshold = SearchParams {
            max_distance: Some(0.5),
            ..SearchParams::default()
        };
        assert!(db.search(&query, &threshold).unwrap().is_empty());
        let filtered = SearchParams {
            limit: Some(5),
            allowed_keys: Some(vec!["key-4".to_string()]),
            ..SearchParams::default()
        };
        assert!(db.search(&query, &filtered).unwrap().is_empty());
        db.add("key-4", &basis_vector(4)).unwrap();
        assert_eq!(db.len().unwrap(), 10);
        assert_own_nearest(&db, "key-4", &query);
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 10);
        assert_own_nearest(&reopened, "key-4", &query);
    }

    #[test]
    fn bulk_remove_counts_only_present_keys_and_absent_remove_does_no_io() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 5, 150)).unwrap();
        let log_bytes = db.stats().unwrap().log_bytes;
        assert!(!db.remove("missing").unwrap());
        assert_eq!(db.stats().unwrap().log_bytes, log_bytes);
        let removals = vec![
            "key-1".to_string(),
            "key-1".to_string(),
            "key-3".to_string(),
            "nope".to_string(),
        ];
        assert_eq!(db.bulk_remove(&removals).unwrap(), 2);
        assert_eq!(db.len().unwrap(), 3);
        assert!(!db.contains("key-1").unwrap());
        assert!(!db.contains("key-3").unwrap());
        assert_eq!(
            db.stats().unwrap().log_bytes,
            log_bytes + 2 * TOMBSTONE_RECORD_LEN
        );
        assert_eq!(db.bulk_remove(&[]).unwrap(), 0);
        bulk_add(&db, &[]).unwrap();
        assert_eq!(
            db.stats().unwrap().log_bytes,
            log_bytes + 2 * TOMBSTONE_RECORD_LEN
        );
    }

    #[test]
    fn quiet_gap_snapshot_needs_a_thousand_mutations() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("seed", &seeded_unit_vector(1, DIMS)).unwrap();
        set_mutations(&db, 998);
        record(&db, 1, Instant::now() + Duration::from_secs(30)).unwrap();
        assert_eq!(mutations(&db), 999);
        assert!(!snapshot_exists(&path));
        record(&db, 1, Instant::now() + Duration::from_secs(60)).unwrap();
        assert_eq!(mutations(&db), 0);
        assert!(snapshot_exists(&path));
    }

    #[test]
    fn thousand_mutations_without_quiet_gap_do_not_snapshot() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("seed", &seeded_unit_vector(1, DIMS)).unwrap();
        set_mutations(&db, 999);
        record(&db, 1, Instant::now()).unwrap();
        assert_eq!(mutations(&db), 1000);
        assert!(!snapshot_exists(&path));
    }

    #[test]
    fn hard_cap_snapshots_regardless_of_gap() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("seed", &seeded_unit_vector(1, DIMS)).unwrap();
        set_mutations(&db, 4999);
        record(&db, 1, Instant::now()).unwrap();
        assert_eq!(mutations(&db), 0);
        assert!(snapshot_exists(&path));
    }

    #[test]
    fn flush_snapshots_pending_mutations_and_resets() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 2, 160)).unwrap();
        assert!(!snapshot_exists(&path));
        assert_eq!(db.stats().unwrap().records_since_snapshot, 2);
        db.flush().unwrap();
        assert!(snapshot_exists(&path));
        assert_eq!(db.stats().unwrap().records_since_snapshot, 0);
        fs::remove_file(snapshot_path(&path)).unwrap();
        db.flush().unwrap();
        assert!(!snapshot_exists(&path));
    }

    #[test]
    fn open_after_tail_replay_writes_a_fresh_snapshot() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 3, 170)).unwrap();
        drop(db);
        assert!(!snapshot_exists(&path));
        drop(open_writer(&path));
        assert!(snapshot_exists(&path));
        let log_len = fs::metadata(&path).unwrap().len();
        let loaded = load_snapshot(&path, generation_of(&path), None).unwrap();
        assert_eq!(loaded.covered_log_offset, log_len);
        let snapshot_bytes = fs::read(snapshot_path(&path)).unwrap();
        drop(open_writer(&path));
        assert_eq!(fs::read(snapshot_path(&path)).unwrap(), snapshot_bytes);
    }

    #[test]
    fn interrupted_sessions_build_the_same_graph_as_one_uninterrupted_session() {
        let dir = TempDir::new().unwrap();
        let split_path = dir.path().join("split");
        let whole_path = dir.path().join("whole");
        let tail_new = seeded_unit_vector(4242, DIMS);
        let older_upsert = {
            let mut values = tail_new.clone();
            values[0] += 0.05;
            let norm = values.iter().map(|value| value * value).sum::<f32>().sqrt();
            for value in &mut values {
                *value /= norm;
            }
            values
        };
        {
            let db = open_writer(&split_path);
            bulk_add(&db, &bulk_entries(0, 40, 500)).unwrap();
            db.build_pending_graph(usize::MAX).unwrap();
        }
        assert_eq!(
            load_snapshot(&split_path, generation_of(&split_path), None)
                .unwrap()
                .insert_ordinal,
            40
        );
        {
            let db = open_writer(&split_path);
            db.add("tail-new", &tail_new).unwrap();
            db.add("key-3", &older_upsert).unwrap();
        }
        let split = open_writer(&split_path);
        let whole = open_writer(&whole_path);
        bulk_add(&whole, &bulk_entries(0, 40, 500)).unwrap();
        whole.build_pending_graph(usize::MAX).unwrap();
        whole.add("tail-new", &tail_new).unwrap();
        whole.add("key-3", &older_upsert).unwrap();
        split.build_pending_graph(usize::MAX).unwrap();
        whole.build_pending_graph(usize::MAX).unwrap();
        let split_state = split.shared.state_read();
        let whole_state = whole.shared.state_read();
        let split_graph = &split.shared.graph_read();
        let whole_graph = &whole.shared.graph_read();
        assert_eq!(split_graph.insert_ordinal(), 42);
        assert_eq!(whole_graph.insert_ordinal(), 42);
        for key in (0..40)
            .map(|index| format!("key-{index}"))
            .chain(["tail-new".to_string()])
        {
            assert_eq!(
                split_state.arena.slot_of_key(&key),
                whole_state.arena.slot_of_key(&key),
                "slot diverges for {key}"
            );
        }
        assert!(
            split_graph
                .slots()
                .any(|slot| split_graph.level_of(slot).unwrap() > 0)
        );
        test_support::assert_identical_graphs(split_graph, whole_graph);
    }

    #[test]
    fn compaction_rewrites_log_and_preserves_live_data() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 120, 1000)).unwrap();
        let generation_before = generation_of(&path);
        for index in 0..40u64 {
            db.add(
                &format!("key-{index}"),
                &seeded_unit_vector(5000 + index, DIMS),
            )
            .unwrap();
        }
        assert_eq!(generation_of(&path), generation_before);
        assert_eq!(db.stats().unwrap().dead_count, 40);
        let log_bytes_before = db.stats().unwrap().log_bytes;
        let removals: Vec<String> = (90..120).map(|index| format!("key-{index}")).collect();
        assert_eq!(db.bulk_remove(&removals).unwrap(), 30);
        let stats = db.stats().unwrap();
        assert_eq!(stats.live_count, 90);
        assert_eq!(stats.dead_count, 0);
        assert_eq!(stats.records_since_snapshot, 0);
        assert!(stats.log_bytes < log_bytes_before);
        assert_ne!(generation_of(&path), generation_before);
        let loaded = load_snapshot(&path, generation_of(&path), None).unwrap();
        assert_eq!(loaded.covered_log_offset, stats.log_bytes);
        assert_eq!(loaded.entry_point, None);
        assert!(loaded.parts.is_empty());
        let live_vector = |index: u64| {
            if index < 40 {
                seeded_unit_vector(5000 + index, DIMS)
            } else {
                seeded_unit_vector(1000 + index, DIMS)
            }
        };
        let verify = |db: &VecDb| {
            assert_eq!(db.len().unwrap(), 90);
            for index in 90..120 {
                assert!(!db.contains(&format!("key-{index}")).unwrap());
            }
            for index in 0..90u64 {
                assert_own_nearest(db, &format!("key-{index}"), &live_vector(index));
            }
        };
        verify(&db);
        let query = seeded_unit_vector(31337, DIMS);
        let approx_before = db.search(&query, &limit_params(10)).unwrap();
        drop(db);
        let reopened = open_writer(&path);
        verify(&reopened);
        assert_eq!(
            reopened.search(&query, &limit_params(10)).unwrap(),
            approx_before
        );
        drop(reopened);
        fs::remove_file(snapshot_path(&path)).unwrap();
        let replayed = open_writer(&path);
        verify(&replayed);
    }

    #[test]
    fn compaction_streams_multiple_batches() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 1200, 3000)).unwrap();
        let generation_before = generation_of(&path);
        let removals: Vec<String> = (0..120).map(|index| format!("key-{index}")).collect();
        assert_eq!(db.bulk_remove(&removals).unwrap(), 120);
        assert_ne!(generation_of(&path), generation_before);
        let stats = db.stats().unwrap();
        assert_eq!(stats.live_count, 1080);
        assert_eq!(stats.dead_count, 0);
        for index in (120..1200u64).step_by(97) {
            assert_own_nearest(
                &db,
                &format!("key-{index}"),
                &seeded_unit_vector(3000 + index, DIMS),
            );
        }
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 1080);
        assert!(!reopened.contains("key-0").unwrap());
        assert!(reopened.contains("key-120").unwrap());
    }

    #[test]
    fn compaction_leaves_a_graph_that_builds_like_a_fresh_open_of_the_compacted_log() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let copy_path = dir.path().join("copy");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 300, 500)).unwrap();
        db.build_pending_graph(usize::MAX).unwrap();
        let removals: Vec<String> = (0..40).map(|index| format!("key-{}", index * 7)).collect();
        assert_eq!(db.bulk_remove(&removals).unwrap(), 40);
        assert_eq!(db.stats().unwrap().dead_count, 0);
        assert_eq!(db.shared.graph_read().node_count(), 0);
        fs::copy(&path, &copy_path).unwrap();
        let rebuilt = open_writer(&copy_path);
        db.build_pending_graph(usize::MAX).unwrap();
        rebuilt.build_pending_graph(usize::MAX).unwrap();
        let st = db.shared.state_read();
        let rebuilt_st = rebuilt.shared.state_read();
        let installed = &db.shared.graph_read();
        let from_scratch = &rebuilt.shared.graph_read();
        assert_eq!(st.arena.live_count(), 260);
        assert_eq!(st.arena.slot_count(), 260);
        for slot in st.arena.live_slots() {
            assert_eq!(
                st.arena.key_of_slot(slot),
                rebuilt_st.arena.key_of_slot(slot)
            );
        }
        assert!(
            installed
                .slots()
                .any(|slot| installed.level_of(slot).unwrap() > 0)
        );
        test_support::assert_identical_graphs(installed, from_scratch);
    }

    #[test]
    fn writes_leave_the_graph_to_the_next_approximate_search() {
        let dir = TempDir::new().unwrap();
        let db = open_writer(&dir.path().join("db"));
        let entries = bulk_entries(0, 300, 9100);
        bulk_add(&db, &entries).unwrap();
        db.add("single", &seeded_unit_vector(9999, DIMS)).unwrap();
        assert_eq!(db.shared.graph_read().node_count(), 0);
        let exact = SearchParams {
            exact: true,
            ..limit_params(10)
        };
        let query = seeded_unit_vector(4242, DIMS);
        let expected = db.search(&query, &exact).unwrap();
        db.bulk_search_stored(&["key-3".to_string()], 5, None, true, false)
            .unwrap();
        assert_eq!(db.shared.graph_read().node_count(), 0);
        assert_eq!(db.search(&query, &limit_params(10)).unwrap(), expected);
        assert_eq!(db.shared.graph_read().node_count(), 301);
        let later = bulk_entries(300, 50, 9100);
        bulk_add(&db, &later).unwrap();
        assert_eq!(db.shared.pending_graph_slots(), 50);
        db.bulk_search_varied(
            std::slice::from_ref(&later[7].1),
            std::slice::from_ref(&exact),
        )
        .unwrap();
        assert_eq!(db.shared.pending_graph_slots(), 50);
        let stored = db
            .bulk_search_stored(&[later[7].0.clone()], 1, None, false, false)
            .unwrap();
        assert_eq!(db.shared.pending_graph_slots(), 0);
        assert_eq!(stored[0].matches.len(), 1);
        assert_own_nearest(&db, &later[20].0, &later[20].1);
    }

    #[test]
    fn building_the_pending_graph_honors_the_budget_and_saves_it_when_done() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 300, 9200)).unwrap();
        assert_eq!(db.build_pending_graph(100).unwrap(), 100);
        assert_eq!(db.shared.graph_read().node_count(), 100);
        assert!(!snapshot_exists(&path));
        assert_eq!(db.build_pending_graph(150).unwrap(), 150);
        assert_eq!(db.shared.graph_read().node_count(), 250);
        assert!(!snapshot_exists(&path));
        assert_eq!(db.build_pending_graph(50).unwrap(), 50);
        let loaded = load_snapshot(&path, generation_of(&path), None).unwrap();
        assert_eq!(loaded.parts.len(), 300);
        assert_eq!(db.stats().unwrap().records_since_snapshot, 0);
        assert_eq!(db.build_pending_graph(100).unwrap(), 0);
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.shared.graph_read().node_count(), 300);
        assert_eq!(reopened.shared.pending_graph_slots(), 0);
    }

    #[test]
    fn flush_saves_a_graph_that_a_search_built() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        let entries = bulk_entries(0, 300, 9300);
        bulk_add(&db, &entries).unwrap();
        db.flush().unwrap();
        assert!(
            load_snapshot(&path, generation_of(&path), None)
                .unwrap()
                .parts
                .is_empty()
        );
        assert_own_nearest(&db, &entries[5].0, &entries[5].1);
        db.flush().unwrap();
        assert_eq!(
            load_snapshot(&path, generation_of(&path), None)
                .unwrap()
                .parts
                .len(),
            300
        );
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.shared.pending_graph_slots(), 0);
        assert_own_nearest(&reopened, &entries[9].0, &entries[9].1);
    }

    #[test]
    fn small_filter_searches_scan_without_building_the_graph() {
        let dir = TempDir::new().unwrap();
        let db = open_writer(&dir.path().join("db"));
        let entries = bulk_entries(0, 300, 9700);
        bulk_add(&db, &entries).unwrap();
        let filtered = SearchParams {
            allowed_keys: Some(vec![entries[5].0.clone(), entries[6].0.clone()]),
            ..limit_params(2)
        };
        let matches = db.search(&entries[5].1, &filtered).unwrap();
        assert_eq!(matches.len(), 2);
        assert_eq!(matches[0].key, entries[5].0);
        let queries = vec![entries[6].1.clone()];
        assert_eq!(
            db.bulk_search(&queries, &filtered).unwrap()[0][0].key,
            entries[6].0
        );
        assert_eq!(
            db.bulk_search_varied(&queries, std::slice::from_ref(&filtered))
                .unwrap()[0][0]
                .key,
            entries[6].0
        );
        assert_eq!(db.shared.pending_graph_slots(), 300);
        assert_own_nearest(&db, &entries[7].0, &entries[7].1);
        assert_eq!(db.shared.pending_graph_slots(), 0);
    }

    #[test]
    fn opening_without_a_snapshot_leaves_the_graph_for_later() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let entries = bulk_entries(0, 300, 9400);
        {
            let db = open_writer(&path);
            bulk_add(&db, &entries).unwrap();
            db.build_pending_graph(usize::MAX).unwrap();
        }
        fs::remove_file(snapshot_path(&path)).unwrap();
        let reopened = open_writer(&path);
        assert!(snapshot_exists(&path));
        assert_eq!(reopened.shared.graph_read().node_count(), 0);
        assert_eq!(reopened.shared.pending_graph_slots(), 300);
        assert_own_nearest(&reopened, &entries[11].0, &entries[11].1);
        assert_eq!(reopened.shared.graph_read().node_count(), 300);
    }

    #[test]
    fn reopening_a_partially_built_graph_resumes_like_an_uninterrupted_build() {
        let dir = TempDir::new().unwrap();
        let entries = bulk_entries(0, 300, 9600);
        let dead_before_build: Vec<String> =
            (95..100).map(|index| format!("key-{index}")).collect();
        let start = |path: &Path| {
            let db = open_writer(path);
            bulk_add(&db, &entries).unwrap();
            assert_eq!(db.bulk_remove(&dead_before_build).unwrap(), 5);
            assert_eq!(db.build_pending_graph(100).unwrap(), 100);
            assert!(db.remove("key-40").unwrap());
            db
        };
        let interrupted_path = dir.path().join("interrupted");
        let interrupted = start(&interrupted_path);
        interrupted.flush().unwrap();
        drop(interrupted);
        let control = start(&dir.path().join("control"));
        assert_eq!(control.build_pending_graph(usize::MAX).unwrap(), 200);
        let reopened = open_writer(&interrupted_path);
        assert_eq!(reopened.shared.graph_read().node_count(), 95);
        assert_eq!(reopened.shared.pending_graph_slots(), 200);
        assert_eq!(reopened.build_pending_graph(usize::MAX).unwrap(), 200);
        test_support::assert_identical_graphs(
            &reopened.shared.graph_read(),
            &control.shared.graph_read(),
        );
        assert_own_nearest(&reopened, &entries[250].0, &entries[250].1);
        assert!(reopened.search(&entries[40].1, &limit_params(1)).unwrap()[0].key != "key-40");
    }

    #[test]
    fn a_saved_graph_with_a_hole_below_its_last_node_is_completed_after_reopen() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let entries = bulk_entries(0, 300, 9700);
        {
            let db = open_writer(&path);
            bulk_add(&db, &entries).unwrap();
            assert_eq!(db.build_pending_graph(100).unwrap(), 100);
            {
                let st = db.shared.state_read();
                let mut graph = db.shared.graph_write();
                for slot in 200..300 {
                    graph.insert(slot, &st.arena);
                }
            }
            write_snapshot_now(&db.shared, &mut db.shared.writer_half()).unwrap();
        }
        let reopened = open_writer(&path);
        assert_eq!(reopened.shared.graph_read().node_count(), 200);
        assert_eq!(reopened.shared.pending_graph_slots(), 200);
        assert_eq!(reopened.build_pending_graph(150).unwrap(), 150);
        assert_eq!(reopened.shared.graph_read().node_count(), 300);
        assert_eq!(reopened.build_pending_graph(150).unwrap(), 50);
        assert_eq!(reopened.shared.graph_read().node_count(), 300);
        assert_own_nearest(&reopened, &entries[150].0, &entries[150].1);
        drop(reopened);
        let again = open_writer(&path);
        assert_eq!(again.shared.pending_graph_slots(), 0);
        assert_eq!(again.shared.graph_read().node_count(), 300);
    }

    #[test]
    fn exact_searches_do_not_wait_for_the_graph() {
        let dir = TempDir::new().unwrap();
        let db = open_writer(&dir.path().join("db"));
        let entries = bulk_entries(0, 200, 9500);
        bulk_add(&db, &entries).unwrap();
        let exact = SearchParams {
            exact: true,
            ..limit_params(3)
        };
        let held = db.shared.graph_write();
        let (sender, receiver) = std::sync::mpsc::channel();
        thread::scope(|scope| {
            scope.spawn(|| {
                let single = db.search(&entries[3].1, &exact).unwrap();
                let stored = db
                    .bulk_search_stored(std::slice::from_ref(&entries[4].0), 3, None, true, false)
                    .unwrap();
                sender.send((single, stored)).unwrap();
            });
            let (single, stored) = receiver
                .recv_timeout(Duration::from_secs(30))
                .expect("exact search waited for the graph");
            drop(held);
            assert_eq!(single[0].key, entries[3].0);
            assert_eq!(stored[0].matches.len(), 3);
        });
    }

    #[test]
    fn a_repacked_state_with_an_empty_graph_rebuilds_it_for_approx_searches() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        let entries = bulk_entries(0, 200, 640);
        let (keys, vectors): (Vec<String>, Vec<Vec<f32>>) = entries.iter().cloned().unzip();
        let attrs: Vec<Option<Vec<Attribute>>> = (0..200)
            .map(|index| (index % 3 == 0).then(|| sample_attrs(index)))
            .collect();
        db.bulk_add_with_attrs(&keys, &vectors, &attrs).unwrap();
        let removals: Vec<String> = (0..20).map(|index| format!("key-{}", index * 9)).collect();
        assert_eq!(db.bulk_remove(&removals).unwrap(), 20);
        let query = seeded_unit_vector(777, DIMS);
        let approx = limit_params(10);
        let exact = SearchParams {
            limit: Some(10),
            exact: true,
            ..SearchParams::default()
        };
        let expected = db.search(&query, &exact).unwrap();
        assert_eq!(expected.len(), 10);
        let stored_keys = vec![
            "key-1".to_string(),
            "key-50".to_string(),
            "key-100".to_string(),
        ];
        let expected_stored = db
            .bulk_search_stored(&stored_keys, 5, None, true, false)
            .unwrap();
        {
            let mut st = db.shared.state_write();
            let SearchState {
                arena,
                attrs,
                total_records,
                ..
            } = &mut *st;
            attrs.repack(arena.live_slots());
            arena.compact_in_place();
            *db.shared.graph_write() = Graph::new();
            *total_records = arena.live_count() as u64;
        }
        {
            let st = db.shared.state_read();
            assert_eq!(db.shared.graph_read().node_count(), 0);
            assert_eq!(st.arena.slot_count(), 180);
        }
        assert_eq!(db.len().unwrap(), 180);
        assert_eq!(db.search(&query, &approx).unwrap(), expected);
        assert_eq!(db.search(&query, &exact).unwrap(), expected);
        assert_eq!(
            db.bulk_search(std::slice::from_ref(&query), &approx)
                .unwrap(),
            vec![expected]
        );
        assert_eq!(
            db.bulk_search_stored(&stored_keys, 5, None, false, false)
                .unwrap(),
            expected_stored
        );
        for index in 0..200i64 {
            let key = format!("key-{index}");
            if index % 9 == 0 && index <= 171 {
                assert!(!db.contains(&key).unwrap());
                assert_eq!(db.get_attrs(&key).unwrap(), None);
            } else if index % 3 == 0 {
                assert_eq!(db.get_attrs(&key).unwrap().unwrap(), sample_attrs(index));
            } else {
                assert_eq!(db.get_attrs(&key).unwrap(), None);
            }
        }
    }

    #[test]
    fn stale_snapshot_left_by_interrupted_compaction_is_discarded_on_open() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 120, 210)).unwrap();
        db.flush().unwrap();
        let stale_snapshot = fs::read(snapshot_path(&path)).unwrap();
        let removals: Vec<String> = (0..64).map(|index| format!("key-{index}")).collect();
        assert_eq!(db.bulk_remove(&removals).unwrap(), 64);
        assert_eq!(db.stats().unwrap().dead_count, 0);
        drop(db);
        fs::write(snapshot_path(&path), &stale_snapshot).unwrap();
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 56);
        for index in 64..120u64 {
            assert_eq!(
                reopened.get(&format!("key-{index}")).unwrap().unwrap(),
                seeded_unit_vector(210 + index, DIMS)
            );
        }
        assert_own_nearest(&reopened, "key-100", &seeded_unit_vector(310, DIMS));
        let stats = reopened.stats().unwrap();
        assert_eq!(stats.dead_count, 0);
        let loaded = load_snapshot(&path, generation_of(&path), None).unwrap();
        assert_eq!(loaded.covered_log_offset, stats.log_bytes);
        assert_ne!(fs::read(snapshot_path(&path)).unwrap(), stale_snapshot);
    }

    #[test]
    fn writer_open_reinitializes_a_file_shorter_than_the_header() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let partial = [0x45u8, 0x56, 0x44, 0x42, 0x01, 0x00, 0x00];
        fs::write(&path, partial).unwrap();
        let db = open_writer(&path);
        assert!(db.is_empty().unwrap());
        assert_eq!(db.stats().unwrap().log_bytes, 32);
        db.add("fresh", &seeded_unit_vector(11, DIMS)).unwrap();
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 1);
        assert_own_nearest(&reopened, "fresh", &seeded_unit_vector(11, DIMS));
    }

    #[test]
    fn read_only_open_of_a_short_file_is_empty_and_unaltered() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let partial = [0x45u8, 0x56, 0x44, 0x42, 0x01, 0x00, 0x00];
        fs::write(&path, partial).unwrap();
        let db = VecDb::open_read_only(&path, I8_DIMS, Some(StorageKind::I8)).unwrap();
        assert!(db.is_empty().unwrap());
        assert_eq!(db.stats().unwrap().log_bytes, 0);
        assert_eq!(fs::read(&path).unwrap(), partial);
        assert!(!snapshot_exists(&path));
        assert!(!lock_path(&path).exists());
    }

    #[test]
    fn promote_compacted_log_replaces_the_log_durably() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        drop(Log::create(&path, DIMS, StorageKind::F32, None).unwrap());
        let old_generation = generation_of(&path);
        let temp = temp_sibling(&path);
        drop(Log::create(&temp, DIMS, StorageKind::F32, None).unwrap());
        let new_generation = generation_of(&temp);
        promote_compacted_log(&temp, &path).unwrap();
        assert!(!temp.exists());
        assert_eq!(generation_of(&path), new_generation);
        assert_ne!(generation_of(&path), old_generation);
        let log = open_existing_writer_log(&path, DIMS, StorageKind::F32, None).unwrap();
        assert_eq!(log.generation(), new_generation);
        drop(log);
        assert!(matches!(
            promote_compacted_log(&temp, &path),
            Err(VecDbError::Io { .. })
        ));
        assert_eq!(generation_of(&path), new_generation);
    }

    #[test]
    fn restore_writer_mode_reinstalls_the_kept_lock_and_reenables_writes() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 3, 260)).unwrap();
        let WriterState {
            lock,
            log,
            mutations_since_snapshot,
            ..
        } = take_writer(&db);
        let checkpoint = log.checkpoint();
        drop(log);
        assert_eq!(mutations_since_snapshot, 3);
        assert!(is_degraded(&db));
        let vector = seeded_unit_vector(4, DIMS);
        assert!(matches!(
            db.add("blocked", &vector),
            Err(VecDbError::ReadOnly)
        ));
        assert!(matches!(
            WriterLock::acquire(&path),
            Err(VecDbError::Locked(_))
        ));
        {
            let mut half = db.shared.writer_half();
            restore_writer_mode(
                &db.shared,
                &mut half,
                lock,
                None,
                mutations_since_snapshot,
                checkpoint,
            )
            .unwrap();
        }
        assert_eq!(mutations(&db), 3);
        db.add("after", &vector).unwrap();
        assert!(matches!(
            WriterLock::acquire(&path),
            Err(VecDbError::Locked(_))
        ));
        assert_eq!(db.len().unwrap(), 4);
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 4);
        assert!(reopened.contains("after").unwrap());
    }

    #[test]
    fn restore_writer_mode_replays_writes_made_while_the_log_was_closed() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("first", &basis_vector(0)).unwrap();
        db.flush().unwrap();
        let WriterState { lock, log, .. } = take_writer(&db);
        let checkpoint = log.checkpoint();
        drop(log);
        let mut foreign = open_existing_writer_log(&path, DIMS, StorageKind::F32, None).unwrap();
        foreign
            .append(&[LogEntry::Add {
                key: "foreign",
                vector: VectorPayload::F32(&basis_vector(1)),
                attrs: &[],
            }])
            .unwrap();
        drop(foreign);
        {
            let mut half = db.shared.writer_half();
            restore_writer_mode(&db.shared, &mut half, lock, None, 0, checkpoint).unwrap();
        }
        assert!(db.contains("foreign").unwrap());
        assert_own_nearest(&db, "foreign", &basis_vector(1));
        db.add("after", &basis_vector(2)).unwrap();
        db.flush().unwrap();
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 3);
        assert_own_nearest(&reopened, "foreign", &basis_vector(1));
    }

    #[test]
    fn restore_writer_mode_reloads_a_new_generation_of_the_same_length() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("first", &basis_vector(0)).unwrap();
        db.flush().unwrap();
        let WriterState { lock, log, .. } = take_writer(&db);
        let checkpoint = log.checkpoint();
        let old_len = log.current_end_offset();
        drop(log);
        fs::remove_file(&path).unwrap();
        let mut replacement = Log::create(&path, DIMS, StorageKind::F32, None).unwrap();
        replacement
            .append(&[LogEntry::Add {
                key: "other",
                vector: VectorPayload::F32(&basis_vector(1)),
                attrs: &[],
            }])
            .unwrap();
        assert_eq!(replacement.current_end_offset(), old_len);
        drop(replacement);
        {
            let mut half = db.shared.writer_half();
            restore_writer_mode(&db.shared, &mut half, lock, None, 0, checkpoint).unwrap();
        }
        assert!(!db.contains("first").unwrap());
        assert_own_nearest(&db, "other", &basis_vector(1));
        db.add("after", &basis_vector(2)).unwrap();
        db.flush().unwrap();
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 2);
        assert!(!reopened.contains("first").unwrap());
        assert_own_nearest(&reopened, "other", &basis_vector(1));
    }

    #[cfg(any(unix, windows))]
    #[test]
    fn restore_writer_mode_cannot_rejoin_an_alias_writer() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let alias = dir.path().join("alias");
        let db = open_writer(&path);
        db.add("first", &basis_vector(0)).unwrap();
        fs::hard_link(&path, &alias).unwrap();
        let WriterState { lock, log, .. } = take_writer(&db);
        let checkpoint = log.checkpoint();
        drop(log);
        let foreign = open_writer(&alias);
        foreign.add("other", &basis_vector(1)).unwrap();
        {
            let mut half = db.shared.writer_half();
            assert!(matches!(
                restore_writer_mode(&db.shared, &mut half, lock, None, 1, checkpoint),
                Err(VecDbError::Locked(_))
            ));
        }
        assert!(matches!(
            db.add("lost", &basis_vector(2)),
            Err(VecDbError::ReadOnly)
        ));
        drop(db);
        foreign.add("after", &basis_vector(2)).unwrap();
        drop(foreign);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 3);
        assert!(!reopened.contains("lost").unwrap());
        assert_own_nearest(&reopened, "after", &basis_vector(2));
    }

    #[test]
    fn restore_writer_mode_preserves_a_truncated_header_and_disables_writes() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("first", &basis_vector(0)).unwrap();
        let WriterState { lock, log, .. } = take_writer(&db);
        let checkpoint = log.checkpoint();
        drop(log);
        let bytes = b"EVDB";
        fs::write(&path, bytes).unwrap();
        {
            let mut half = db.shared.writer_half();
            assert!(matches!(
                restore_writer_mode(&db.shared, &mut half, lock, None, 1, checkpoint),
                Err(VecDbError::Corrupt(_))
            ));
        }
        assert!(matches!(
            db.add("after", &basis_vector(1)),
            Err(VecDbError::ReadOnly)
        ));
        drop(db);
        assert_eq!(fs::read(&path).unwrap(), bytes);
    }

    #[test]
    fn restore_writer_mode_degrades_to_accurate_read_only_when_reopen_fails() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 3, 270)).unwrap();
        let WriterState { lock, log, .. } = take_writer(&db);
        let checkpoint = log.checkpoint();
        drop(log);
        let mut bytes = fs::read(&path).unwrap();
        bytes[20] ^= 0x5A;
        fs::write(&path, &bytes).unwrap();
        {
            let mut half = db.shared.writer_half();
            assert!(matches!(
                restore_writer_mode(&db.shared, &mut half, lock, None, 3, checkpoint),
                Err(VecDbError::Corrupt(_))
            ));
            assert!(
                matches!(half.mode, WriterMode::ReadOnly { log_bytes } if log_bytes == bytes.len() as u64)
            );
        }
        assert_eq!(db.stats().unwrap().log_bytes, bytes.len() as u64);
        let vector = seeded_unit_vector(5, DIMS);
        assert!(matches!(db.add("x", &vector), Err(VecDbError::ReadOnly)));
    }

    #[test]
    fn snapshot_failure_degrades_the_write_and_flush_still_errors() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("seed", &seeded_unit_vector(1, DIMS)).unwrap();
        fs::create_dir(snapshot_path(&path)).unwrap();
        set_mutations(&db, 4999);
        record(&db, 1, Instant::now()).unwrap();
        assert_eq!(mutations(&db), 5000);
        assert!(matches!(db.flush(), Err(VecDbError::Io { .. })));
        db.add("more", &seeded_unit_vector(2, DIMS)).unwrap();
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 2);
        assert!(reopened.contains("seed").unwrap());
        assert!(reopened.contains("more").unwrap());
    }

    #[test]
    fn failed_compaction_keeps_the_write_ok_and_backs_off() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 100, 280)).unwrap();
        let generation_before = generation_of(&path);
        fs::create_dir(temp_sibling(&path)).unwrap();
        let removals: Vec<String> = (0..64).map(|index| format!("key-{index}")).collect();
        assert_eq!(db.bulk_remove(&removals).unwrap(), 64);
        assert_eq!(db.stats().unwrap().dead_count, 128);
        assert_eq!(generation_of(&path), generation_before);
        db.add("probe", &seeded_unit_vector(7, DIMS)).unwrap();
        assert!(matches!(
            WriterLock::acquire(&path),
            Err(VecDbError::Locked(_))
        ));
        fs::remove_dir(temp_sibling(&path)).unwrap();
        bulk_add(&db, &bulk_entries(64, 36, 290)).unwrap();
        assert_eq!(db.stats().unwrap().dead_count, 164);
        assert_eq!(generation_of(&path), generation_before);
        bulk_add(&db, &bulk_entries(64, 28, 295)).unwrap();
        assert_eq!(db.stats().unwrap().dead_count, 0);
        assert_ne!(generation_of(&path), generation_before);
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 37);
        assert!(reopened.contains("probe").unwrap());
        assert!(reopened.contains("key-64").unwrap());
        assert!(!reopened.contains("key-0").unwrap());
    }

    #[test]
    fn failed_post_compaction_snapshot_leaves_the_state_dirty_until_flush_succeeds() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 100, 970)).unwrap();
        fs::create_dir(snapshot_path(&path)).unwrap();
        let removals: Vec<String> = (0..64).map(|index| format!("key-{index}")).collect();
        assert_eq!(db.bulk_remove(&removals).unwrap(), 64);
        let stats = db.stats().unwrap();
        assert_eq!(stats.live_count, 36);
        assert_eq!(stats.dead_count, 0);
        assert_eq!(stats.records_since_snapshot, 36);
        assert!(matches!(db.flush(), Err(VecDbError::Io { .. })));
        assert_eq!(db.stats().unwrap().records_since_snapshot, 36);
        drop(db);
        let blocked = open_writer(&path);
        assert_eq!(blocked.len().unwrap(), 36);
        assert!(blocked.contains("key-64").unwrap());
        assert!(!blocked.contains("key-0").unwrap());
        assert_eq!(blocked.stats().unwrap().records_since_snapshot, 36);
        fs::remove_dir(snapshot_path(&path)).unwrap();
        blocked.flush().unwrap();
        assert_eq!(blocked.stats().unwrap().records_since_snapshot, 0);
        assert!(snapshot_exists(&path));
        drop(blocked);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 36);
        assert_own_nearest(&reopened, "key-99", &seeded_unit_vector(970 + 99, DIMS));
    }

    #[test]
    fn open_succeeds_and_serves_data_when_the_snapshot_cannot_be_written() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 5, 300)).unwrap();
        drop(db);
        fs::create_dir(snapshot_path(&path)).unwrap();
        let db = open_writer(&path);
        assert_eq!(db.len().unwrap(), 5);
        assert_own_nearest(&db, "key-2", &seeded_unit_vector(302, DIMS));
        assert!(matches!(db.flush(), Err(VecDbError::Io { .. })));
        drop(db);
        fs::remove_dir(snapshot_path(&path)).unwrap();
        drop(open_writer(&path));
        assert!(snapshot_exists(&path));
    }

    #[test]
    fn reset_empties_the_db_and_keeps_it_usable() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 20, 180)).unwrap();
        db.flush().unwrap();
        let generation_before = generation_of(&path);
        db.reset().unwrap();
        assert!(db.is_empty().unwrap());
        assert!(!snapshot_exists(&path));
        assert_ne!(generation_of(&path), generation_before);
        assert_eq!(fs::metadata(&path).unwrap().len(), 32);
        assert_eq!(
            db.stats().unwrap(),
            Stats {
                live_count: 0,
                dead_count: 0,
                dims: DIMS,
                storage: StorageKind::F32,
                log_bytes: 32,
                records_since_snapshot: 0,
                approximate_memory_bytes: 0,
            }
        );
        db.add("again", &seeded_unit_vector(2, DIMS)).unwrap();
        assert_own_nearest(&db, "again", &seeded_unit_vector(2, DIMS));
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 1);
        assert!(reopened.contains("again").unwrap());
        assert!(!reopened.contains("key-0").unwrap());
    }

    #[test]
    fn reset_via_one_handle_keeps_aliases_live() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let first = open_writer(&path);
        let second = VecDb::open(&path, DIMS, Some(StorageKind::F32)).unwrap();
        bulk_add(&first, &bulk_entries(0, 10, 220)).unwrap();
        assert_eq!(second.len().unwrap(), 10);
        second.reset().unwrap();
        assert!(first.is_empty().unwrap());
        assert!(!first.contains("key-0").unwrap());
        let fresh = seeded_unit_vector(6, DIMS);
        first.add("fresh", &fresh).unwrap();
        assert!(second.contains("fresh").unwrap());
        assert_eq!(second.len().unwrap(), 1);
        assert_own_nearest(&second, "fresh", &fresh);
    }

    #[test]
    fn failed_reset_with_the_log_gone_becomes_an_accurate_empty_instance() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 5, 310)).unwrap();
        fs::create_dir(snapshot_path(&path)).unwrap();
        assert!(matches!(db.reset(), Err(VecDbError::Io { .. })));
        assert!(!path.exists());
        assert!(db.is_empty().unwrap());
        assert_eq!(db.len().unwrap(), 0);
        assert!(!db.contains("key-0").unwrap());
        assert_eq!(db.stats().unwrap().log_bytes, 0);
        let vector = seeded_unit_vector(1, DIMS);
        assert!(matches!(db.add("x", &vector), Err(VecDbError::ReadOnly)));
        assert!(db.search(&vector, &limit_params(3)).unwrap().is_empty());
        drop(db);
        fs::remove_dir(snapshot_path(&path)).unwrap();
        let reopened = open_writer(&path);
        assert!(reopened.is_empty().unwrap());
    }

    #[cfg(unix)]
    #[test]
    fn failed_reset_that_cannot_remove_the_log_keeps_the_writer_and_data() {
        use std::os::unix::fs::PermissionsExt;

        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 5, 320)).unwrap();
        fs::set_permissions(dir.path(), fs::Permissions::from_mode(0o555)).unwrap();
        let outcome = db.reset();
        fs::set_permissions(dir.path(), fs::Permissions::from_mode(0o755)).unwrap();
        let Err(VecDbError::Io { .. }) = outcome else {
            return;
        };
        assert_eq!(db.len().unwrap(), 5);
        assert!(db.contains("key-0").unwrap());
        assert_eq!(db.stats().unwrap().records_since_snapshot, 5);
        db.add("after", &seeded_unit_vector(6, DIMS)).unwrap();
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 6);
        assert!(reopened.contains("key-4").unwrap());
        assert!(reopened.contains("after").unwrap());
    }

    #[test]
    fn reset_recovery_over_a_recreated_log_clears_memory_to_match_disk() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 5, 330)).unwrap();
        let WriterState { lock, log, .. } = take_writer(&db);
        let old_checkpoint = log.checkpoint();
        drop(log);
        remove_data_files(&path).unwrap();
        drop(Log::create(&path, DIMS, StorageKind::F32, None).unwrap());
        {
            let mut half = db.shared.writer_half();
            recover_after_failed_reset(&db.shared, &mut half, lock, old_checkpoint, 5);
        }
        assert!(db.is_empty().unwrap());
        assert!(!db.contains("key-0").unwrap());
        assert_eq!(db.stats().unwrap().log_bytes, 32);
        assert_eq!(db.stats().unwrap().records_since_snapshot, 0);
        db.add("fresh", &seeded_unit_vector(7, DIMS)).unwrap();
        assert_eq!(db.len().unwrap(), 1);
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 1);
        assert!(reopened.contains("fresh").unwrap());
        assert!(!reopened.contains("key-0").unwrap());
    }

    #[test]
    fn delete_removes_data_files_and_keeps_the_lock_sidecar() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 5, 190)).unwrap();
        db.flush().unwrap();
        fs::write(temp_sibling(&path), [7u8; 10]).unwrap();
        assert!(path.exists());
        assert!(snapshot_exists(&path));
        assert!(lock_path(&path).exists());
        db.delete().unwrap();
        assert!(!path.exists());
        assert!(!snapshot_exists(&path));
        assert!(!temp_sibling(&path).exists());
        assert!(lock_path(&path).exists());
    }

    #[test]
    fn reopen_after_delete_reuses_the_persistent_lock_sidecar() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("doomed", &seeded_unit_vector(2, DIMS)).unwrap();
        db.delete().unwrap();
        assert!(lock_path(&path).exists());
        #[cfg(unix)]
        let sidecar_inode = {
            use std::os::unix::fs::MetadataExt;
            fs::metadata(lock_path(&path)).unwrap().ino()
        };
        let reopened = open_writer(&path);
        assert!(reopened.is_empty().unwrap());
        assert!(matches!(
            WriterLock::acquire(&path),
            Err(VecDbError::Locked(_))
        ));
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            assert_eq!(fs::metadata(lock_path(&path)).unwrap().ino(), sidecar_inode);
        }
        reopened.add("fresh", &seeded_unit_vector(3, DIMS)).unwrap();
        drop(reopened);
        let third = open_writer(&path);
        assert_eq!(third.len().unwrap(), 1);
        assert!(third.contains("fresh").unwrap());
        assert!(lock_path(&path).exists());
    }

    #[test]
    fn delete_releases_the_writer_lock_before_retiring_the_slot_marker() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("doomed", &seeded_unit_vector(5, DIMS)).unwrap();
        let key = registry_key_for(&path).unwrap();
        let slot = existing_path_slot(&key).unwrap();
        let marker_blocked = lock_slot(&slot);
        let deleter = thread::spawn(move || db.delete());
        let deadline = Instant::now() + Duration::from_secs(30);
        while path.exists() {
            assert!(Instant::now() < deadline);
            thread::yield_now();
        }
        let mut reacquired = WriterLock::acquire(&path);
        while reacquired.is_err() && Instant::now() < deadline {
            reacquired = WriterLock::acquire(&path);
        }
        assert!(marker_blocked.holds_live());
        drop(reacquired.unwrap());
        drop(marker_blocked);
        deleter.join().unwrap().unwrap();
        assert!(lock_slot(&slot).live.is_none());
    }

    #[test]
    fn delete_leaves_surviving_handles_closed() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let first = open_writer(&path);
        bulk_add(&first, &bulk_entries(0, 5, 400)).unwrap();
        first.flush().unwrap();
        let survivor = VecDb::open(&path, DIMS, Some(StorageKind::F32)).unwrap();
        let observer = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert_key_reads_open(&first, "key-0", 5);
        assert_key_reads_open(&survivor, "key-0", 5);
        assert_key_reads_open(&observer, "key-0", 5);
        first.delete().unwrap();
        assert!(!path.exists());
        assert!(!snapshot_exists(&path));
        assert!(lock_path(&path).exists());
        let query = seeded_unit_vector(1, DIMS);
        assert!(matches!(
            survivor.search(&query, &limit_params(3)),
            Err(VecDbError::Closed)
        ));
        assert!(matches!(
            survivor.bulk_search(std::slice::from_ref(&query), &limit_params(3)),
            Err(VecDbError::Closed)
        ));
        assert!(matches!(
            survivor.bulk_search_stored(&["key-0".to_string()], 3, None, false, false),
            Err(VecDbError::Closed)
        ));
        assert!(matches!(survivor.add("x", &query), Err(VecDbError::Closed)));
        assert!(matches!(
            bulk_add(&survivor, &bulk_entries(0, 2, 401)),
            Err(VecDbError::Closed)
        ));
        assert!(matches!(survivor.remove("key-0"), Err(VecDbError::Closed)));
        assert!(matches!(survivor.stats(), Err(VecDbError::Closed)));
        assert!(matches!(survivor.flush(), Err(VecDbError::Closed)));
        assert!(matches!(survivor.reset(), Err(VecDbError::Closed)));
        assert!(matches!(
            observer.search(&query, &limit_params(3)),
            Err(VecDbError::Closed)
        ));
        assert_key_reads_closed(&survivor);
        assert_key_reads_closed(&observer);
        assert!(matches!(survivor.delete(), Err(VecDbError::Closed)));
        let fresh = open_writer(&path);
        assert!(fresh.is_empty().unwrap());
        fresh.add("anew", &query).unwrap();
        assert_key_reads_open(&fresh, "anew", 1);
    }

    #[test]
    fn concurrent_bulk_add_with_live_readers_and_flush() {
        const READERS: usize = 3;
        const BULK: usize = 2000;
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let writer = open_writer(&path);
        let pre = bulk_entries(10_000, 50, 900);
        bulk_add(&writer, &pre).unwrap();
        let bulk = bulk_entries(0, BULK, 700);
        let expected: Arc<HashMap<String, Vec<f32>>> =
            Arc::new(pre.iter().chain(bulk.iter()).cloned().collect());
        let stop = Arc::new(AtomicBool::new(false));
        let barrier = Arc::new(Barrier::new(READERS + 2));
        let mut readers = Vec::new();
        for reader_index in 0..READERS {
            let handle = VecDb::open(&path, DIMS, Some(StorageKind::F32)).unwrap();
            let stop = Arc::clone(&stop);
            let barrier = Arc::clone(&barrier);
            let expected = Arc::clone(&expected);
            readers.push(thread::spawn(move || {
                let query = seeded_unit_vector(31_337 + reader_index as u64, DIMS);
                barrier.wait();
                let mut iterations = 0usize;
                loop {
                    let found = handle.search(&query, &limit_params(8)).unwrap();
                    for entry in &found {
                        let vector = handle.get(&entry.key).unwrap().unwrap();
                        assert_eq!(&vector, expected.get(&entry.key).unwrap());
                    }
                    iterations += 1;
                    if stop.load(Ordering::Relaxed) {
                        break;
                    }
                }
                (handle, iterations)
            }));
        }
        let flusher = {
            let handle = VecDb::open(&path, DIMS, Some(StorageKind::F32)).unwrap();
            let stop = Arc::clone(&stop);
            let barrier = Arc::clone(&barrier);
            thread::spawn(move || {
                barrier.wait();
                let mut flushes = 0usize;
                loop {
                    handle.flush().unwrap();
                    flushes += 1;
                    if stop.load(Ordering::Relaxed) {
                        break;
                    }
                }
                flushes
            })
        };
        barrier.wait();
        bulk_add(&writer, &bulk).unwrap();
        stop.store(true, Ordering::Relaxed);
        for reader in readers {
            let (handle, iterations) = reader.join().unwrap();
            assert!(iterations > 0);
            assert_eq!(handle.len().unwrap(), 50 + BULK);
            assert!(handle.contains("key-0").unwrap());
            assert!(handle.contains(&format!("key-{}", BULK - 1)).unwrap());
            assert!(handle.contains("key-10000").unwrap());
        }
        assert!(flusher.join().unwrap() > 0);
        assert_eq!(writer.len().unwrap(), 50 + BULK);
        assert_eq!(writer.stats().unwrap().live_count, 50 + BULK);
    }

    #[test]
    fn searches_continue_while_a_compaction_is_in_flight() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 300, 500)).unwrap();
        let removals: Vec<String> = (0..30).map(|index| format!("key-{index}")).collect();
        assert_eq!(db.bulk_remove(&removals).unwrap(), 30);
        assert_eq!(db.stats().unwrap().dead_count, 60);
        let generation_before = generation_of(&path);
        let query = seeded_unit_vector(4242, DIMS);
        let exact = SearchParams {
            limit: Some(10),
            exact: true,
            ..SearchParams::default()
        };
        let before = db.search(&query, &exact).unwrap();
        assert_eq!(before.len(), 10);
        let held = db.shared.state_read();
        let shared = Arc::clone(&db.shared);
        let compactor = thread::spawn(move || {
            let mut half = shared.writer_half();
            compact(&shared, &mut half)
        });
        let deadline = Instant::now() + Duration::from_secs(60);
        while generation_of(&path) == generation_before {
            assert!(Instant::now() < deadline);
            thread::yield_now();
        }
        let packed = held.arena.pack_query(&query).unwrap();
        for _ in 0..25 {
            let during = graph_search(&db.shared.graph_read(), &held.arena, &packed, &exact, None);
            assert_eq!(during, before);
        }
        assert!(!compactor.is_finished());
        drop(held);
        compactor.join().unwrap().unwrap();
        assert_ne!(generation_of(&path), generation_before);
        let stats = db.stats().unwrap();
        assert_eq!(stats.dead_count, 0);
        assert_eq!(stats.live_count, 270);
        assert_eq!(db.search(&query, &exact).unwrap(), before);
        assert!(!db.contains("key-0").unwrap());
        assert!(db.contains("key-30").unwrap());
    }

    #[test]
    fn non_finite_vectors_are_rejected_without_partial_state() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("key-0", &seeded_unit_vector(0, DIMS)).unwrap();
        let log_bytes = db.stats().unwrap().log_bytes;
        for bad_value in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
            let mut bad = seeded_unit_vector(9, DIMS);
            bad[3] = bad_value;
            assert!(matches!(
                db.add("bad", &bad),
                Err(VecDbError::InvalidVector(_))
            ));
            assert!(!db.contains("bad").unwrap());
        }
        let mut infected = bulk_entries(10, 3, 200);
        infected[1].1[0] = f32::INFINITY;
        assert!(matches!(
            bulk_add(&db, &infected),
            Err(VecDbError::InvalidVector(_))
        ));
        assert_eq!(db.len().unwrap(), 1);
        assert!(!db.contains("key-10").unwrap());
        assert!(!db.contains("key-12").unwrap());
        assert_eq!(db.stats().unwrap().log_bytes, log_bytes);
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.len().unwrap(), 1);
        assert!(reopened.contains("key-0").unwrap());
        assert!(!reopened.contains("bad").unwrap());
    }

    #[test]
    fn cosine_indexes_keep_taking_vectors_off_the_unit_sphere() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = VecDb::open(&path, DIMS, Some(StorageKind::F32)).unwrap();
        let half = scaled(&seeded_unit_vector(1, DIMS), 0.5);
        db.add("half", &half).unwrap();
        let batch: Vec<(String, Vec<f32>)> = bulk_entries(10, 3, 200)
            .into_iter()
            .map(|(key, vector)| (key, scaled(&vector, 0.5)))
            .collect();
        bulk_add(&db, &batch).unwrap();
        assert!(db.contains("half").unwrap());
        assert_eq!(db.len().unwrap(), 4);
    }

    #[test]
    fn bulk_search_matches_per_query_search() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 200, 640)).unwrap();
        let allowed = vec![
            "key-3".to_string(),
            "key-77".to_string(),
            "key-77".to_string(),
            "key-150".to_string(),
            "absent".to_string(),
        ];
        let queries: Vec<Vec<f32>> = (0..6)
            .map(|index| seeded_unit_vector(9000 + index, DIMS))
            .collect();
        for shape in search_shapes(allowed) {
            let bulk = db.bulk_search(&queries, &shape).unwrap();
            assert_eq!(bulk.len(), queries.len());
            for (query, matches) in queries.iter().zip(&bulk) {
                assert_eq!(matches, &db.search(query, &shape).unwrap());
            }
        }
        assert!(matches!(
            db.bulk_search(&queries, &SearchParams::default()),
            Err(VecDbError::UnboundedSearch)
        ));
        for bad_distance in [f32::NAN, f32::INFINITY, -0.5] {
            let degenerate = SearchParams {
                limit: Some(3),
                max_distance: Some(bad_distance),
                ..SearchParams::default()
            };
            let empties = db.bulk_search(&queries, &degenerate).unwrap();
            assert_eq!(empties.len(), queries.len());
            assert!(empties.iter().all(Vec::is_empty));
        }
        let empty_allowed = SearchParams {
            limit: Some(5),
            allowed_keys: Some(Vec::new()),
            ..SearchParams::default()
        };
        let none_allowed = db.bulk_search(&queries, &empty_allowed).unwrap();
        assert_eq!(none_allowed.len(), queries.len());
        assert!(none_allowed.iter().all(Vec::is_empty));
        for query in &queries {
            assert!(db.search(query, &empty_allowed).unwrap().is_empty());
        }
        assert!(db.bulk_search(&[], &limit_params(3)).unwrap().is_empty());
    }

    #[test]
    fn bulk_search_varied_matches_per_query_search() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 200, 640)).unwrap();
        let queries: Vec<Vec<f32>> = (0..5)
            .map(|index| seeded_unit_vector(9600 + index, DIMS))
            .collect();
        let params = vec![
            SearchParams {
                limit: Some(8),
                max_distance: Some(2.0),
                exact: true,
                ..SearchParams::default()
            },
            SearchParams {
                limit: Some(4),
                max_distance: Some(0.9),
                exact: true,
                ..SearchParams::default()
            },
            SearchParams {
                limit: None,
                max_distance: Some(1.05),
                exact: true,
                ..SearchParams::default()
            },
            SearchParams {
                limit: Some(6),
                exact: true,
                allowed_keys: Some(vec![
                    "key-3".to_string(),
                    "key-77".to_string(),
                    "key-150".to_string(),
                    "absent".to_string(),
                ]),
                ..SearchParams::default()
            },
            SearchParams {
                limit: Some(3),
                max_distance: Some(-0.25),
                exact: true,
                ..SearchParams::default()
            },
        ];
        let varied = db.bulk_search_varied(&queries, &params).unwrap();
        assert_eq!(varied.len(), queries.len());
        for ((query, shape), matches) in queries.iter().zip(&params).zip(&varied) {
            assert_eq!(matches, &db.search(query, shape).unwrap());
        }
        assert_eq!(varied[0].len(), 8);
        assert!(varied[4].is_empty());
        assert!(varied[..4].iter().all(|matches| !matches.is_empty()));
        let approx: Vec<SearchParams> = params
            .iter()
            .cloned()
            .map(|shape| SearchParams {
                exact: false,
                ..shape
            })
            .collect();
        let approx_varied = db.bulk_search_varied(&queries, &approx).unwrap();
        for ((query, shape), matches) in queries.iter().zip(&approx).zip(&approx_varied) {
            assert_eq!(matches, &db.search(query, shape).unwrap());
        }
        assert!(approx_varied[4].is_empty());
        let mut unbounded = params.clone();
        unbounded[2] = SearchParams::default();
        assert!(matches!(
            db.bulk_search_varied(&queries, &unbounded),
            Err(VecDbError::UnboundedSearch)
        ));
        assert!(matches!(
            db.bulk_search_varied(&queries, &params[..3]),
            Err(VecDbError::LengthMismatch {
                keys: 5,
                vectors: 3
            })
        ));
        assert!(db.bulk_search_varied(&[], &[]).unwrap().is_empty());
    }

    #[test]
    fn bulk_search_stored_preserves_order_skips_absent_and_excludes_self() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 40, 820)).unwrap();
        let twin = seeded_unit_vector(31_000, DIMS);
        db.add("twin-a", &twin).unwrap();
        db.add("twin-b", &twin).unwrap();
        let input = vec![
            "key-5".to_string(),
            "missing".to_string(),
            "twin-a".to_string(),
            "key-0".to_string(),
            "key-31".to_string(),
        ];
        for exact in [false, true] {
            let results = db
                .bulk_search_stored(&input, 4, None, exact, false)
                .unwrap();
            let found: Vec<&str> = results.iter().map(|entry| entry.key.as_str()).collect();
            assert_eq!(found, vec!["key-5", "twin-a", "key-0", "key-31"]);
            for entry in &results {
                assert_eq!(entry.matches.len(), 4);
                assert!(entry.matches.iter().all(|found| found.key != entry.key));
            }
            assert_eq!(results[1].matches[0].key, "twin-b");
            assert!(results[1].matches[0].distance.abs() < 1.0e-6);
        }
        assert!(
            db.bulk_search_stored(&[], 3, None, false, false)
                .unwrap()
                .is_empty()
        );
        let absent = vec!["nope".to_string(), "nada".to_string()];
        assert!(
            db.bulk_search_stored(&absent, 3, None, true, true)
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn for_each_stored_search_visits_each_stored_key_once_in_input_order() {
        let dir = TempDir::new().unwrap();
        let db = open_writer(&dir.path().join("db"));
        bulk_add(&db, &bulk_entries(0, 30, 840)).unwrap();
        let input: Vec<String> = ["key-7", "missing", "key-3", "key-21"]
            .map(String::from)
            .to_vec();
        for exact in [false, true] {
            let mut visited = Vec::new();
            db.for_each_stored_search(&input, 5, None, exact, true, |key, matches| {
                assert_eq!(matches.len(), 2);
                assert!(
                    matches
                        .iter()
                        .all(|found| found.key != key && input.contains(&found.key))
                );
                visited.push(key.to_owned());
            })
            .unwrap();
            assert_eq!(visited, ["key-7", "key-3", "key-21"]);
        }
    }

    #[test]
    fn stored_search_among_candidates_finds_neighbours_only_among_them() {
        let dir = TempDir::new().unwrap();
        let db = open_writer(&dir.path().join("db"));
        bulk_add(&db, &bulk_entries(0, 30, 870)).unwrap();
        let keys: Vec<String> = ["key-2", "missing", "key-9"].map(String::from).to_vec();
        let candidates: Vec<String> = (0..12)
            .map(|index| format!("key-{index}"))
            .chain(["absent".to_string()])
            .collect();
        for exact in [false, true] {
            let mut visited = Vec::new();
            db.for_each_stored_search_among(&keys, &candidates, 20, exact, |key, matches| {
                assert_eq!(matches.len(), 11);
                assert!(
                    matches
                        .iter()
                        .all(|found| found.key != key && candidates.contains(&found.key))
                );
                visited.push(key.to_owned());
            })
            .unwrap();
            assert_eq!(visited, ["key-2", "key-9"]);
        }
    }

    #[test]
    fn bulk_search_stored_restricts_to_input_only_when_asked() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 30, 860)).unwrap();
        let input: Vec<String> = (1..=4).map(|index| format!("key-{index}")).collect();
        for exact in [false, true] {
            let restricted = db
                .bulk_search_stored(&input, 10, None, exact, true)
                .unwrap();
            assert_eq!(restricted.len(), 4);
            for entry in &restricted {
                assert_eq!(entry.matches.len(), 3);
                assert!(
                    entry
                        .matches
                        .iter()
                        .all(|found| input.contains(&found.key) && found.key != entry.key)
                );
            }
            let open = db
                .bulk_search_stored(&input, 10, None, exact, false)
                .unwrap();
            assert!(open.iter().all(|entry| entry.matches.len() == 10));
            assert!(open.iter().any(|entry| {
                entry
                    .matches
                    .iter()
                    .any(|found| !input.contains(&found.key))
            }));
        }
    }

    #[test]
    fn bulk_search_stored_applies_the_distance_cut() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("center", &basis_vector(0)).unwrap();
        let mut close = basis_vector(0);
        close[0] = 0.99;
        close[1] = (1.0f32 - 0.99 * 0.99).sqrt();
        db.add("close", &close).unwrap();
        for axis in 2..10 {
            db.add(&format!("far-{axis}"), &basis_vector(axis)).unwrap();
        }
        let center = vec!["center".to_string()];
        for exact in [false, true] {
            let cut = db
                .bulk_search_stored(&center, 5, Some(0.5), exact, false)
                .unwrap();
            assert_eq!(cut[0].matches.len(), 1);
            assert_eq!(cut[0].matches[0].key, "close");
            let uncut = db
                .bulk_search_stored(&center, 20, Some(0.5), exact, false)
                .unwrap();
            assert_eq!(uncut[0].matches.len(), 1);
            let complete = db
                .bulk_search_stored(&center, 9, None, exact, false)
                .unwrap();
            assert_eq!(complete[0].matches.len(), 9);
            let whole_index = db
                .bulk_search_stored(&center, 10, None, exact, false)
                .unwrap();
            assert_eq!(whole_index[0].matches.len(), 9);
            for bad_distance in [f32::NAN, f32::INFINITY, -0.5] {
                let degenerate = db
                    .bulk_search_stored(&center, 5, Some(bad_distance), exact, false)
                    .unwrap();
                assert_eq!(degenerate.len(), 1);
                assert!(degenerate[0].matches.is_empty());
            }
        }
    }

    #[test]
    fn bulk_search_stored_on_a_single_entry_index_finds_nothing() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("solo", &seeded_unit_vector(5, DIMS)).unwrap();
        let input = vec!["solo".to_string()];
        for exact in [false, true] {
            for restrict in [false, true] {
                let results = db
                    .bulk_search_stored(&input, 3, None, exact, restrict)
                    .unwrap();
                assert_eq!(results.len(), 1);
                assert_eq!(results[0].key, "solo");
                assert!(results[0].matches.is_empty());
            }
        }
    }

    #[test]
    fn bulk_add_length_mismatch_is_rejected_before_anything_else() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("seed", &seeded_unit_vector(1, DIMS)).unwrap();
        let log_bytes = db.stats().unwrap().log_bytes;
        let keys = vec!["x".to_string(), "y".to_string()];
        let vectors = vec![seeded_unit_vector(2, DIMS)];
        assert!(matches!(
            db.bulk_add(&keys, &vectors),
            Err(VecDbError::LengthMismatch {
                keys: 2,
                vectors: 1
            })
        ));
        assert_eq!(db.len().unwrap(), 1);
        assert!(!db.contains("x").unwrap());
        assert_eq!(db.stats().unwrap().log_bytes, log_bytes);
        let read_only = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert!(matches!(
            read_only.bulk_add(&keys, &vectors),
            Err(VecDbError::LengthMismatch { .. })
        ));
    }

    #[test]
    fn purge_with_a_live_instance_behaves_like_delete() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let first = open_writer(&path);
        bulk_add(&first, &bulk_entries(0, 5, 950)).unwrap();
        first.flush().unwrap();
        fs::write(temp_sibling(&path), [7u8; 10]).unwrap();
        let survivor = VecDb::open(&path, DIMS, Some(StorageKind::F32)).unwrap();
        let observer = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert_key_reads_open(&first, "key-0", 5);
        assert_key_reads_open(&survivor, "key-0", 5);
        assert_key_reads_open(&observer, "key-0", 5);
        VecDb::purge(&path).unwrap();
        assert!(!path.exists());
        assert!(!snapshot_exists(&path));
        assert!(!temp_sibling(&path).exists());
        assert!(lock_path(&path).exists());
        let query = seeded_unit_vector(1, DIMS);
        assert!(matches!(
            survivor.search(&query, &limit_params(3)),
            Err(VecDbError::Closed)
        ));
        assert!(matches!(
            survivor.bulk_search(std::slice::from_ref(&query), &limit_params(3)),
            Err(VecDbError::Closed)
        ));
        assert!(matches!(
            survivor.bulk_search_stored(&["key-0".to_string()], 3, None, false, false),
            Err(VecDbError::Closed)
        ));
        assert!(matches!(survivor.add("x", &query), Err(VecDbError::Closed)));
        assert!(matches!(
            bulk_add(&survivor, &bulk_entries(0, 2, 951)),
            Err(VecDbError::Closed)
        ));
        assert!(matches!(survivor.remove("key-0"), Err(VecDbError::Closed)));
        assert!(matches!(
            survivor.bulk_remove(&["key-0".to_string()]),
            Err(VecDbError::Closed)
        ));
        assert!(matches!(survivor.stats(), Err(VecDbError::Closed)));
        assert!(matches!(survivor.flush(), Err(VecDbError::Closed)));
        assert!(matches!(survivor.reset(), Err(VecDbError::Closed)));
        assert!(matches!(
            observer.search(&query, &limit_params(3)),
            Err(VecDbError::Closed)
        ));
        assert!(matches!(first.stats(), Err(VecDbError::Closed)));
        assert_key_reads_closed(&first);
        assert_key_reads_closed(&survivor);
        assert_key_reads_closed(&observer);
        assert!(matches!(survivor.delete(), Err(VecDbError::Closed)));
        let fresh = open_writer(&path);
        assert!(fresh.is_empty().unwrap());
        fresh.add("anew", &query).unwrap();
        assert_key_reads_open(&fresh, "anew", 1);
    }

    #[cfg(unix)]
    #[test]
    fn purge_closes_a_live_instance_degraded_to_read_only() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let first = open_writer(&path);
        let survivor = VecDb::open(&path, DIMS, Some(StorageKind::F32)).unwrap();
        bulk_add(&first, &bulk_entries(0, 70, 955)).unwrap();
        fs::remove_file(&path).unwrap();
        fs::create_dir(&path).unwrap();
        let removals: Vec<String> = (0..65).map(|index| format!("key-{index}")).collect();
        assert_eq!(first.bulk_remove(&removals).unwrap(), 65);
        fs::remove_dir(&path).unwrap();
        assert!(is_degraded(&first));
        assert!(matches!(
            survivor.remove("key-66"),
            Err(VecDbError::ReadOnly)
        ));
        assert_key_reads_open(&survivor, "key-66", 5);

        let held = WriterLock::acquire(&path).unwrap();
        assert!(matches!(VecDb::purge(&path), Err(VecDbError::Locked(_))));
        assert_key_reads_open(&first, "key-66", 5);
        assert_key_reads_open(&survivor, "key-66", 5);
        drop(held);

        VecDb::purge(&path).unwrap();
        assert_key_reads_closed(&first);
        assert_key_reads_closed(&survivor);
        assert!(lock_path(&path).exists());
        let fresh = open_writer(&path);
        assert!(fresh.is_empty().unwrap());
        fresh.add("anew", &seeded_unit_vector(2, DIMS)).unwrap();
        assert_key_reads_open(&fresh, "anew", 1);
    }

    #[test]
    fn purge_without_a_live_instance_removes_files_and_tolerates_missing_ones() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        bulk_add(&db, &bulk_entries(0, 5, 960)).unwrap();
        db.flush().unwrap();
        drop(db);
        fs::write(temp_sibling(&path), [7u8; 10]).unwrap();
        assert!(path.exists());
        assert!(snapshot_exists(&path));
        assert!(lock_path(&path).exists());
        VecDb::purge(&path).unwrap();
        assert!(!path.exists());
        assert!(!snapshot_exists(&path));
        assert!(!temp_sibling(&path).exists());
        assert!(lock_path(&path).exists());
        VecDb::purge(&path).unwrap();
        assert!(lock_path(&path).exists());
        let never_created = dir.path().join("never-created");
        VecDb::purge(&never_created).unwrap();
        assert!(lock_path(&never_created).exists());
        let fresh = open_writer(&path);
        assert!(fresh.is_empty().unwrap());
        fresh.add("fresh", &seeded_unit_vector(3, DIMS)).unwrap();
        assert_eq!(fresh.len().unwrap(), 1);
    }

    #[test]
    fn purge_refuses_while_a_foreign_writer_holds_the_lock() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        db.add("kept", &seeded_unit_vector(4, DIMS)).unwrap();
        db.flush().unwrap();
        drop(db);
        let held = WriterLock::acquire(&path).unwrap();
        assert!(matches!(VecDb::purge(&path), Err(VecDbError::Locked(_))));
        assert!(path.exists());
        assert!(snapshot_exists(&path));
        drop(held);
        VecDb::purge(&path).unwrap();
        assert!(!path.exists());
        assert!(lock_path(&path).exists());
    }

    #[test]
    fn purge_of_a_missing_parent_directory_is_ok() {
        let dir = TempDir::new().unwrap();
        VecDb::purge(&dir.path().join("absent").join("db")).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn symlinked_paths_share_one_instance_and_one_lock() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let alias = dir.path().join("alias");
        let via_path = open_writer(&path);
        std::os::unix::fs::symlink(&path, &alias).unwrap();
        let via_alias = VecDb::open(&alias, DIMS, Some(StorageKind::F32)).unwrap();
        via_path
            .add("through-real", &seeded_unit_vector(5, DIMS))
            .unwrap();
        via_alias
            .add("through-alias", &seeded_unit_vector(6, DIMS))
            .unwrap();
        assert!(via_path.contains("through-alias").unwrap());
        assert!(via_alias.contains("through-real").unwrap());
        assert_eq!(via_path.len().unwrap(), 2);
        assert!(lock_path(&path).exists());
        assert!(!lock_path(&alias).exists());
        let read_alias = VecDb::open_read_only(&alias, DIMS, Some(StorageKind::F32)).unwrap();
        via_path.add("late", &seeded_unit_vector(7, DIMS)).unwrap();
        assert!(read_alias.contains("late").unwrap());
    }

    #[cfg(unix)]
    #[test]
    fn purge_through_a_symlink_removes_the_real_files() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let alias = dir.path().join("alias");
        let db = open_writer(&path);
        db.add("gone", &seeded_unit_vector(8, DIMS)).unwrap();
        db.flush().unwrap();
        drop(db);
        std::os::unix::fs::symlink(&path, &alias).unwrap();
        VecDb::purge(&alias).unwrap();
        assert!(!path.exists());
        assert!(!snapshot_exists(&path));
        assert!(lock_path(&path).exists());
        assert!(!lock_path(&alias).exists());
        assert!(fs::symlink_metadata(&alias).is_ok());
    }

    fn attr(name: &str, value: AttrValue) -> Attribute {
        Attribute {
            name: name.to_string(),
            value,
        }
    }

    fn sample_attrs(seed: i64) -> Vec<Attribute> {
        vec![
            attr("model", AttrValue::Str(format!("model-{seed}"))),
            attr("version", AttrValue::I64(seed)),
            attr("indexed", AttrValue::Bool(seed % 2 == 0)),
            attr("score", AttrValue::F64(seed as f64 * 0.5)),
        ]
    }

    #[test]
    fn attrs_round_trip_and_upserts_replace_them_wholesale() {
        let dir = TempDir::new().unwrap();
        let db = open_writer(&dir.path().join("db"));
        let vector = seeded_unit_vector(1, DIMS);
        db.add_with_attrs("k", &vector, &sample_attrs(1)).unwrap();
        assert_eq!(db.get_attrs("k").unwrap().unwrap(), sample_attrs(1));
        assert_eq!(db.get("k").unwrap().unwrap(), vector);
        db.add_with_attrs("k", &vector, &[attr("only", AttrValue::Bool(true))])
            .unwrap();
        assert_eq!(
            db.get_attrs("k").unwrap().unwrap(),
            vec![attr("only", AttrValue::Bool(true))]
        );
        db.add("k", &vector).unwrap();
        assert_eq!(db.get_attrs("k").unwrap(), None);
        db.add_with_attrs("k", &vector, &sample_attrs(2)).unwrap();
        assert_eq!(db.get_attrs("k").unwrap().unwrap(), sample_attrs(2));
        db.add_with_attrs("k", &vector, &[]).unwrap();
        assert_eq!(db.get_attrs("k").unwrap(), None);
        db.add("plain", &vector).unwrap();
        assert_eq!(db.get_attrs("plain").unwrap(), None);
        assert_eq!(db.get_attrs("missing").unwrap(), None);
        assert!(matches!(
            db.add_with_attrs(
                "k",
                &vector,
                &[
                    attr("dup", AttrValue::Bool(true)),
                    attr("dup", AttrValue::Bool(false))
                ]
            ),
            Err(VecDbError::InvalidAttributes(_))
        ));
    }

    #[test]
    fn attrs_do_not_leak_across_retired_slots_and_new_versions() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        let vector = seeded_unit_vector(2, DIMS);
        db.add_with_attrs("a", &vector, &sample_attrs(10)).unwrap();
        db.add_with_attrs("b", &vector, &sample_attrs(11)).unwrap();
        assert!(db.remove("a").unwrap());
        assert_eq!(db.get_attrs("a").unwrap(), None);
        db.add("c", &vector).unwrap();
        assert_eq!(db.shared.state_read().arena.slot_of_key("c"), Some(2));
        assert_eq!(db.get_attrs("c").unwrap(), None);
        assert!(db.remove("b").unwrap());
        db.add_with_attrs("d", &vector, &sample_attrs(12)).unwrap();
        assert_eq!(db.shared.state_read().arena.slot_of_key("d"), Some(3));
        assert_eq!(db.get_attrs("d").unwrap().unwrap(), sample_attrs(12));
        db.add("a", &vector).unwrap();
        assert_eq!(db.get_attrs("a").unwrap(), None);
        drop(db);
        let reopened = open_writer(&path);
        assert_eq!(reopened.get_attrs("a").unwrap(), None);
        assert_eq!(reopened.get_attrs("b").unwrap(), None);
        assert_eq!(reopened.get_attrs("c").unwrap(), None);
        assert_eq!(reopened.get_attrs("d").unwrap().unwrap(), sample_attrs(12));
    }

    #[test]
    fn attrs_replay_identically_across_reopen_and_read_only() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        let vector = seeded_unit_vector(3, DIMS);
        let ordered = vec![
            attr("zulu", AttrValue::I64(-5)),
            attr("alpha", AttrValue::Str("first".to_string())),
            attr("mike", AttrValue::F64(2.25)),
        ];
        db.add("plain", &vector).unwrap();
        db.add_with_attrs("rich", &vector, &ordered).unwrap();
        db.add_with_attrs("cleared", &vector, &sample_attrs(20))
            .unwrap();
        db.add("cleared", &vector).unwrap();
        db.add_with_attrs("removed", &vector, &sample_attrs(21))
            .unwrap();
        assert!(db.remove("removed").unwrap());
        db.add_with_attrs("recycled", &vector, &sample_attrs(22))
            .unwrap();
        db.flush().unwrap();
        drop(db);
        let verify = |db: &VecDb| {
            assert_eq!(db.get_attrs("plain").unwrap(), None);
            assert_eq!(db.get_attrs("rich").unwrap().unwrap(), ordered);
            assert_eq!(db.get_attrs("cleared").unwrap(), None);
            assert_eq!(db.get_attrs("removed").unwrap(), None);
            assert_eq!(db.get_attrs("recycled").unwrap().unwrap(), sample_attrs(22));
        };
        let read_only = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        verify(&read_only);
        drop(read_only);
        let reopened = open_writer(&path);
        verify(&reopened);
        drop(reopened);
        fs::remove_file(snapshot_path(&path)).unwrap();
        let rebuilt = open_writer(&path);
        verify(&rebuilt);
    }

    #[test]
    fn attrs_follow_entries_through_compaction() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        let entries = bulk_entries(0, 120, 640);
        let (keys, vectors): (Vec<String>, Vec<Vec<f32>>) = entries.iter().cloned().unzip();
        let attrs: Vec<Option<Vec<Attribute>>> = (0..120)
            .map(|index| (index % 2 == 0).then(|| sample_attrs(index)))
            .collect();
        db.bulk_add_with_attrs(&keys, &vectors, &attrs).unwrap();
        let removals: Vec<String> = (0..64).map(|index| format!("key-{index}")).collect();
        assert_eq!(db.bulk_remove(&removals).unwrap(), 64);
        assert_eq!(db.stats().unwrap().dead_count, 0);
        let verify = |db: &VecDb| {
            for index in 64..120i64 {
                let key = format!("key-{index}");
                if index % 2 == 0 {
                    assert_eq!(db.get_attrs(&key).unwrap().unwrap(), sample_attrs(index));
                } else {
                    assert_eq!(db.get_attrs(&key).unwrap(), None);
                }
            }
            for index in 0..64 {
                assert_eq!(db.get_attrs(&format!("key-{index}")).unwrap(), None);
            }
        };
        verify(&db);
        drop(db);
        let reopened = open_writer(&path);
        verify(&reopened);
    }

    #[test]
    fn attrs_survive_a_failed_compaction_and_its_retry() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        let entries = bulk_entries(0, 120, 910);
        let (keys, vectors): (Vec<String>, Vec<Vec<f32>>) = entries.iter().cloned().unzip();
        let attrs: Vec<Option<Vec<Attribute>>> =
            (0..120).map(|index| Some(sample_attrs(index))).collect();
        db.bulk_add_with_attrs(&keys, &vectors, &attrs).unwrap();
        let generation_before = generation_of(&path);
        fs::create_dir(temp_sibling(&path)).unwrap();
        let removals: Vec<String> = (0..64).map(|index| format!("key-{index}")).collect();
        assert_eq!(db.bulk_remove(&removals).unwrap(), 64);
        assert_eq!(db.stats().unwrap().dead_count, 128);
        assert_eq!(generation_of(&path), generation_before);
        let verify = |db: &VecDb| {
            for index in 64..120i64 {
                assert_eq!(
                    db.get_attrs(&format!("key-{index}")).unwrap().unwrap(),
                    sample_attrs(index)
                );
            }
            for index in 0..64 {
                assert_eq!(db.get_attrs(&format!("key-{index}")).unwrap(), None);
            }
        };
        verify(&db);
        fs::remove_dir(temp_sibling(&path)).unwrap();
        let rewrite = |range: std::ops::Range<usize>, seed| {
            let (keys, vectors): (Vec<String>, Vec<Vec<f32>>) =
                bulk_entries(range.start, range.len(), seed)
                    .iter()
                    .cloned()
                    .unzip();
            let attrs: Vec<Option<Vec<Attribute>>> = range
                .map(|index| Some(sample_attrs(index as i64)))
                .collect();
            db.bulk_add_with_attrs(&keys, &vectors, &attrs).unwrap();
        };
        rewrite(64..120, 920);
        assert_eq!(db.stats().unwrap().dead_count, 184);
        assert_eq!(generation_of(&path), generation_before);
        verify(&db);
        rewrite(64..72, 930);
        assert_eq!(db.stats().unwrap().dead_count, 0);
        assert_ne!(generation_of(&path), generation_before);
        verify(&db);
        drop(db);
        let reopened = open_writer(&path);
        verify(&reopened);
    }

    #[test]
    fn bulk_attrs_validate_before_any_io() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_writer(&path);
        let vector = seeded_unit_vector(5, DIMS);
        db.add("seed", &vector).unwrap();
        let log_bytes = db.stats().unwrap().log_bytes;
        let keys = vec!["x".to_string(), "y".to_string()];
        let vectors = vec![vector.clone(), vector];
        assert!(matches!(
            db.bulk_add_with_attrs(&keys, &vectors, &[None]),
            Err(VecDbError::LengthMismatch {
                keys: 2,
                vectors: 1
            })
        ));
        let poisoned = vec![
            Some(sample_attrs(1)),
            Some(vec![
                attr("dup", AttrValue::Bool(true)),
                attr("dup", AttrValue::Bool(false)),
            ]),
        ];
        assert!(matches!(
            db.bulk_add_with_attrs(&keys, &vectors, &poisoned),
            Err(VecDbError::InvalidAttributes(_))
        ));
        assert_eq!(db.len().unwrap(), 1);
        assert!(!db.contains("x").unwrap());
        assert_eq!(db.stats().unwrap().log_bytes, log_bytes);
        let valid = vec![Some(sample_attrs(7)), None];
        db.bulk_add_with_attrs(&keys, &vectors, &valid).unwrap();
        assert_eq!(
            db.bulk_get_attrs(&[
                "x".to_string(),
                "missing".to_string(),
                "y".to_string(),
                "seed".to_string()
            ])
            .unwrap(),
            vec![Some(sample_attrs(7)), None, None, None]
        );
        assert_eq!(db.get_attrs("x").unwrap().unwrap(), sample_attrs(7));
        let read_only = VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)).unwrap();
        assert!(matches!(
            read_only.bulk_add_with_attrs(&keys, &vectors, &[None]),
            Err(VecDbError::LengthMismatch { .. })
        ));
        assert!(matches!(
            read_only.bulk_add_with_attrs(&keys, &vectors, &valid),
            Err(VecDbError::ReadOnly)
        ));
    }

    #[test]
    fn reset_clears_attrs() {
        let dir = TempDir::new().unwrap();
        let db = open_writer(&dir.path().join("db"));
        let vector = seeded_unit_vector(6, DIMS);
        db.add_with_attrs("k", &vector, &sample_attrs(30)).unwrap();
        db.reset().unwrap();
        assert_eq!(db.get_attrs("k").unwrap(), None);
        db.add("k", &vector).unwrap();
        assert_eq!(db.get_attrs("k").unwrap(), None);
        db.add_with_attrs("k", &vector, &sample_attrs(31)).unwrap();
        assert_eq!(db.get_attrs("k").unwrap().unwrap(), sample_attrs(31));
    }

    #[test]
    fn memory_estimate_counts_the_attr_table_once_allocated() {
        let dir = TempDir::new().unwrap();
        let db = open_writer(&dir.path().join("db"));
        let vector = seeded_unit_vector(7, DIMS);
        db.add("k", &vector).unwrap();
        let without_attrs = db.stats().unwrap().approximate_memory_bytes;
        db.add_with_attrs(
            "k",
            &vector,
            &[attr("blob", AttrValue::Str("x".repeat(512)))],
        )
        .unwrap();
        let with_attrs = db.stats().unwrap().approximate_memory_bytes;
        assert!(with_attrs > without_attrs + 512);
    }

    const I8_DIMS: usize = 32;

    fn i8_entries(start: usize, count: usize, seed: u64) -> Vec<(String, Vec<f32>)> {
        (start..start + count)
            .map(|index| {
                (
                    format!("key-{index}"),
                    seeded_unit_vector(seed + index as u64, I8_DIMS),
                )
            })
            .collect()
    }

    fn open_i8(path: &Path) -> VecDb {
        VecDb::open(path, I8_DIMS, Some(StorageKind::I8)).unwrap()
    }

    fn stored_vectors(db: &VecDb) -> Vec<(String, StoredVector)> {
        let st = db.shared.state_read();
        st.arena
            .live_slots()
            .map(|slot| {
                (
                    st.arena.key_of_slot(slot).unwrap().to_string(),
                    st.arena.stored_vector(slot),
                )
            })
            .collect()
    }

    fn assert_same_stored(left: &[(String, StoredVector)], right: &[(String, StoredVector)]) {
        assert_eq!(left.len(), right.len());
        for ((left_key, left_vector), (right_key, right_vector)) in left.iter().zip(right) {
            assert_eq!(left_key, right_key);
            assert_eq!(format!("{left_vector:?}"), format!("{right_vector:?}"));
        }
    }

    fn assert_own_nearest_i8(db: &VecDb, key: &str, vector: &[f32]) {
        let matches = db.search(vector, &limit_params(1)).unwrap();
        assert_eq!(matches[0].key, key);
        assert!(matches[0].distance.abs() < 0.02);
    }

    fn logged_add_records(path: &Path, dims: usize) -> Vec<(String, StoredVector)> {
        let mut log =
            Log::open(File::open(path).unwrap(), path, dims, StorageKind::I8, None).unwrap();
        let mut scanner = log.scan().unwrap();
        let mut records = Vec::new();
        while let Some((record, _)) = scanner.next_record().unwrap() {
            if let LogRecord::Add { key, vector, .. } = record {
                records.push((key, vector));
            }
        }
        records
    }

    #[test]
    fn existing_index_reports_storage_mismatch_before_its_dimensions_are_judged() {
        let dir = TempDir::new().unwrap();
        let narrow = dir.path().join("narrow");
        let wide = dir.path().join("wide");
        let live = VecDb::open(&narrow, 8, Some(StorageKind::F32)).unwrap();
        live.add("n", &seeded_unit_vector(1, 8)).unwrap();
        assert!(matches!(
            VecDb::open(&narrow, 8, Some(StorageKind::I8)),
            Err(VecDbError::StorageMismatch {
                expected: StorageKind::I8,
                actual: StorageKind::F32
            })
        ));
        drop(live);
        assert!(matches!(
            VecDb::open(&narrow, 8, Some(StorageKind::I8)),
            Err(VecDbError::StorageMismatch {
                expected: StorageKind::I8,
                actual: StorageKind::F32
            })
        ));
        drop(VecDb::open(&wide, I8_DIMS, Some(StorageKind::F32)).unwrap());
        assert!(matches!(
            VecDb::open(&wide, 8, Some(StorageKind::I8)),
            Err(VecDbError::StorageMismatch {
                expected: StorageKind::I8,
                actual: StorageKind::F32
            })
        ));
        assert!(matches!(
            VecDb::open(&wide, 8, Some(StorageKind::F32)),
            Err(VecDbError::DimensionMismatch {
                expected: 8,
                actual: I8_DIMS
            })
        ));
        drop(open_i8(&dir.path().join("i8")));
        assert!(matches!(
            VecDb::open_read_only(&dir.path().join("i8"), 8, Some(StorageKind::I8)),
            Err(VecDbError::DimensionMismatch {
                expected: 8,
                actual: I8_DIMS
            })
        ));
        assert!(matches!(
            VecDb::open(&dir.path().join("fresh"), 8, Some(StorageKind::I8)),
            Err(VecDbError::InvalidDimensions {
                dims: 8,
                storage: StorageKind::I8,
                ..
            })
        ));
        assert!(!dir.path().join("fresh").exists());
    }

    #[test]
    fn storage_kind_is_verified_on_every_open_path() {
        let dir = TempDir::new().unwrap();
        let f32_path = dir.path().join("f32");
        let i8_path = dir.path().join("i8");
        let f32_db = VecDb::open(&f32_path, I8_DIMS, Some(StorageKind::F32)).unwrap();
        f32_db.add("f", &seeded_unit_vector(1, I8_DIMS)).unwrap();
        assert_eq!(f32_db.stats().unwrap().storage, StorageKind::F32);
        assert!(matches!(
            VecDb::open(&f32_path, I8_DIMS, Some(StorageKind::I8)),
            Err(VecDbError::StorageMismatch {
                expected: StorageKind::I8,
                actual: StorageKind::F32
            })
        ));
        let verified = VecDb::open(&f32_path, I8_DIMS, Some(StorageKind::F32)).unwrap();
        assert!(Arc::ptr_eq(&verified.shared, &f32_db.shared));
        drop(verified);
        drop(f32_db);
        assert!(matches!(
            VecDb::open(&f32_path, I8_DIMS, Some(StorageKind::I8)),
            Err(VecDbError::StorageMismatch {
                expected: StorageKind::I8,
                actual: StorageKind::F32
            })
        ));
        assert_eq!(
            VecDb::open(&f32_path, I8_DIMS, Some(StorageKind::F32))
                .unwrap()
                .stats()
                .unwrap()
                .storage,
            StorageKind::F32
        );
        let i8_db = VecDb::open(&i8_path, I8_DIMS, Some(StorageKind::I8)).unwrap();
        let vector = seeded_unit_vector(2, I8_DIMS);
        i8_db.add("i", &vector).unwrap();
        assert_eq!(i8_db.stats().unwrap().storage, StorageKind::I8);
        let joined = VecDb::open(&i8_path, I8_DIMS, Some(StorageKind::I8)).unwrap();
        assert!(Arc::ptr_eq(&joined.shared, &i8_db.shared));
        assert_eq!(joined.stats().unwrap().storage, StorageKind::I8);
        assert!(matches!(
            VecDb::open(&i8_path, I8_DIMS, Some(StorageKind::F32)),
            Err(VecDbError::StorageMismatch {
                expected: StorageKind::F32,
                actual: StorageKind::I8
            })
        ));
        let read_alias = VecDb::open_read_only(&i8_path, I8_DIMS, Some(StorageKind::I8)).unwrap();
        assert!(Arc::ptr_eq(&read_alias.shared, &i8_db.shared));
        assert_eq!(read_alias.stats().unwrap().storage, StorageKind::I8);
        i8_db.flush().unwrap();
        drop(read_alias);
        drop(joined);
        drop(i8_db);
        assert!(snapshot_exists(&i8_path));
        let standalone = VecDb::open_read_only(&i8_path, I8_DIMS, Some(StorageKind::I8)).unwrap();
        assert_eq!(standalone.stats().unwrap().storage, StorageKind::I8);
        assert!(standalone.contains("i").unwrap());
        assert_own_nearest_i8(&standalone, "i", &vector);
        drop(standalone);
        assert!(matches!(
            VecDb::open(&i8_path, I8_DIMS, Some(StorageKind::F32)),
            Err(VecDbError::StorageMismatch {
                expected: StorageKind::F32,
                actual: StorageKind::I8
            })
        ));
        let detected = VecDb::open(&i8_path, I8_DIMS, Some(StorageKind::I8)).unwrap();
        assert_eq!(detected.stats().unwrap().storage, StorageKind::I8);
        assert!(detected.contains("i").unwrap());
        assert_own_nearest_i8(&detected, "i", &vector);
        assert!(matches!(
            VecDb::open(&dir.path().join("narrow"), 16, Some(StorageKind::I8)),
            Err(VecDbError::InvalidDimensions {
                dims: 16,
                storage: StorageKind::I8,
                ..
            })
        ));
        assert!(VecDb::open(&dir.path().join("narrow"), 16, Some(StorageKind::F32)).is_ok());
        assert_eq!(
            VecDb::open_read_only(&dir.path().join("absent"), I8_DIMS, Some(StorageKind::I8))
                .unwrap()
                .stats()
                .unwrap()
                .storage,
            StorageKind::I8
        );
    }

    #[test]
    fn i8_add_paths_log_exactly_the_quantized_bytes_the_arena_holds() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let db = open_i8(&path);
        let single = seeded_unit_vector(10, I8_DIMS);
        db.add_with_attrs("single", &single, &sample_attrs(1))
            .unwrap();
        let entries = i8_entries(0, 5, 20);
        bulk_add(&db, &entries).unwrap();
        let expected: Vec<(String, StoredVector)> =
            std::iter::once(("single".to_string(), single.clone()))
                .chain(entries.iter().cloned())
                .map(|(key, vector)| (key, StoredVector::quantize(&vector)))
                .collect();
        assert_same_stored(&logged_add_records(&path, I8_DIMS), &expected);
        assert_same_stored(&stored_vectors(&db), &expected);
        assert_eq!(db.get_attrs("single").unwrap().unwrap(), sample_attrs(1));
        let restored = db.get("single").unwrap().unwrap();
        let StoredVector::I8 { scale, .. } = &expected[0].1 else {
            panic!("expected i8 storage");
        };
        for (original, restored) in single.iter().zip(&restored) {
            assert!((original - restored).abs() <= scale / 2.0 + scale * 1.0e-6);
        }
        let stats = db.stats().unwrap();
        assert_eq!(stats.storage, StorageKind::I8);
        let record_len = 3 + "key-0".len() as u64 + 4 + I8_DIMS as u64 + 1 + 4;
        let single_len = 3 + "single".len() as u64 + 4 + I8_DIMS as u64 + 1 + 4;
        let attr_len: u64 = sample_attrs(1)
            .iter()
            .map(|attr| {
                2 + attr.name.len() as u64
                    + match &attr.value {
                        AttrValue::Str(value) => 2 + value.len() as u64,
                        AttrValue::Bool(_) => 1,
                        AttrValue::I64(_) | AttrValue::F64(_) => 8,
                    }
            })
            .sum();
        assert_eq!(
            stats.log_bytes,
            HEADER_LEN as u64 + single_len + attr_len + 5 * record_len
        );
    }

    #[test]
    fn i8_index_survives_compaction_replay_and_snapshot_with_identical_bytes_and_results() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let copy_path = dir.path().join("copy");
        let db = open_i8(&path);
        bulk_add(&db, &i8_entries(0, 300, 500)).unwrap();
        for index in 0..20u64 {
            db.add(
                &format!("key-{}", index * 3),
                &seeded_unit_vector(9000 + index, I8_DIMS),
            )
            .unwrap();
        }
        let query = seeded_unit_vector(31337, I8_DIMS);
        let approx = limit_params(10);
        let exact = SearchParams {
            limit: Some(80),
            exact: true,
            ..SearchParams::default()
        };
        let stored_keys: Vec<String> = ["key-1", "key-50", "key-100", "key-299"]
            .into_iter()
            .map(String::from)
            .collect();
        let exact_before = db.search(&query, &exact).unwrap();
        assert_eq!(exact_before.len(), 80);
        let stored_before = stored_vectors(&db);
        let removals: Vec<String> = (0..40).map(|index| format!("key-{}", index * 7)).collect();
        let generation_before = generation_of(&path);
        assert_eq!(db.bulk_remove(&removals).unwrap(), 40);
        assert_ne!(generation_of(&path), generation_before);
        let stats = db.stats().unwrap();
        assert_eq!(stats.live_count, 260);
        assert_eq!(stats.dead_count, 0);
        assert_eq!(stats.storage, StorageKind::I8);
        let survivors: Vec<(String, StoredVector)> = stored_before
            .into_iter()
            .filter(|(key, _)| !removals.contains(key))
            .collect();
        assert_same_stored(&stored_vectors(&db), &survivors);
        assert_same_stored(&logged_add_records(&path, I8_DIMS), &survivors);
        let expected_exact: Vec<Match> = exact_before
            .into_iter()
            .filter(|hit| !removals.contains(&hit.key))
            .take(10)
            .collect();
        let exact_ten = SearchParams {
            limit: Some(10),
            exact: true,
            ..SearchParams::default()
        };
        assert_eq!(db.search(&query, &exact_ten).unwrap(), expected_exact);
        let threshold = SearchParams {
            max_distance: Some(expected_exact[9].distance),
            ..SearchParams::default()
        };
        let approx_after = db.search(&query, &approx).unwrap();
        let threshold_after = db.search(&query, &threshold).unwrap();
        let stored_after = db
            .bulk_search_stored(&stored_keys, 10, None, false, false)
            .unwrap();
        assert_eq!(approx_after.len(), 10);
        assert!(!threshold_after.is_empty());
        assert_eq!(stored_after.len(), 4);
        db.flush().unwrap();
        fs::copy(&path, &copy_path).unwrap();
        drop(db);
        let verify = |db: &VecDb| {
            assert_eq!(db.stats().unwrap().storage, StorageKind::I8);
            assert_same_stored(&stored_vectors(db), &survivors);
            assert_eq!(db.search(&query, &exact_ten).unwrap(), expected_exact);
            assert_eq!(db.search(&query, &approx).unwrap(), approx_after);
            assert_eq!(db.search(&query, &threshold).unwrap(), threshold_after);
            assert_eq!(
                db.bulk_search_stored(&stored_keys, 10, None, false, false)
                    .unwrap(),
                stored_after
            );
        };
        let read_only = VecDb::open_read_only(&path, I8_DIMS, Some(StorageKind::I8)).unwrap();
        verify(&read_only);
        drop(read_only);
        let with_snapshot = VecDb::open(&path, I8_DIMS, Some(StorageKind::I8)).unwrap();
        verify(&with_snapshot);
        drop(with_snapshot);
        fs::remove_file(snapshot_path(&path)).unwrap();
        let rebuilt = VecDb::open(&path, I8_DIMS, Some(StorageKind::I8)).unwrap();
        verify(&rebuilt);
        let from_copy = open_i8(&copy_path);
        verify(&from_copy);
        test_support::assert_identical_graphs(
            &rebuilt.shared.graph_read(),
            &from_copy.shared.graph_read(),
        );
    }

    #[test]
    fn i8_interrupted_sessions_build_the_same_graph_as_one_uninterrupted_session() {
        let dir = TempDir::new().unwrap();
        let split_path = dir.path().join("split");
        let whole_path = dir.path().join("whole");
        let tail_new = seeded_unit_vector(4242, I8_DIMS);
        let older_upsert = {
            let mut values = tail_new.clone();
            values[0] += 0.05;
            let norm = values.iter().map(|value| value * value).sum::<f32>().sqrt();
            for value in &mut values {
                *value /= norm;
            }
            values
        };
        {
            let db = open_i8(&split_path);
            bulk_add(&db, &i8_entries(0, 40, 500)).unwrap();
            db.build_pending_graph(usize::MAX).unwrap();
        }
        {
            let db = VecDb::open(&split_path, I8_DIMS, Some(StorageKind::I8)).unwrap();
            assert_eq!(db.stats().unwrap().storage, StorageKind::I8);
            db.add("tail-new", &tail_new).unwrap();
            db.add("key-3", &older_upsert).unwrap();
        }
        let split = VecDb::open(&split_path, I8_DIMS, Some(StorageKind::I8)).unwrap();
        let whole = open_i8(&whole_path);
        bulk_add(&whole, &i8_entries(0, 40, 500)).unwrap();
        whole.build_pending_graph(usize::MAX).unwrap();
        whole.add("tail-new", &tail_new).unwrap();
        whole.add("key-3", &older_upsert).unwrap();
        split.build_pending_graph(usize::MAX).unwrap();
        whole.build_pending_graph(usize::MAX).unwrap();
        assert_same_stored(&stored_vectors(&split), &stored_vectors(&whole));
        let split_graph = &split.shared.graph_read();
        let whole_graph = &whole.shared.graph_read();
        assert_eq!(split_graph.insert_ordinal(), 42);
        assert_eq!(whole_graph.insert_ordinal(), 42);
        assert!(
            split_graph
                .slots()
                .any(|slot| split_graph.level_of(slot).unwrap() > 0)
        );
        test_support::assert_identical_graphs(split_graph, whole_graph);
    }

    #[test]
    fn i8_stats_report_the_storage_and_a_quarter_of_the_vector_memory() {
        let dir = TempDir::new().unwrap();
        let dims = 512;
        let f32_db = VecDb::open(&dir.path().join("f32"), dims, Some(StorageKind::F32)).unwrap();
        let i8_db = VecDb::open(&dir.path().join("i8"), dims, Some(StorageKind::I8)).unwrap();
        let entries: Vec<(String, Vec<f32>)> = (0..200u64)
            .map(|index| (format!("key-{index}"), seeded_unit_vector(index, dims)))
            .collect();
        bulk_add(&f32_db, &entries).unwrap();
        bulk_add(&i8_db, &entries).unwrap();
        let f32_stats = f32_db.stats().unwrap();
        let i8_stats = i8_db.stats().unwrap();
        assert_eq!(f32_stats.storage, StorageKind::F32);
        assert_eq!(i8_stats.storage, StorageKind::I8);
        assert_eq!(i8_stats.live_count, 200);
        assert_eq!(i8_stats.dims, dims);
        assert!(i8_stats.approximate_memory_bytes < f32_stats.approximate_memory_bytes / 3);
        assert!(i8_stats.log_bytes < f32_stats.log_bytes / 3);
        let key = "key-7".to_string();
        let restored = i8_db.get(&key).unwrap().unwrap();
        let original = &entries[7].1;
        let max_abs = original
            .iter()
            .fold(0.0f32, |acc, value| acc.max(value.abs()));
        for (original, restored) in original.iter().zip(&restored) {
            assert!((original - restored).abs() <= max_abs / 254.0 + 1.0e-6);
        }
        assert_eq!(f32_db.get(&key).unwrap().unwrap(), *original);
        assert_own_nearest_i8(&i8_db, &key, original);
        i8_db.reset().unwrap();
        assert_eq!(i8_db.stats().unwrap().storage, StorageKind::I8);
        i8_db.add("again", original).unwrap();
        assert_own_nearest_i8(&i8_db, "again", original);
        assert_same_stored(
            &logged_add_records(&dir.path().join("i8"), dims),
            &[("again".to_string(), StoredVector::quantize(original))],
        );
    }

    fn encryption_key(seed: u8) -> Key {
        Key::from_bytes([seed; 32])
    }

    fn open_sealed(path: &Path, key: &Key) -> VecDb {
        VecDb::open_encrypted(path, DIMS, Some(StorageKind::F32), key).unwrap()
    }

    fn open_sealed_reader(path: &Path, key: &Key) -> Result<VecDb, VecDbError> {
        VecDb::open_read_only_encrypted(path, DIMS, Some(StorageKind::F32), key)
    }

    fn assert_encryption_mismatch(opened: Result<VecDb, VecDbError>, expected: EncryptionMismatch) {
        assert!(
            matches!(opened, Err(VecDbError::Encryption { mismatch, .. }) if mismatch == expected)
        );
    }

    fn contains_bytes(haystack: &[u8], needle: &[u8]) -> bool {
        haystack
            .windows(needle.len())
            .any(|window| window == needle)
    }

    #[test]
    fn encrypted_db_round_trips_through_snapshot_replay_and_read_only_opens() {
        let dir = TempDir::new().unwrap();
        let path = dir.path().join("db");
        let key = encryption_key(1);
        let db = open_sealed(&path, &key);
        bulk_add(&db, &bulk_entries(0, 50, 100)).unwrap();
        db.add_with_attrs("tagged", &seeded_unit_vector(7, DIMS), &sample_attrs(3))
            .unwrap();
        let removals = ["key-0".to_string(), "key-1".to_string()];
        assert_eq!(db.bulk_remove(&removals).unwrap(), 2);
        db.build_pending_graph(usize::MAX).unwrap();
        let query = seeded_unit_vector(999, DIMS);
        let approximate = db.search(&query, &limit_params(5)).unwrap();
        let exact_params = SearchParams {
            exact: true,
            ..limit_params(5)
        };
        let exact = db.search(&query, &exact_params).unwrap();
        drop(db);
        let snapshot = fs::read(snapshot_path(&path)).unwrap();
        let verify = |db: &VecDb| {
            assert_eq!(db.len().unwrap(), 49);
            assert!(!db.contains("key-0").unwrap());
            assert_eq!(db.get_attrs("tagged").unwrap(), Some(sample_attrs(3)));
            assert_own_nearest(db, "key-7", &seeded_unit_vector(107, DIMS));
            assert_eq!(db.search(&query, &exact_params).unwrap(), exact);
        };
        let reopened = open_sealed(&path, &key);
        verify(&reopened);
        assert_eq!(
            reopened.search(&query, &limit_params(5)).unwrap(),
            approximate
        );
        drop(reopened);
        let reader = open_sealed_reader(&path, &key).unwrap();
        verify(&reader);
        assert_eq!(
            reader.search(&query, &limit_params(5)).unwrap(),
            approximate
        );
        drop(reader);
        assert_eq!(fs::read(snapshot_path(&path)).unwrap(), snapshot);
        fs::remove_file(snapshot_path(&path)).unwrap();
        verify(&open_sealed(&path, &key));
    }

    #[test]
    fn encrypted_files_hold_no_keys_attributes_or_vectors() {
        let dir = TempDir::new().unwrap();
        let key = encryption_key(2);
        let attrs = vec![attr("needle-name", AttrValue::Str("needle-value".into()))];
        let vector = seeded_unit_vector(42, DIMS);
        let vector_bytes: Vec<u8> = vector[..2]
            .iter()
            .flat_map(|value| value.to_le_bytes())
            .collect();
        for encrypted in [false, true] {
            let path = dir.path().join(format!("db-{encrypted}"));
            let db = if encrypted {
                open_sealed(&path, &key)
            } else {
                open_writer(&path)
            };
            db.add_with_attrs("needle-key", &vector, &attrs).unwrap();
            db.build_pending_graph(usize::MAX).unwrap();
            drop(db);
            let log = fs::read(&path).unwrap();
            let snapshot = fs::read(snapshot_path(&path)).unwrap();
            for needle in [
                &b"needle-key"[..],
                b"needle-name",
                b"needle-value",
                &vector_bytes,
            ] {
                assert_eq!(contains_bytes(&log, needle), !encrypted);
            }
            assert_eq!(&log[..4], if encrypted { b"EVDE" } else { b"EVDB" });
            assert_eq!(&snapshot[..4], if encrypted { b"EVGE" } else { b"EVDG" });
        }
    }

    #[test]
    fn mismatched_encryption_is_reported_on_every_open_path_without_touching_files() {
        let dir = TempDir::new().unwrap();
        let key = encryption_key(3);
        let wrong_key = encryption_key(4);
        let storage = Some(StorageKind::F32);
        let plain = dir.path().join("plain");
        let sealed = dir.path().join("sealed");
        for db in [open_writer(&plain), open_sealed(&sealed, &key)] {
            bulk_add(&db, &bulk_entries(0, 3, 200)).unwrap();
            db.build_pending_graph(usize::MAX).unwrap();
        }
        let files = |path: &Path| {
            (
                fs::read(path).unwrap(),
                fs::read(snapshot_path(path)).unwrap(),
            )
        };
        let plain_files = files(&plain);
        let sealed_files = files(&sealed);
        assert_encryption_mismatch(
            VecDb::open_encrypted(&plain, DIMS, storage, &key),
            EncryptionMismatch::UnexpectedKey,
        );
        assert_encryption_mismatch(
            open_sealed_reader(&plain, &key),
            EncryptionMismatch::UnexpectedKey,
        );
        assert_encryption_mismatch(
            VecDb::open(&sealed, DIMS, storage),
            EncryptionMismatch::MissingKey,
        );
        assert_encryption_mismatch(
            VecDb::open_read_only(&sealed, DIMS, storage),
            EncryptionMismatch::MissingKey,
        );
        assert_encryption_mismatch(
            VecDb::open_encrypted(&sealed, DIMS, storage, &wrong_key),
            EncryptionMismatch::WrongKey,
        );
        assert_encryption_mismatch(
            open_sealed_reader(&sealed, &wrong_key),
            EncryptionMismatch::WrongKey,
        );
        assert_eq!(files(&plain), plain_files);
        assert_eq!(files(&sealed), sealed_files);
        assert_eq!(open_writer(&plain).len().unwrap(), 3);
        assert_eq!(open_sealed(&sealed, &key).len().unwrap(), 3);
    }

    #[test]
    fn joining_a_live_instance_requires_the_same_encryption() {
        let dir = TempDir::new().unwrap();
        let key = encryption_key(5);
        let storage = Some(StorageKind::F32);
        let sealed = dir.path().join("sealed");
        let live = open_sealed(&sealed, &key);
        live.add("key-0", &seeded_unit_vector(1, DIMS)).unwrap();
        assert_encryption_mismatch(
            VecDb::open(&sealed, DIMS, storage),
            EncryptionMismatch::MissingKey,
        );
        assert_encryption_mismatch(
            VecDb::open_read_only(&sealed, DIMS, storage),
            EncryptionMismatch::MissingKey,
        );
        assert_encryption_mismatch(
            VecDb::open_encrypted(&sealed, DIMS, storage, &encryption_key(6)),
            EncryptionMismatch::WrongKey,
        );
        assert!(Arc::ptr_eq(
            &open_sealed(&sealed, &key).shared,
            &live.shared
        ));
        assert!(Arc::ptr_eq(
            &open_sealed_reader(&sealed, &key).unwrap().shared,
            &live.shared
        ));

        let plain = dir.path().join("plain");
        let live_plain = open_writer(&plain);
        assert_encryption_mismatch(
            VecDb::open_encrypted(&plain, DIMS, storage, &key),
            EncryptionMismatch::UnexpectedKey,
        );
        assert_encryption_mismatch(
            open_sealed_reader(&plain, &key),
            EncryptionMismatch::UnexpectedKey,
        );
        drop(live_plain);
    }

    #[test]
    fn encrypted_torn_tails_are_truncated_and_mid_log_damage_is_preserved() {
        let dir = TempDir::new().unwrap();
        let key = encryption_key(7);
        let path = dir.path().join("db");
        let db = open_sealed(&path, &key);
        bulk_add(&db, &bulk_entries(0, 3, 300)).unwrap();
        drop(db);
        assert!(!snapshot_exists(&path));
        let clean = fs::read(&path).unwrap();
        let frame_len = (clean.len() - SEALED_HEADER_LEN) / 3;

        let mut damaged = clean.clone();
        damaged[SEALED_HEADER_LEN + frame_len + 40] ^= 0x01;
        fs::write(&path, &damaged).unwrap();
        assert!(matches!(
            VecDb::open_encrypted(&path, DIMS, Some(StorageKind::F32), &key),
            Err(VecDbError::Corrupt(_))
        ));
        assert!(matches!(
            open_sealed_reader(&path, &key),
            Err(VecDbError::Corrupt(_))
        ));
        assert_eq!(fs::read(&path).unwrap(), damaged);
        assert!(!snapshot_exists(&path));

        fs::write(&path, &clean[..clean.len() - 5]).unwrap();
        let reopened = open_sealed(&path, &key);
        assert_eq!(reopened.len().unwrap(), 2);
        assert!(!reopened.contains("key-2").unwrap());
        drop(reopened);
        assert_eq!(
            fs::read(&path).unwrap(),
            clean[..SEALED_HEADER_LEN + 2 * frame_len]
        );
    }

    #[test]
    fn encrypted_compaction_and_reset_keep_the_log_encrypted() {
        let dir = TempDir::new().unwrap();
        let key = encryption_key(8);
        let path = dir.path().join("db");
        let db = open_sealed(&path, &key);
        bulk_add(&db, &bulk_entries(0, 120, 1000)).unwrap();
        let generation_before = generation_of(&path);
        let removals: Vec<String> = (0..80).map(|index| format!("key-{index}")).collect();
        assert_eq!(db.bulk_remove(&removals).unwrap(), 80);
        assert_ne!(generation_of(&path), generation_before);
        assert_eq!(db.stats().unwrap().dead_count, 0);
        assert_eq!(&fs::read(&path).unwrap()[..4], b"EVDE");
        assert_eq!(&fs::read(snapshot_path(&path)).unwrap()[..4], b"EVGE");
        drop(db);
        let reopened = open_sealed(&path, &key);
        assert_eq!(reopened.len().unwrap(), 40);
        assert_own_nearest(&reopened, "key-100", &seeded_unit_vector(1100, DIMS));
        assert_encryption_mismatch(
            VecDb::open_read_only(&path, DIMS, Some(StorageKind::F32)),
            EncryptionMismatch::MissingKey,
        );
        reopened.reset().unwrap();
        reopened.add("fresh", &seeded_unit_vector(5, DIMS)).unwrap();
        drop(reopened);
        assert_eq!(&fs::read(&path).unwrap()[..4], b"EVDE");
        let after_reset = open_sealed(&path, &key);
        assert_eq!(after_reset.len().unwrap(), 1);
        assert!(after_reset.contains("fresh").unwrap());
    }

    #[test]
    fn encrypted_framing_overhead_does_not_count_as_dead_log_bytes() {
        let dir = TempDir::new().unwrap();
        let key = encryption_key(9);
        for encrypted in [false, true] {
            let path = dir.path().join(format!("db-{encrypted}"));
            let db = if encrypted {
                open_sealed(&path, &key)
            } else {
                open_writer(&path)
            };
            bulk_add(&db, &bulk_entries(0, 1000, 4000)).unwrap();
            let generation = generation_of(&path);
            bulk_add(&db, &bulk_entries(0, 64, 9000)).unwrap();
            assert_eq!(db.stats().unwrap().dead_count, 64);
            assert_eq!(generation_of(&path), generation);
        }
    }

    #[test]
    fn encrypted_appends_spanning_several_flushes_replay_in_full() {
        let dir = TempDir::new().unwrap();
        let key = encryption_key(14);
        let path = dir.path().join("db");
        let seed = 500;
        let db = open_sealed(&path, &key);
        let before = fs::metadata(&path).unwrap().len();
        bulk_add(&db, &bulk_entries(0, 1200, seed)).unwrap();
        let after = fs::metadata(&path).unwrap().len();
        assert!(after - before > 2 * ENCODE_FLUSH_BYTES as u64);
        drop(db);
        let verify = |db: &VecDb| {
            assert_eq!(db.len().unwrap(), 1200);
            assert_own_nearest(db, "key-1199", &seeded_unit_vector(seed + 1199, DIMS));
        };
        verify(&open_sealed_reader(&path, &key).unwrap());
        verify(&open_sealed(&path, &key));
        assert_eq!(fs::metadata(&path).unwrap().len(), after);
    }

    #[test]
    fn a_damaged_encrypted_snapshot_is_rebuilt_from_the_log() {
        let dir = TempDir::new().unwrap();
        let key = encryption_key(10);
        let path = dir.path().join("db");
        let db = open_sealed(&path, &key);
        bulk_add(&db, &bulk_entries(0, 40, 600)).unwrap();
        db.build_pending_graph(usize::MAX).unwrap();
        drop(db);
        let mut snapshot = fs::read(snapshot_path(&path)).unwrap();
        let middle = snapshot.len() / 2;
        snapshot[middle] ^= 0x01;
        fs::write(snapshot_path(&path), &snapshot).unwrap();
        let reopened = open_sealed(&path, &key);
        assert_eq!(reopened.len().unwrap(), 40);
        for index in (0..40u64).step_by(7) {
            assert_own_nearest(
                &reopened,
                &format!("key-{index}"),
                &seeded_unit_vector(600 + index, DIMS),
            );
        }
        drop(reopened);
        assert_ne!(fs::read(snapshot_path(&path)).unwrap(), snapshot);
        assert!(load_snapshot(&path, generation_of(&path), Some(&Cipher::new(&key))).is_some());
    }

    #[test]
    fn short_and_damaged_headers_are_classified_on_every_open_path_without_touching_files() {
        let dir = TempDir::new().unwrap();
        let key = encryption_key(11);
        let wrong_key = encryption_key(12);
        let plain_header = dir.path().join("plain-header");
        drop(open_writer(&plain_header));
        let plain_header = fs::read(&plain_header).unwrap();
        let plain_log = dir.path().join("plain-log");
        open_writer(&plain_log)
            .add("key-0", &seeded_unit_vector(1, DIMS))
            .unwrap();
        let plain_log = fs::read(&plain_log).unwrap();
        let sealed_log = dir.path().join("sealed-log");
        open_sealed(&sealed_log, &key)
            .add("key-0", &seeded_unit_vector(1, DIMS))
            .unwrap();
        let sealed_log = fs::read(&sealed_log).unwrap();
        let relabel = |bytes: &[u8], magic: &[u8; 4]| {
            let mut relabeled = bytes.to_vec();
            relabeled[..4].copy_from_slice(magic);
            relabeled
        };

        struct HeaderCase<'a> {
            name: &'a str,
            bytes: Vec<u8>,
            key: Option<&'a Key>,
            expected: Option<EncryptionMismatch>,
        }
        fn case<'a>(
            name: &'a str,
            bytes: &[u8],
            key: Option<&'a Key>,
            expected: Option<EncryptionMismatch>,
        ) -> HeaderCase<'a> {
            HeaderCase {
                name,
                bytes: bytes.to_vec(),
                key,
                expected,
            }
        }
        let cases = [
            case(
                "plain-header",
                &plain_header,
                Some(&key),
                Some(EncryptionMismatch::UnexpectedKey),
            ),
            case(
                "plain-prefix",
                &plain_header[..10],
                Some(&key),
                Some(EncryptionMismatch::UnexpectedKey),
            ),
            case(
                "sealed-log",
                &sealed_log,
                None,
                Some(EncryptionMismatch::MissingKey),
            ),
            case(
                "sealed-prefix",
                &sealed_log[..10],
                None,
                Some(EncryptionMismatch::MissingKey),
            ),
            case(
                "sealed-tagged-prefix-without-key",
                &sealed_log[..68],
                None,
                Some(EncryptionMismatch::MissingKey),
            ),
            case("sealed-prefix-keyed", &sealed_log[..10], Some(&key), None),
            case("sealed-tagged-prefix", &sealed_log[..68], Some(&key), None),
            case(
                "sealed-tagged-prefix-wrong-key",
                &sealed_log[..68],
                Some(&wrong_key),
                None,
            ),
            case(
                "damaged-magic-sealed-prefix-keyed",
                &relabel(&sealed_log[..68], b"XVDE"),
                Some(&key),
                None,
            ),
            case(
                "unknown-header-keyed",
                &[0x01; HEADER_LEN + 8],
                Some(&key),
                None,
            ),
            case(
                "relabeled-plain-log",
                &relabel(&plain_log, b"EVDE"),
                None,
                None,
            ),
            case(
                "relabeled-plain-header",
                &relabel(&plain_header, b"EVDE"),
                None,
                None,
            ),
            case(
                "sealed-log-wrong-key",
                &sealed_log,
                Some(&wrong_key),
                Some(EncryptionMismatch::WrongKey),
            ),
        ];
        let storage = Some(StorageKind::F32);
        for HeaderCase {
            name,
            bytes,
            key,
            expected,
        } in cases
        {
            let path = dir.path().join(name);
            fs::write(&path, &bytes).unwrap();
            let opened = [
                match key {
                    None => VecDb::open(&path, DIMS, storage),
                    Some(key) => VecDb::open_encrypted(&path, DIMS, storage, key),
                },
                match key {
                    None => VecDb::open_read_only(&path, DIMS, storage),
                    Some(key) => VecDb::open_read_only_encrypted(&path, DIMS, storage, key),
                },
            ];
            for outcome in opened {
                match expected {
                    Some(kind) => assert!(
                        matches!(outcome, Err(VecDbError::Encryption { mismatch, .. }) if mismatch == kind),
                        "{name}"
                    ),
                    None => assert!(matches!(outcome, Err(VecDbError::Corrupt(_))), "{name}"),
                }
            }
            assert_eq!(fs::read(&path).unwrap(), bytes, "{name}");
            assert!(!snapshot_exists(&path), "{name}");
        }
    }

    #[test]
    fn encrypted_dimensions_must_fit_the_frame_length_before_any_file_is_created() {
        let dir = TempDir::new().unwrap();
        let key = encryption_key(13);
        let path = dir.path().join("db");
        let too_many = 1 << 30;
        let rejects_too_many = |opened: Result<VecDb, VecDbError>| {
            matches!(
                opened,
                Err(VecDbError::InvalidDimensions { dims, max_dims, .. })
                    if dims == too_many && max_dims < too_many
            )
        };
        let storage = Some(StorageKind::F32);
        assert!(rejects_too_many(VecDb::open_encrypted(
            &path, too_many, storage, &key
        )));
        assert!(rejects_too_many(VecDb::open_read_only_encrypted(
            &path, too_many, storage, &key
        )));
        assert!(!path.exists());
        assert!(!snapshot_exists(&path));

        let stub = dir.path().join("stub");
        fs::write(&stub, [0u8; 2]).unwrap();
        assert!(rejects_too_many(VecDb::open_encrypted(
            &stub, too_many, storage, &key
        )));
        assert!(rejects_too_many(VecDb::open_read_only_encrypted(
            &stub, too_many, storage, &key
        )));
        assert_eq!(fs::read(&stub).unwrap(), [0u8; 2]);
        assert!(VecDb::open_read_only(&path, too_many, storage).is_ok());
    }

    #[test]
    fn encrypted_default_storage_round_trips_through_replay_and_read_only_opens() {
        let dir = TempDir::new().unwrap();
        let key = encryption_key(14);
        let path = dir.path().join("db");
        let entries: Vec<(String, Vec<f32>)> = (0..40u64)
            .map(|index| {
                (
                    format!("key-{index}"),
                    seeded_unit_vector(700 + index, I8_DIMS),
                )
            })
            .collect();
        let db = VecDb::open_encrypted(&path, I8_DIMS, None, &key).unwrap();
        assert_eq!(db.stats().unwrap().storage, StorageKind::I8);
        bulk_add(&db, &entries).unwrap();
        assert!(db.remove("key-3").unwrap());
        db.build_pending_graph(usize::MAX).unwrap();
        drop(db);
        assert_eq!(&fs::read(&path).unwrap()[..4], b"EVDE");
        fs::remove_file(snapshot_path(&path)).unwrap();
        let verify = |db: &VecDb| {
            assert_eq!(db.len().unwrap(), 39);
            assert!(!db.contains("key-3").unwrap());
            for (name, vector) in entries.iter().filter(|(name, _)| name != "key-3") {
                assert_own_nearest_i8(db, name, vector);
            }
        };
        let reopened = VecDb::open_encrypted(&path, I8_DIMS, None, &key).unwrap();
        verify(&reopened);
        drop(reopened);
        verify(&VecDb::open_read_only_encrypted(&path, I8_DIMS, None, &key).unwrap());
    }
}
