use ente_vecdb as vecdb;

#[derive(Clone, Copy, Debug)]
pub enum VecDbStorage {
    F32,
    I8,
}

fn to_api_storage(storage: vecdb::StorageKind) -> VecDbStorage {
    match storage {
        vecdb::StorageKind::F32 => VecDbStorage::F32,
        vecdb::StorageKind::I8 => VecDbStorage::I8,
    }
}

#[derive(Clone, Debug)]
pub struct VecDbMatch {
    pub key: String,
    pub distance: f32,
}

#[derive(Clone, Debug)]
pub struct VecDbKeyMatches {
    pub key: String,
    pub matches: Vec<VecDbMatch>,
}

#[derive(Clone, Debug)]
pub struct VecDbStats {
    pub live_count: u32,
    pub dead_count: u32,
    pub dims: u32,
    pub storage: VecDbStorage,
    pub log_bytes: u64,
    pub records_since_snapshot: u32,
    pub approximate_memory_bytes: u64,
}

fn to_api_match(entry: vecdb::Match) -> VecDbMatch {
    VecDbMatch {
        key: entry.key,
        distance: entry.distance,
    }
}

pub(crate) fn to_api_matches(matches: Vec<vecdb::Match>) -> Vec<VecDbMatch> {
    matches.into_iter().map(to_api_match).collect()
}

pub(crate) fn to_api_key_matches(entry: vecdb::KeyMatches) -> VecDbKeyMatches {
    VecDbKeyMatches {
        key: entry.key,
        matches: to_api_matches(entry.matches),
    }
}

pub(crate) fn to_api_stats(stats: vecdb::Stats) -> VecDbStats {
    VecDbStats {
        live_count: stats.live_count as u32,
        dead_count: stats.dead_count as u32,
        dims: stats.dims as u32,
        storage: to_api_storage(stats.storage),
        log_bytes: stats.log_bytes,
        records_since_snapshot: stats.records_since_snapshot as u32,
        approximate_memory_bytes: stats.approximate_memory_bytes as u64,
    }
}
