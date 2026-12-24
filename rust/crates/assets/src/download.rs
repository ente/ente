use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use futures_util::future::try_join_all;
use reqwest::header::{ACCEPT_RANGES, CONTENT_RANGE, ETAG, IF_RANGE, LAST_MODIFIED, RANGE};
use reqwest::{Client, Response, StatusCode};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::sync::Notify;

const MIN_RANGE_DOWNLOAD_BYTES: u64 = 1024 * 1024;
const MAX_ATTEMPTS: usize = 3;
const RANGE_DOWNLOAD_CONCURRENCY: usize = 4;
const PROGRESS_INTERVAL: Duration = Duration::from_millis(250);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(30);
const READ_TIMEOUT: Duration = Duration::from_secs(30);

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("Download cancelled")]
    Cancelled,
    #[error("Failed to download {label}: {source}")]
    Target {
        label: String,
        #[source]
        source: Box<Error>,
    },
    #[error("{single}; range download fallback was used after: {ranged}")]
    Fallback {
        single: Box<Error>,
        ranged: Box<Error>,
    },
    #[error("{0}")]
    Validation(String),
    #[error("HTTP {0}")]
    Http(u16),
    #[error("network: {0}")]
    Network(String),
    #[error("size mismatch: expected {expected} bytes, got {actual}")]
    SizeMismatch { expected: u64, actual: u64 },
    #[error("range protocol violation: {0}")]
    Protocol(String),
    #[error("invalid download target: {0}")]
    InvalidTarget(String),
    #[error("not enough storage space")]
    StorageFull,
    #[error(transparent)]
    Io(std::io::Error),
    #[error(transparent)]
    Json(#[from] serde_json::Error),
}

impl Error {
    pub fn is_retryable(&self) -> bool {
        match self {
            Self::Target { source, .. } | Self::Fallback { single: source, .. } => {
                source.is_retryable()
            }
            Self::Cancelled | Self::Validation(_) | Self::StorageFull => false,
            Self::Http(401 | 403 | 404) => false,
            _ => true,
        }
    }
}

impl From<std::io::Error> for Error {
    fn from(err: std::io::Error) -> Self {
        if err.kind() == std::io::ErrorKind::StorageFull {
            Error::StorageFull
        } else {
            Error::Io(err)
        }
    }
}

#[derive(Debug, Clone)]
pub struct DownloadTarget {
    pub label: String,
    pub url: String,
    pub expected_size: u64,
    pub sha256: String,
    pub destination: PathBuf,
}

#[derive(Debug, Clone, Default)]
pub struct Progress {
    pub label: String,
    pub downloaded_bytes: u64,
    pub total_bytes: Option<u64>,
    pub file_downloaded_bytes: u64,
    pub file_elapsed_ms: u64,
    pub file_bytes_per_second: f64,
    pub file_retry_count: u32,
    pub file_complete: bool,
}

#[derive(Default)]
struct CancellationState {
    cancelled: AtomicBool,
    changed: Notify,
}

#[derive(Clone, Default)]
pub struct CancellationToken {
    state: Arc<CancellationState>,
}

impl CancellationToken {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn cancel(&self) {
        if !self.state.cancelled.swap(true, Ordering::SeqCst) {
            self.state.changed.notify_waiters();
        }
    }

    pub fn is_cancelled(&self) -> bool {
        self.state.cancelled.load(Ordering::SeqCst)
    }

    pub(crate) async fn cancelled(&self) {
        if self.is_cancelled() {
            return;
        }
        let changed = self.state.changed.notified();
        tokio::pin!(changed);
        changed.as_mut().enable();
        if self.is_cancelled() {
            return;
        }
        changed.await;
    }
}

#[derive(Debug, Clone, Copy)]
struct FileDownloadReport {
    final_size: u64,
    network_downloaded_bytes: u64,
    elapsed: Duration,
    retry_count: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct PartialDownloadMetadata {
    url: String,
    sha256: String,
    etag: Option<String>,
    last_modified: Option<String>,
}

#[derive(Debug, Clone)]
struct ResponseMetadata {
    etag: Option<String>,
    last_modified: Option<String>,
}

#[derive(Debug, Clone, Default)]
struct DownloadProbe {
    content_length: Option<u64>,
    supports_ranges: bool,
    response_metadata: Option<ResponseMetadata>,
}

#[derive(Debug, Clone, Copy)]
struct FileProgress {
    downloaded_bytes: u64,
    total_bytes: Option<u64>,
    network_downloaded_bytes: u64,
    elapsed: Duration,
    retry_count: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct RangeDownloadMetadata {
    url: String,
    sha256: String,
    size_bytes: u64,
    etag: Option<String>,
    last_modified: Option<String>,
    ranges: Vec<RangeDownloadPartMetadata>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
struct RangeDownloadPartMetadata {
    start: u64,
    end: u64,
    complete: bool,
}

#[derive(Debug, Clone, Copy)]
struct RangePartState {
    downloaded_bytes: u64,
    network_downloaded_bytes: u64,
    retry_count: u32,
}

struct RangeDownloadContext<'a, 'progress> {
    client: &'a Client,
    target: &'a DownloadTarget,
    total: u64,
    response_metadata: Option<&'a ResponseMetadata>,
    range_states: &'a Mutex<Vec<RangePartState>>,
    range_metadata: &'a Mutex<RangeDownloadMetadata>,
    range_metadata_path: &'a Path,
    file_started_at: Instant,
    on_progress: &'a Mutex<&'progress mut (dyn FnMut(FileProgress) + Send)>,
    is_cancelled: &'a (dyn Fn() -> bool + Sync),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct ContentRange {
    start: u64,
    end: u64,
    total: Option<u64>,
}

#[derive(Clone)]
pub struct Downloader {
    client: Client,
}

impl Downloader {
    pub fn new() -> Result<Self, Error> {
        Ok(Self {
            client: build_client()?,
        })
    }

    pub async fn download(
        &self,
        targets: Vec<DownloadTarget>,
        on_progress: impl FnMut(Progress) + Send,
        cancellation: CancellationToken,
    ) -> Result<(), Error> {
        let download = fetch_async(&self.client, targets, on_progress, || {
            cancellation.is_cancelled()
        });
        tokio::select! {
            biased;
            result = download => result,
            _ = cancellation.cancelled() => Err(Error::Cancelled),
        }
    }

    pub(crate) async fn estimated_download_size(&self, targets: &[DownloadTarget]) -> Option<u64> {
        let mut remaining = 0u64;
        for target in targets {
            if target.destination.is_file() {
                continue;
            }
            let probe = fetch_download_probe(&self.client, &target.url).await;
            let downloaded = existing_download_bytes(target, &target.destination, &probe, false)
                .min(target.expected_size);
            remaining = remaining.checked_add(target.expected_size - downloaded)?;
        }
        Some(remaining)
    }
}

fn build_client() -> Result<Client, Error> {
    #[cfg(not(any(target_os = "android", target_os = "linux")))]
    let builder = Client::builder();
    #[cfg(any(target_os = "android", target_os = "linux"))]
    let builder = ente_core::http::client_builder();
    builder
        .connect_timeout(CONNECT_TIMEOUT)
        .read_timeout(READ_TIMEOUT)
        .build()
        .map_err(|err| Error::Network(err.to_string()))
}

async fn fetch_async(
    client: &Client,
    targets: Vec<DownloadTarget>,
    mut on_progress: impl FnMut(Progress) + Send,
    is_cancelled: impl Fn() -> bool + Sync,
) -> Result<(), Error> {
    if targets.is_empty() {
        return Ok(());
    }

    for target in &targets {
        validate_sha256(&target.sha256)?;
    }

    if is_cancelled() {
        return Err(Error::Cancelled);
    }

    let mut download_probes = Vec::with_capacity(targets.len());
    let mut cached = Vec::with_capacity(targets.len());

    for target in &targets {
        let destination = &target.destination;
        let is_cached = prepare_cached_download(target, destination).await;
        cached.push(is_cached);
        if is_cached {
            download_probes.push(DownloadProbe {
                content_length: Some(target.expected_size),
                supports_ranges: false,
                response_metadata: None,
            });
        } else {
            download_probes.push(fetch_download_probe(client, &target.url).await);
        }
    }

    let total_bytes = targets
        .iter()
        .try_fold(0u64, |total, target| {
            total.checked_add(target.expected_size)
        })
        .filter(|total| *total > 0);

    let mut file_states = targets
        .iter()
        .zip(&cached)
        .zip(&download_probes)
        .map(|((target, cached), probe)| {
            let existing = existing_download_bytes(target, &target.destination, probe, *cached);
            FileProgress {
                downloaded_bytes: existing.min(target.expected_size),
                total_bytes: Some(target.expected_size),
                network_downloaded_bytes: 0,
                elapsed: Duration::ZERO,
                retry_count: 0,
            }
        })
        .collect::<Vec<_>>();
    emit_progress(
        ProgressPhase::Preparing,
        total_bytes,
        &file_states,
        &mut on_progress,
    );

    for (index, target) in targets.iter().enumerate() {
        if cached[index] {
            continue;
        }
        if is_cancelled() {
            return Err(Error::Cancelled);
        }
        let destination = target.destination.clone();
        let download_probe = download_probes
            .get(index)
            .cloned()
            .unwrap_or_else(DownloadProbe::default);
        let expected_file_total = target.expected_size;
        let target_label = target.label.clone();
        let file_report = download_file(
            client,
            target,
            &destination,
            &download_probe,
            |file_progress| {
                if let Some(state) = file_states.get_mut(index) {
                    *state = file_progress;
                }
                emit_progress(
                    ProgressPhase::File {
                        label: &target_label,
                        index,
                        complete: false,
                    },
                    total_bytes,
                    &file_states,
                    &mut on_progress,
                );
            },
            &is_cancelled,
        )
        .await
        .map_err(|err| match err {
            Error::Cancelled => Error::Cancelled,
            err => Error::Target {
                label: target.label.clone(),
                source: Box::new(err),
            },
        })?;

        if let Some(state) = file_states.get_mut(index) {
            state.downloaded_bytes = file_report.final_size;
            state.total_bytes = Some(expected_file_total);
            state.network_downloaded_bytes = file_report.network_downloaded_bytes;
            state.elapsed = file_report.elapsed;
            state.retry_count = file_report.retry_count;
        }

        emit_progress(
            ProgressPhase::File {
                label: &target_label,
                index,
                complete: true,
            },
            total_bytes,
            &file_states,
            &mut on_progress,
        );
    }
    emit_progress(
        ProgressPhase::Complete,
        total_bytes,
        &file_states,
        &mut on_progress,
    );

    Ok(())
}

pub(crate) fn validate_sha256(sha256: &str) -> Result<(), Error> {
    if sha256.len() == 64
        && sha256
            .chars()
            .all(|character| character.is_ascii_hexdigit())
    {
        return Ok(());
    }
    Err(Error::InvalidTarget(format!(
        "'{sha256}' is not a SHA-256 digest"
    )))
}

async fn download_file(
    client: &Client,
    target: &DownloadTarget,
    destination: &Path,
    download_probe: &DownloadProbe,
    mut on_progress: impl FnMut(FileProgress) + Send,
    is_cancelled: &(impl Fn() -> bool + Sync),
) -> Result<FileDownloadReport, Error> {
    let parent = destination
        .parent()
        .ok_or_else(|| Error::InvalidTarget(destination.display().to_string()))?;
    fs::create_dir_all(parent)?;
    validate_reported_size(download_probe.content_length, target.expected_size)?;

    let mut range_error = None;
    if should_use_range_download(target.expected_size, download_probe) {
        match download_file_ranged(
            client,
            target,
            destination,
            target.expected_size,
            download_probe.response_metadata.clone(),
            &mut on_progress,
            is_cancelled,
        )
        .await
        {
            Ok(report) => return Ok(report),
            Err(err @ (Error::Cancelled | Error::Validation(_) | Error::StorageFull)) => {
                return Err(err);
            }
            Err(err) => {
                range_error = Some(err);
                cleanup_range_download(destination);
            }
        }
    } else if range_metadata_path_for(destination).exists() {
        cleanup_range_download(destination);
    }

    let single_result =
        download_file_single(client, target, destination, &mut on_progress, is_cancelled).await;

    match (single_result, range_error) {
        (Ok(report), _) => Ok(report),
        (Err(single_error), Some(range_error)) => Err(Error::Fallback {
            single: Box::new(single_error),
            ranged: Box::new(range_error),
        }),
        (Err(single_error), None) => Err(single_error),
    }
}

async fn download_file_single(
    client: &Client,
    target: &DownloadTarget,
    destination: &Path,
    on_progress: &mut (dyn FnMut(FileProgress) + Send),
    is_cancelled: &(impl Fn() -> bool + Sync),
) -> Result<FileDownloadReport, Error> {
    let expected_size = target.expected_size;
    let tmp_path = tmp_path_for(destination);
    let partial_metadata_path = partial_metadata_path_for(destination);
    let file_started_at = Instant::now();
    let mut network_downloaded_bytes = 0u64;
    let mut retry_count = 0u32;

    for attempt in 1..=MAX_ATTEMPTS {
        if is_cancelled() {
            return Err(Error::Cancelled);
        }

        let mut tmp_size = file_size(&tmp_path).unwrap_or(0);
        if tmp_size > expected_size {
            cleanup_range_download(destination);
            tmp_size = 0;
        }
        let resume_validator = if tmp_size > 0 {
            partial_download_validator(destination, target)
        } else {
            None
        };
        let resume_from = if resume_validator.is_some() {
            tmp_size
        } else {
            0
        };

        let mut response = match request_file(
            client,
            &target.url,
            resume_from,
            resume_validator.as_deref(),
        )
        .await
        {
            Ok(response) => response,
            Err(err) => {
                if attempt == MAX_ATTEMPTS {
                    return Err(err);
                }
                retry_count = retry_count.saturating_add(1);
                continue;
            }
        };

        if resume_from > 0 && response.status() == StatusCode::RANGE_NOT_SATISFIABLE {
            let _ = fs::remove_file(&tmp_path);
            let _ = fs::remove_file(&partial_metadata_path);
            if attempt == MAX_ATTEMPTS {
                return Err(Error::Http(416));
            }
            retry_count = retry_count.saturating_add(1);
            continue;
        }

        if !response.status().is_success() {
            let error = Error::Http(response.status().as_u16());
            if attempt == MAX_ATTEMPTS || !error.is_retryable() {
                return Err(error);
            }
            retry_count = retry_count.saturating_add(1);
            continue;
        }

        let append = resume_from > 0 && response.status() == StatusCode::PARTIAL_CONTENT;
        if append && resumed_content_range_start(&response) != Some(resume_from) {
            let _ = fs::remove_file(&tmp_path);
            let _ = fs::remove_file(&partial_metadata_path);
            if attempt == MAX_ATTEMPTS {
                return Err(Error::Protocol(
                    "server resumed from the wrong offset".to_string(),
                ));
            }
            retry_count = retry_count.saturating_add(1);
            continue;
        }
        let resume_from = if append { resume_from } else { 0 };
        let response_metadata = response_metadata(&response);
        if let Err(error) =
            validate_reported_size(content_total(&response, resume_from), expected_size)
        {
            cleanup_range_download(destination);
            return Err(error);
        }

        if !append {
            if if_range_header_value(Some(&response_metadata)).is_some() {
                let _ = write_partial_download_metadata(destination, target, &response_metadata);
            } else {
                let _ = fs::remove_file(&partial_metadata_path);
            }
        }

        let mut file = OpenOptions::new()
            .create(true)
            .write(true)
            .append(append)
            .truncate(!append)
            .open(&tmp_path)?;

        let mut downloaded = resume_from;
        let mut last_progress = Instant::now();
        let mut retry_attempt = false;

        on_progress(FileProgress {
            downloaded_bytes: downloaded,
            total_bytes: Some(expected_size),
            network_downloaded_bytes,
            elapsed: file_started_at.elapsed(),
            retry_count,
        });

        loop {
            if is_cancelled() {
                file.flush().ok();
                return Err(Error::Cancelled);
            }

            let chunk = match response.chunk().await {
                Ok(chunk) => chunk,
                Err(err) => {
                    file.flush().ok();
                    if attempt == MAX_ATTEMPTS {
                        return Err(Error::Network(err.to_string()));
                    }
                    retry_count = retry_count.saturating_add(1);
                    retry_attempt = true;
                    break;
                }
            };
            let Some(chunk) = chunk else {
                break;
            };

            let chunk_len = chunk.len() as u64;
            if chunk_len > expected_size - downloaded {
                drop(file);
                cleanup_range_download(destination);
                return Err(Error::SizeMismatch {
                    expected: expected_size,
                    actual: downloaded.saturating_add(chunk_len),
                });
            }
            file.write_all(&chunk)?;
            downloaded += chunk_len;
            network_downloaded_bytes = network_downloaded_bytes.saturating_add(chunk_len);

            if last_progress.elapsed() >= PROGRESS_INTERVAL {
                on_progress(FileProgress {
                    downloaded_bytes: downloaded,
                    total_bytes: Some(expected_size),
                    network_downloaded_bytes,
                    elapsed: file_started_at.elapsed(),
                    retry_count,
                });
                last_progress = Instant::now();
            }
        }

        if retry_attempt {
            drop(file);
            continue;
        }

        file.flush()?;
        drop(file);

        on_progress(FileProgress {
            downloaded_bytes: downloaded,
            total_bytes: Some(expected_size),
            network_downloaded_bytes,
            elapsed: file_started_at.elapsed(),
            retry_count,
        });

        if downloaded != expected_size {
            if attempt == MAX_ATTEMPTS {
                return Err(Error::SizeMismatch {
                    expected: expected_size,
                    actual: downloaded,
                });
            }
            retry_count = retry_count.saturating_add(1);
            continue;
        }

        if let Err(err) = check_sha256(&tmp_path, &target.sha256, &target.label).await {
            let _ = fs::remove_file(&tmp_path);
            let _ = fs::remove_file(&partial_metadata_path);
            return Err(err);
        }

        if destination.exists() {
            fs::remove_file(destination)?;
        }
        fs::rename(&tmp_path, destination)?;
        let _ = fs::remove_file(range_metadata_path_for(destination));
        let _ = fs::remove_file(&partial_metadata_path);

        let final_size = file_size(destination).unwrap_or(downloaded);
        if final_size != downloaded {
            let _ = fs::remove_file(destination);
            return Err(Error::SizeMismatch {
                expected: downloaded,
                actual: final_size,
            });
        }

        return Ok(FileDownloadReport {
            final_size,
            network_downloaded_bytes,
            elapsed: file_started_at.elapsed(),
            retry_count,
        });
    }

    unreachable!("the final attempt returns")
}

async fn download_file_ranged(
    client: &Client,
    target: &DownloadTarget,
    destination: &Path,
    total: u64,
    response_metadata: Option<ResponseMetadata>,
    on_progress: &mut (dyn FnMut(FileProgress) + Send),
    is_cancelled: &(impl Fn() -> bool + Sync),
) -> Result<FileDownloadReport, Error> {
    let tmp_path = tmp_path_for(destination);
    let range_metadata_path = range_metadata_path_for(destination);
    let file_started_at = Instant::now();
    let range_metadata =
        prepare_range_download_metadata(target, destination, total, response_metadata.clone())?;

    let file = OpenOptions::new()
        .create(true)
        .read(true)
        .write(true)
        .truncate(false)
        .open(&tmp_path)?;
    file.set_len(total)?;

    let range_states = range_metadata
        .ranges
        .iter()
        .map(|range| RangePartState {
            downloaded_bytes: if range.complete {
                range_download_len(*range)
            } else {
                0
            },
            network_downloaded_bytes: 0,
            retry_count: 0,
        })
        .collect::<Vec<_>>();
    let range_states = Mutex::new(range_states);
    let range_metadata = Mutex::new(range_metadata);
    let on_progress = Mutex::new(on_progress);
    let range_download = RangeDownloadContext {
        client,
        target,
        total,
        response_metadata: response_metadata.as_ref(),
        range_states: &range_states,
        range_metadata: &range_metadata,
        range_metadata_path: &range_metadata_path,
        file_started_at,
        on_progress: &on_progress,
        is_cancelled,
    };

    range_download.emit_progress();

    let mut downloads = Vec::new();
    {
        #[expect(
            clippy::expect_used,
            reason = "A panic unwinds the download; its local state is not reused"
        )]
        let metadata = range_metadata.lock().expect("range metadata lock");
        for (part_index, range) in metadata.ranges.iter().copied().enumerate() {
            if range.complete {
                continue;
            }

            downloads.push(range_download.download_part(&file, part_index, range));
        }
    }

    try_join_all(downloads).await?;
    drop(file);
    range_download.emit_progress();

    if let Err(err) = check_sha256(&tmp_path, &target.sha256, &target.label).await {
        let _ = fs::remove_file(&tmp_path);
        let _ = fs::remove_file(&range_metadata_path);
        return Err(err);
    }

    if destination.exists() {
        fs::remove_file(destination)?;
    }
    fs::rename(&tmp_path, destination)?;
    let _ = fs::remove_file(&range_metadata_path);
    let _ = fs::remove_file(partial_metadata_path_for(destination));

    let final_size = file_size(destination).unwrap_or(total);
    if final_size != total {
        let _ = fs::remove_file(destination);
        return Err(Error::SizeMismatch {
            expected: total,
            actual: final_size,
        });
    }

    #[expect(
        clippy::expect_used,
        reason = "A panic unwinds the download; its local state is not reused"
    )]
    let states = range_states.lock().expect("range state lock");
    let network_downloaded_bytes = states
        .iter()
        .map(|state| state.network_downloaded_bytes)
        .sum::<u64>();
    let retry_count = states
        .iter()
        .map(|state| state.retry_count)
        .fold(0u32, u32::saturating_add);
    let elapsed = file_started_at.elapsed();
    Ok(FileDownloadReport {
        final_size,
        network_downloaded_bytes,
        elapsed,
        retry_count,
    })
}

impl RangeDownloadContext<'_, '_> {
    async fn download_part(
        &self,
        file: &File,
        part_index: usize,
        range: RangeDownloadPartMetadata,
    ) -> Result<(), Error> {
        let range_len = range_download_len(range);

        for attempt in 1..=MAX_ATTEMPTS {
            if (self.is_cancelled)() {
                return Err(Error::Cancelled);
            }

            {
                #[expect(
                    clippy::expect_used,
                    reason = "A panic unwinds the download; its local state is not reused"
                )]
                let mut states = self.range_states.lock().expect("range state lock");
                if let Some(state) = states.get_mut(part_index) {
                    state.downloaded_bytes = 0;
                }
            }
            self.emit_progress();

            let mut response = match request_model_range(
                self.client,
                &self.target.url,
                range,
                self.response_metadata,
            )
            .await
            {
                Ok(response) => response,
                Err(err) => {
                    if attempt == MAX_ATTEMPTS {
                        return Err(err);
                    }
                    self.increment_retry(part_index);
                    self.emit_progress();
                    continue;
                }
            };

            if response.status() != StatusCode::PARTIAL_CONTENT {
                let error = Error::Http(response.status().as_u16());
                if response.status() == StatusCode::OK
                    || response.status() == StatusCode::RANGE_NOT_SATISFIABLE
                    || attempt == MAX_ATTEMPTS
                    || !error.is_retryable()
                {
                    return Err(error);
                }
                self.increment_retry(part_index);
                self.emit_progress();
                continue;
            }

            validate_range_response(&response, range, self.total)?;

            let mut downloaded_in_range = 0u64;
            let mut last_progress = Instant::now();
            let mut retry_attempt = false;

            loop {
                if (self.is_cancelled)() {
                    return Err(Error::Cancelled);
                }

                let chunk = match response.chunk().await {
                    Ok(chunk) => chunk,
                    Err(err) => {
                        if attempt == MAX_ATTEMPTS {
                            return Err(Error::Network(err.to_string()));
                        }
                        self.increment_retry(part_index);
                        retry_attempt = true;
                        break;
                    }
                };
                let Some(chunk) = chunk else {
                    break;
                };

                let chunk_len = chunk.len() as u64;
                if chunk_len > range_len - downloaded_in_range {
                    return Err(Error::Protocol(
                        "received more bytes than requested".to_string(),
                    ));
                }

                write_all_at(file, chunk.as_ref(), range.start + downloaded_in_range)?;
                downloaded_in_range += chunk_len;

                {
                    #[expect(
                        clippy::expect_used,
                        reason = "A panic unwinds the download; its local state is not reused"
                    )]
                    let mut states = self.range_states.lock().expect("range state lock");
                    if let Some(state) = states.get_mut(part_index) {
                        state.downloaded_bytes = downloaded_in_range;
                        state.network_downloaded_bytes =
                            state.network_downloaded_bytes.saturating_add(chunk_len);
                    }
                }

                if last_progress.elapsed() >= PROGRESS_INTERVAL {
                    self.emit_progress();
                    last_progress = Instant::now();
                }
            }

            if retry_attempt {
                self.emit_progress();
                continue;
            }

            if downloaded_in_range != range_len {
                if attempt == MAX_ATTEMPTS {
                    return Err(Error::SizeMismatch {
                        expected: range_len,
                        actual: downloaded_in_range,
                    });
                }
                self.increment_retry(part_index);
                self.emit_progress();
                continue;
            }

            {
                #[expect(
                    clippy::expect_used,
                    reason = "A panic unwinds the download; its local state is not reused"
                )]
                let mut states = self.range_states.lock().expect("range state lock");
                if let Some(state) = states.get_mut(part_index) {
                    state.downloaded_bytes = range_len;
                }
            }
            self.mark_complete(part_index)?;
            self.emit_progress();
            return Ok(());
        }

        unreachable!("the final attempt returns")
    }

    fn emit_progress(&self) {
        #[expect(
            clippy::expect_used,
            reason = "A panic unwinds the download; its local state is not reused"
        )]
        let states = self.range_states.lock().expect("range state lock");
        let downloaded_bytes = states
            .iter()
            .map(|state| state.downloaded_bytes)
            .sum::<u64>()
            .min(self.total);
        let network_downloaded_bytes = states
            .iter()
            .map(|state| state.network_downloaded_bytes)
            .sum::<u64>();
        let retry_count = states
            .iter()
            .map(|state| state.retry_count)
            .fold(0u32, u32::saturating_add);
        drop(states);

        #[expect(
            clippy::expect_used,
            reason = "A panic unwinds the download; its local state is not reused"
        )]
        let mut callback = self.on_progress.lock().expect("progress lock");
        (**callback)(FileProgress {
            downloaded_bytes,
            total_bytes: Some(self.total),
            network_downloaded_bytes,
            elapsed: self.file_started_at.elapsed(),
            retry_count,
        });
    }

    fn increment_retry(&self, part_index: usize) {
        #[expect(
            clippy::expect_used,
            reason = "A panic unwinds the download; its local state is not reused"
        )]
        let mut states = self.range_states.lock().expect("range state lock");
        if let Some(state) = states.get_mut(part_index) {
            state.retry_count = state.retry_count.saturating_add(1);
        }
    }

    fn mark_complete(&self, part_index: usize) -> Result<(), Error> {
        #[expect(
            clippy::expect_used,
            reason = "A panic unwinds the download; its local state is not reused"
        )]
        let mut metadata = self.range_metadata.lock().expect("range metadata lock");
        if let Some(range) = metadata.ranges.get_mut(part_index) {
            range.complete = true;
        }
        write_range_download_metadata(self.range_metadata_path, &metadata)
    }
}

async fn request_file(
    client: &Client,
    url: &str,
    resume_from: u64,
    if_range: Option<&str>,
) -> Result<Response, Error> {
    let mut request = client.get(url);
    if resume_from > 0
        && let Some(if_range) = if_range
    {
        request = request
            .header(RANGE, format!("bytes={resume_from}-"))
            .header(IF_RANGE, if_range);
    }
    request
        .send()
        .await
        .map_err(|err| Error::Network(err.to_string()))
}

async fn request_model_range(
    client: &Client,
    url: &str,
    range: RangeDownloadPartMetadata,
    response_metadata: Option<&ResponseMetadata>,
) -> Result<Response, Error> {
    let mut request = client
        .get(url)
        .header(RANGE, format!("bytes={}-{}", range.start, range.end));
    if let Some(if_range) = if_range_header_value(response_metadata) {
        request = request.header(IF_RANGE, if_range);
    }
    request
        .send()
        .await
        .map_err(|err| Error::Network(err.to_string()))
}

async fn fetch_download_probe(client: &Client, url: &str) -> DownloadProbe {
    let response = client.head(url).send().await.ok();
    let Some(response) = response else {
        return DownloadProbe::default();
    };
    if !response.status().is_success() {
        return DownloadProbe::default();
    }
    let content_length = response
        .content_length()
        .filter(|value| *value > 0)
        .or_else(|| {
            // HEAD responses have no body, so reqwest can report length 0.
            response
                .headers()
                .get("Content-Length")
                .and_then(|value| value.to_str().ok())
                .and_then(|value| value.parse().ok())
                .filter(|value| *value > 0)
        });
    let supports_ranges = response
        .headers()
        .get(ACCEPT_RANGES)
        .and_then(|value| value.to_str().ok())
        .is_some_and(|value| value.eq_ignore_ascii_case("bytes"));

    DownloadProbe {
        content_length,
        supports_ranges,
        response_metadata: Some(response_metadata(&response)),
    }
}

fn should_use_range_download(total: u64, probe: &DownloadProbe) -> bool {
    total >= MIN_RANGE_DOWNLOAD_BYTES && probe.supports_ranges
}

fn validate_reported_size(reported: Option<u64>, expected: u64) -> Result<(), Error> {
    if let Some(actual) = reported
        && actual != expected
    {
        return Err(Error::SizeMismatch { expected, actual });
    }
    Ok(())
}

fn prepare_range_download_metadata(
    target: &DownloadTarget,
    destination: &Path,
    total: u64,
    response_metadata: Option<ResponseMetadata>,
) -> Result<RangeDownloadMetadata, Error> {
    let tmp_path = tmp_path_for(destination);
    let ranges = range_download_parts(total, RANGE_DOWNLOAD_CONCURRENCY);

    if tmp_path.exists()
        && let Some(metadata) = read_range_download_metadata(destination)
        && file_size(&tmp_path) == Some(total)
        && range_download_metadata_matches(
            &metadata,
            target,
            total,
            response_metadata.as_ref(),
            &ranges,
        )
    {
        return Ok(metadata);
    }

    cleanup_range_download(destination);
    let metadata = RangeDownloadMetadata {
        url: target.url.clone(),
        sha256: target.sha256.clone(),
        size_bytes: total,
        etag: response_metadata
            .as_ref()
            .and_then(|metadata| metadata.etag.clone()),
        last_modified: response_metadata
            .as_ref()
            .and_then(|metadata| metadata.last_modified.clone()),
        ranges,
    };
    write_range_download_metadata(&range_metadata_path_for(destination), &metadata)?;
    Ok(metadata)
}

fn range_download_parts(total: u64, concurrency: usize) -> Vec<RangeDownloadPartMetadata> {
    if total == 0 || concurrency == 0 {
        return Vec::new();
    }

    let max_parts = usize::try_from(total).unwrap_or(concurrency);
    let part_count = concurrency.min(max_parts).max(1);
    let part_count_u64 = part_count as u64;
    let base_len = total / part_count_u64;
    let remainder = total % part_count_u64;
    let mut start = 0u64;
    let mut ranges = Vec::with_capacity(part_count);

    for index in 0..part_count {
        let len = base_len + if (index as u64) < remainder { 1 } else { 0 };
        let end = start + len - 1;
        ranges.push(RangeDownloadPartMetadata {
            start,
            end,
            complete: false,
        });
        start = end + 1;
    }

    ranges
}

fn range_download_metadata_matches(
    metadata: &RangeDownloadMetadata,
    target: &DownloadTarget,
    total: u64,
    response_metadata: Option<&ResponseMetadata>,
    ranges: &[RangeDownloadPartMetadata],
) -> bool {
    metadata.url == target.url
        && metadata.sha256.eq_ignore_ascii_case(&target.sha256)
        && metadata.size_bytes == total
        && range_download_validators_match(metadata, response_metadata)
        && metadata.ranges.len() == ranges.len()
        && metadata
            .ranges
            .iter()
            .zip(ranges)
            .all(|(left, right)| left.start == right.start && left.end == right.end)
}

fn range_download_validators_match(
    metadata: &RangeDownloadMetadata,
    response_metadata: Option<&ResponseMetadata>,
) -> bool {
    let Some(response_metadata) = response_metadata else {
        return metadata.etag.is_none() && metadata.last_modified.is_none();
    };

    if let Some(expected_etag) = response_metadata.etag.as_deref() {
        return metadata.etag.as_deref() == Some(expected_etag);
    }
    if let Some(expected_last_modified) = response_metadata.last_modified.as_deref() {
        return metadata.last_modified.as_deref() == Some(expected_last_modified);
    }

    metadata.etag.is_none() && metadata.last_modified.is_none()
}

fn range_download_len(range: RangeDownloadPartMetadata) -> u64 {
    range.end.saturating_sub(range.start).saturating_add(1)
}

fn validate_range_response(
    response: &Response,
    range: RangeDownloadPartMetadata,
    total: u64,
) -> Result<(), Error> {
    let content_range = response
        .headers()
        .get(CONTENT_RANGE)
        .and_then(|value| value.to_str().ok())
        .and_then(parse_content_range)
        .ok_or_else(|| Error::Protocol("range response had no valid Content-Range".to_string()))?;

    if content_range.start != range.start || content_range.end != range.end {
        return Err(Error::Protocol(format!(
            "range mismatch: expected {}-{}, got {}-{}",
            range.start, range.end, content_range.start, content_range.end
        )));
    }

    if let Some(content_total) = content_range.total
        && content_total != total
    {
        return Err(Error::Protocol(format!(
            "range total mismatch: expected {total}, got {content_total}"
        )));
    }

    if let Some(content_length) = response.content_length() {
        let expected_length = range_download_len(range);
        if content_length != expected_length {
            return Err(Error::Protocol(format!(
                "range length mismatch: expected {expected_length}, got {content_length}"
            )));
        }
    }

    Ok(())
}

fn resumed_content_range_start(response: &Response) -> Option<u64> {
    response
        .headers()
        .get(CONTENT_RANGE)
        .and_then(|value| value.to_str().ok())
        .and_then(parse_content_range)
        .map(|range| range.start)
}

fn if_range_header_value(response_metadata: Option<&ResponseMetadata>) -> Option<String> {
    response_metadata.and_then(|metadata| {
        metadata
            .etag
            .clone()
            .or_else(|| metadata.last_modified.clone())
    })
}

fn content_total(response: &Response, resume_from: u64) -> Option<u64> {
    let content_range_total = response
        .headers()
        .get(CONTENT_RANGE)
        .and_then(|value| value.to_str().ok())
        .and_then(parse_content_range_total);
    let content_length = response.content_length().filter(|value| *value > 0);

    content_range_total.or_else(|| {
        if resume_from > 0 && response.status() == StatusCode::PARTIAL_CONTENT {
            content_length.map(|value| value.saturating_add(resume_from))
        } else {
            content_length
        }
    })
}

fn parse_content_range_total(value: &str) -> Option<u64> {
    parse_content_range(value)?.total
}

fn parse_content_range(value: &str) -> Option<ContentRange> {
    let value = value.trim();
    let value = value.strip_prefix("bytes ")?;
    let (range, total) = value.split_once('/')?;
    let (start, end) = range.split_once('-')?;
    let start = start.parse().ok()?;
    let end = end.parse().ok()?;
    if end < start {
        return None;
    }
    let total = if total == "*" {
        None
    } else {
        Some(total.parse().ok()?)
    };

    Some(ContentRange { start, end, total })
}

enum ProgressPhase<'a> {
    Preparing,
    File {
        label: &'a str,
        index: usize,
        complete: bool,
    },
    Complete,
}

fn emit_progress<F: FnMut(Progress)>(
    phase: ProgressPhase,
    total_bytes: Option<u64>,
    file_states: &[FileProgress],
    on_progress: &mut F,
) {
    let downloaded_bytes = file_states
        .iter()
        .map(|state| state.downloaded_bytes)
        .sum::<u64>();
    let file_state = match &phase {
        ProgressPhase::File { index, .. } => file_states.get(*index).copied(),
        _ => None,
    };
    let total_bytes = match phase {
        ProgressPhase::Complete => total_bytes.or(Some(downloaded_bytes)),
        _ => total_bytes.or_else(|| {
            let total = file_states
                .iter()
                .filter_map(|state| state.total_bytes)
                .sum::<u64>();
            (total > 0).then_some(total)
        }),
    };

    let (label, file_complete) = match phase {
        ProgressPhase::Preparing => ("Preparing downloads", false),
        ProgressPhase::File {
            label, complete, ..
        } => (label, complete),
        ProgressPhase::Complete => ("Complete", false),
    };

    on_progress(Progress {
        label: label.to_string(),
        downloaded_bytes,
        total_bytes,
        file_downloaded_bytes: file_state.map(|state| state.downloaded_bytes).unwrap_or(0),
        file_elapsed_ms: file_state
            .map(|state| duration_ms(state.elapsed))
            .unwrap_or(0),
        file_bytes_per_second: file_state
            .map(|state| bytes_per_second(state.network_downloaded_bytes, state.elapsed))
            .unwrap_or(0.0),
        file_retry_count: file_state.map(|state| state.retry_count).unwrap_or(0),
        file_complete,
    });
}

fn duration_ms(duration: Duration) -> u64 {
    u64::try_from(duration.as_millis()).unwrap_or(u64::MAX)
}

fn bytes_per_second(bytes: u64, elapsed: Duration) -> f64 {
    let seconds = elapsed.as_secs_f64();
    if seconds > 0.0 {
        bytes as f64 / seconds
    } else {
        0.0
    }
}

async fn prepare_cached_download(target: &DownloadTarget, destination: &Path) -> bool {
    if file_size(destination) != Some(target.expected_size)
        || check_sha256(destination, &target.sha256, &target.label)
            .await
            .is_err()
    {
        return false;
    }
    cleanup_range_download(destination);
    true
}

fn response_metadata(response: &Response) -> ResponseMetadata {
    ResponseMetadata {
        etag: response
            .headers()
            .get(ETAG)
            .and_then(|value| value.to_str().ok())
            .map(ToString::to_string),
        last_modified: response
            .headers()
            .get(LAST_MODIFIED)
            .and_then(|value| value.to_str().ok())
            .map(ToString::to_string),
    }
}

fn read_range_download_metadata(path: &Path) -> Option<RangeDownloadMetadata> {
    let text = fs::read_to_string(range_metadata_path_for(path)).ok()?;
    serde_json::from_str(&text).ok()
}

fn write_range_download_metadata(
    path: &Path,
    metadata: &RangeDownloadMetadata,
) -> Result<(), Error> {
    let text = serde_json::to_string_pretty(metadata)?;
    fs::write(path, text)?;
    Ok(())
}

pub fn sha256_file(path: &Path) -> Result<String, Error> {
    use std::io::Read;
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0u8; 1024 * 1024];
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
    }
    let mut hex = String::with_capacity(64);
    for byte in hasher.finalize() {
        hex.push_str(&format!("{byte:02x}"));
    }
    Ok(hex)
}

async fn check_sha256(path: &Path, expected: &str, label: &str) -> Result<(), Error> {
    let path = path.to_owned();
    let expected = expected.to_owned();
    let label = label.to_owned();
    tokio::task::spawn_blocking(move || check_sha256_blocking(&path, &expected, &label))
        .await
        .map_err(|error| Error::Io(std::io::Error::other(error)))?
}

fn check_sha256_blocking(path: &Path, expected: &str, label: &str) -> Result<(), Error> {
    let actual = sha256_file(path)?;
    if actual != expected.trim().to_ascii_lowercase() {
        return Err(Error::Validation(format!(
            "{label} checksum mismatch: expected {expected}, got {actual}"
        )));
    }
    Ok(())
}

fn range_metadata_path_for(path: &Path) -> PathBuf {
    PathBuf::from(format!("{}.tmp.ranges.json", path.display()))
}

fn partial_metadata_path_for(path: &Path) -> PathBuf {
    PathBuf::from(format!("{}.tmp.partial.json", path.display()))
}

fn partial_download_validator(destination: &Path, target: &DownloadTarget) -> Option<String> {
    let text = fs::read_to_string(partial_metadata_path_for(destination)).ok()?;
    let metadata: PartialDownloadMetadata = serde_json::from_str(&text).ok()?;
    if metadata.url != target.url || !metadata.sha256.eq_ignore_ascii_case(&target.sha256) {
        return None;
    }
    metadata.etag.or(metadata.last_modified)
}

fn write_partial_download_metadata(
    destination: &Path,
    target: &DownloadTarget,
    response_metadata: &ResponseMetadata,
) -> Result<(), Error> {
    let metadata = PartialDownloadMetadata {
        url: target.url.clone(),
        sha256: target.sha256.clone(),
        etag: response_metadata.etag.clone(),
        last_modified: response_metadata.last_modified.clone(),
    };
    let text = serde_json::to_string_pretty(&metadata)?;
    fs::write(partial_metadata_path_for(destination), text)?;
    Ok(())
}

fn cleanup_range_download(destination: &Path) {
    let _ = fs::remove_file(tmp_path_for(destination));
    let _ = fs::remove_file(range_metadata_path_for(destination));
    let _ = fs::remove_file(partial_metadata_path_for(destination));
}

#[cfg(test)]
fn now_ms() -> u64 {
    use std::time::{SystemTime, UNIX_EPOCH};
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| u64::try_from(duration.as_millis()).unwrap_or(u64::MAX))
        .unwrap_or(0)
}

fn existing_download_bytes(
    target: &DownloadTarget,
    destination: &Path,
    probe: &DownloadProbe,
    cached: bool,
) -> u64 {
    if cached {
        return file_size(destination).unwrap_or(0);
    }
    if destination.exists() {
        return 0;
    }

    if range_metadata_path_for(destination).exists() {
        let total = target.expected_size;
        if probe
            .content_length
            .is_none_or(|reported| reported == total)
        {
            let ranges = range_download_parts(total, RANGE_DOWNLOAD_CONCURRENCY);
            if let Some(metadata) = read_range_download_metadata(destination)
                && file_size(&tmp_path_for(destination)) == Some(total)
                && range_download_metadata_matches(
                    &metadata,
                    target,
                    total,
                    probe.response_metadata.as_ref(),
                    &ranges,
                )
            {
                return metadata
                    .ranges
                    .iter()
                    .filter(|range| range.complete)
                    .map(|range| range_download_len(*range))
                    .sum();
            }
        }
        return 0;
    }

    partial_download_validator(destination, target)
        .and_then(|_| file_size(&tmp_path_for(destination)))
        .filter(|size| *size <= target.expected_size)
        .unwrap_or(0)
}

fn file_size(path: &Path) -> Option<u64> {
    fs::metadata(path).ok().map(|metadata| metadata.len())
}

fn tmp_path_for(destination: &Path) -> PathBuf {
    PathBuf::from(format!("{}.tmp", destination.display()))
}

#[cfg(unix)]
fn write_all_at(file: &File, mut bytes: &[u8], mut offset: u64) -> std::io::Result<()> {
    use std::os::unix::fs::FileExt;

    while !bytes.is_empty() {
        let written = file.write_at(bytes, offset)?;
        if written == 0 {
            return Err(std::io::Error::new(
                ErrorKind::WriteZero,
                "failed to write range bytes",
            ));
        }
        offset = offset.saturating_add(written as u64);
        bytes = &bytes[written..];
    }

    Ok(())
}

#[cfg(windows)]
fn write_all_at(file: &File, mut bytes: &[u8], mut offset: u64) -> std::io::Result<()> {
    use std::os::windows::fs::FileExt;

    while !bytes.is_empty() {
        let written = file.seek_write(bytes, offset)?;
        if written == 0 {
            return Err(std::io::Error::new(
                ErrorKind::WriteZero,
                "failed to write range bytes",
            ));
        }
        offset = offset.saturating_add(written as u64);
        bytes = &bytes[written..];
    }

    Ok(())
}

#[cfg(not(any(unix, windows)))]
fn write_all_at(file: &File, bytes: &[u8], offset: u64) -> std::io::Result<()> {
    use std::io::{Seek, SeekFrom};

    let mut file = file.try_clone()?;
    file.seek(SeekFrom::Start(offset))?;
    file.write_all(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader};
    use std::net::{TcpListener, TcpStream};
    use std::sync::Arc;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::thread;

    async fn download(
        targets: Vec<DownloadTarget>,
        on_progress: impl FnMut(Progress) + Send,
        is_cancelled: bool,
    ) -> Result<(), Error> {
        let cancellation = CancellationToken::default();
        if is_cancelled {
            cancellation.cancel();
        }
        Downloader::new()?
            .download(targets, on_progress, cancellation)
            .await
    }

    #[test]
    fn range_download_parts_split_file_into_four_ranges() {
        let ranges = range_download_parts(10, 4);

        assert_eq!(
            ranges,
            vec![
                RangeDownloadPartMetadata {
                    start: 0,
                    end: 2,
                    complete: false,
                },
                RangeDownloadPartMetadata {
                    start: 3,
                    end: 5,
                    complete: false,
                },
                RangeDownloadPartMetadata {
                    start: 6,
                    end: 7,
                    complete: false,
                },
                RangeDownloadPartMetadata {
                    start: 8,
                    end: 9,
                    complete: false,
                },
            ]
        );
        assert_eq!(
            ranges
                .iter()
                .map(|range| range_download_len(*range))
                .sum::<u64>(),
            10
        );
    }

    #[test]
    fn range_download_parts_do_not_create_empty_ranges() {
        let ranges = range_download_parts(3, 4);

        assert_eq!(ranges.len(), 3);
        assert!(ranges.iter().all(|range| range_download_len(*range) == 1));
    }

    #[test]
    fn parse_content_range_accepts_known_and_unknown_totals() {
        assert_eq!(
            parse_content_range("bytes 10-19/100"),
            Some(ContentRange {
                start: 10,
                end: 19,
                total: Some(100),
            })
        );
        assert_eq!(
            parse_content_range("bytes 10-19/*"),
            Some(ContentRange {
                start: 10,
                end: 19,
                total: None,
            })
        );
    }

    #[test]
    fn parse_content_range_rejects_invalid_ranges() {
        assert_eq!(parse_content_range("bytes 20-10/100"), None);
        assert_eq!(parse_content_range("items 10-19/100"), None);
        assert_eq!(parse_content_range("bytes 10-19/not-a-number"), None);
    }

    #[tokio::test]
    async fn download_uses_four_ranges_when_server_supports_ranges() {
        let bytes = Arc::new(sample_bytes(MIN_RANGE_DOWNLOAD_BYTES as usize + 123));
        let head_count = Arc::new(AtomicUsize::new(0));
        let range_get_count = Arc::new(AtomicUsize::new(0));
        let full_get_count = Arc::new(AtomicUsize::new(0));
        let running = Arc::new(AtomicBool::new(true));

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind test server");
        listener
            .set_nonblocking(true)
            .expect("configure test server");
        let address = listener.local_addr().expect("test server address");
        let server = {
            let bytes = Arc::clone(&bytes);
            let head_count = Arc::clone(&head_count);
            let range_get_count = Arc::clone(&range_get_count);
            let full_get_count = Arc::clone(&full_get_count);
            let running = Arc::clone(&running);
            thread::spawn(move || {
                while running.load(Ordering::SeqCst) {
                    match listener.accept() {
                        Ok((stream, _)) => {
                            stream.set_nonblocking(false).ok();
                            let bytes = Arc::clone(&bytes);
                            let head_count = Arc::clone(&head_count);
                            let range_get_count = Arc::clone(&range_get_count);
                            let full_get_count = Arc::clone(&full_get_count);
                            thread::spawn(move || {
                                handle_range_test_request(
                                    stream,
                                    bytes,
                                    head_count,
                                    range_get_count,
                                    full_get_count,
                                );
                            });
                        }
                        Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                            thread::sleep(Duration::from_millis(5));
                        }
                        Err(_) => break,
                    }
                }
            })
        };

        let test_dir = scratch_dir("range-download");
        let destination = test_dir.join("model.bin");
        let url = format!("http://{address}/model.bin");

        let result = download(
            vec![DownloadTarget {
                label: "Model".to_string(),
                url,
                expected_size: bytes.len() as u64,
                destination: destination.clone(),
                sha256: sha_hex(&bytes),
            }],
            |_| {},
            false,
        )
        .await;

        running.store(false, Ordering::SeqCst);
        let _ = TcpStream::connect(address);
        server.join().expect("join test server");

        result.expect("range download succeeds");
        assert_eq!(
            fs::read(&destination).expect("read downloaded file"),
            *bytes
        );
        assert_eq!(head_count.load(Ordering::SeqCst), 1);
        assert_eq!(
            range_get_count.load(Ordering::SeqCst),
            RANGE_DOWNLOAD_CONCURRENCY,
            "full GET count: {}",
            full_get_count.load(Ordering::SeqCst)
        );
        assert_eq!(full_get_count.load(Ordering::SeqCst), 0);
        assert!(!range_metadata_path_for(&destination).exists());

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn download_uses_single_stream_when_server_lacks_range_support() {
        let bytes = Arc::new(sample_bytes(MIN_RANGE_DOWNLOAD_BYTES as usize + 123));
        let get_count = Arc::new(AtomicUsize::new(0));

        let server = {
            let bytes = Arc::clone(&bytes);
            let get_count = Arc::clone(&get_count);
            TestServer::spawn(move |stream| {
                handle_no_range_test_request(stream, Arc::clone(&bytes), Arc::clone(&get_count));
            })
        };

        let test_dir = scratch_dir("single-download");
        let destination = test_dir.join("model.bin");

        let result = download(
            vec![DownloadTarget {
                label: "Model".to_string(),
                url: server.url("/model.bin"),
                expected_size: bytes.len() as u64,
                destination: destination.clone(),
                sha256: sha_hex(&bytes),
            }],
            |_| {},
            false,
        )
        .await;

        result.expect("single-stream download succeeds");
        assert_eq!(
            fs::read(&destination).expect("read downloaded file"),
            *bytes
        );
        assert_eq!(get_count.load(Ordering::SeqCst), 1);

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn reported_size_mismatch_is_rejected_before_preallocation() {
        let expected_size = MIN_RANGE_DOWNLOAD_BYTES;
        let reported_size = expected_size * 2;
        let get_count = Arc::new(AtomicUsize::new(0));
        let server = {
            let get_count = Arc::clone(&get_count);
            TestServer::spawn(move |mut stream| {
                let Some(request) = read_test_request(&stream) else {
                    return;
                };
                if request.line.starts_with("HEAD ") {
                    let response = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {reported_size}\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n"
                    );
                    let _ = stream.write_all(response.as_bytes());
                } else {
                    get_count.fetch_add(1, Ordering::SeqCst);
                }
            })
        };

        let test_dir = scratch_dir("reported-size-mismatch");
        let destination = test_dir.join("model.bin");
        let result = download(
            vec![DownloadTarget {
                label: "Model".to_string(),
                url: server.url("/model.bin"),
                expected_size,
                destination: destination.clone(),
                sha256: "0".repeat(64),
            }],
            |_| {},
            false,
        )
        .await;

        assert!(matches!(
            result,
            Err(Error::Target { source, .. })
                if matches!(*source, Error::SizeMismatch { expected, actual }
                    if expected == expected_size && actual == reported_size)
        ));
        assert_eq!(get_count.load(Ordering::SeqCst), 0);
        assert!(!tmp_path_for(&destination).exists());

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn headerless_stream_is_bounded_by_expected_size() {
        let expected = Arc::new(sample_bytes(512));
        let served = Arc::new(sample_bytes(513));
        let expected_size = expected.len() as u64;
        let served_size = served.len() as u64;
        let get_count = Arc::new(AtomicUsize::new(0));
        let server = {
            let served = Arc::clone(&served);
            let get_count = Arc::clone(&get_count);
            TestServer::spawn(move |stream| {
                handle_headerless_test_request(stream, Arc::clone(&served), Arc::clone(&get_count));
            })
        };

        let test_dir = scratch_dir("bounded-headerless-download");
        let destination = test_dir.join("model.bin");
        let result = download(
            vec![DownloadTarget {
                label: "Model".to_string(),
                url: server.url("/model.bin"),
                expected_size,
                destination: destination.clone(),
                sha256: sha_hex(&expected),
            }],
            |_| {},
            false,
        )
        .await;

        assert!(matches!(
            result,
            Err(Error::Target { source, .. })
                if matches!(*source, Error::SizeMismatch { expected, actual }
                    if expected == expected_size && actual == served_size)
        ));
        assert_eq!(get_count.load(Ordering::SeqCst), 1);
        assert!(!destination.exists());
        assert!(!tmp_path_for(&destination).exists());

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn headerless_stream_with_expected_size_succeeds() {
        let bytes = Arc::new(sample_bytes(512));
        let get_count = Arc::new(AtomicUsize::new(0));
        let server = {
            let bytes = Arc::clone(&bytes);
            let get_count = Arc::clone(&get_count);
            TestServer::spawn(move |stream| {
                handle_headerless_test_request(stream, Arc::clone(&bytes), Arc::clone(&get_count));
            })
        };

        let test_dir = scratch_dir("expected-headerless-download");
        let destination = test_dir.join("model.bin");
        download(
            vec![DownloadTarget {
                label: "Model".to_string(),
                url: server.url("/model.bin"),
                expected_size: bytes.len() as u64,
                destination: destination.clone(),
                sha256: sha_hex(&bytes),
            }],
            |_| {},
            false,
        )
        .await
        .expect("headerless download succeeds");

        assert_eq!(
            fs::read(&destination).expect("read downloaded file"),
            *bytes
        );
        assert_eq!(get_count.load(Ordering::SeqCst), 1);

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn downloads_files_sequentially() {
        let bytes = Arc::new(sample_bytes(512));
        let active = Arc::new(AtomicUsize::new(0));
        let max_active = Arc::new(AtomicUsize::new(0));

        let server = {
            let bytes = Arc::clone(&bytes);
            let active = Arc::clone(&active);
            let max_active = Arc::clone(&max_active);
            TestServer::spawn(move |mut stream| {
                let Some(request) = read_test_request(&stream) else {
                    return;
                };
                let is_get = request.line.starts_with("GET ");
                if is_get {
                    let current = active.fetch_add(1, Ordering::SeqCst) + 1;
                    max_active.fetch_max(current, Ordering::SeqCst);
                    thread::sleep(Duration::from_millis(50));
                }
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    bytes.len()
                );
                let _ = stream.write_all(response.as_bytes());
                if is_get {
                    let _ = stream.write_all(bytes.as_slice());
                    active.fetch_sub(1, Ordering::SeqCst);
                }
            })
        };

        let test_dir = scratch_dir("sequential-downloads");
        let targets = ["model", "projector"].map(|label| DownloadTarget {
            label: label.to_string(),
            url: server.url(&format!("/{label}.bin")),
            expected_size: bytes.len() as u64,
            destination: test_dir.join(format!("{label}.bin")),
            sha256: sha_hex(&bytes),
        });

        download(targets.into(), |_| {}, false)
            .await
            .expect("downloads succeed");
        assert_eq!(max_active.load(Ordering::SeqCst), 1);

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn completed_download_is_served_from_cache() {
        let bytes = Arc::new(sample_bytes(MIN_RANGE_DOWNLOAD_BYTES as usize + 123));
        let head_count = Arc::new(AtomicUsize::new(0));
        let range_get_count = Arc::new(AtomicUsize::new(0));
        let full_get_count = Arc::new(AtomicUsize::new(0));

        let server = {
            let bytes = Arc::clone(&bytes);
            let head_count = Arc::clone(&head_count);
            let range_get_count = Arc::clone(&range_get_count);
            let full_get_count = Arc::clone(&full_get_count);
            TestServer::spawn(move |stream| {
                handle_range_test_request(
                    stream,
                    Arc::clone(&bytes),
                    Arc::clone(&head_count),
                    Arc::clone(&range_get_count),
                    Arc::clone(&full_get_count),
                );
            })
        };

        let test_dir = scratch_dir("cache-skip-download");
        let destination = test_dir.join("model.bin");
        let target = DownloadTarget {
            label: "Model".to_string(),
            url: server.url("/model.bin"),
            expected_size: bytes.len() as u64,
            destination: destination.clone(),
            sha256: sha_hex(&bytes),
        };

        download(vec![target.clone()], |_| {}, false)
            .await
            .expect("first download succeeds");
        let requests_after_first =
            head_count.load(Ordering::SeqCst) + range_get_count.load(Ordering::SeqCst);
        assert!(requests_after_first > 0);

        download(vec![target], |_| {}, false)
            .await
            .expect("second download succeeds");
        assert_eq!(
            head_count.load(Ordering::SeqCst) + range_get_count.load(Ordering::SeqCst),
            requests_after_first,
            "cached download must not hit the network again"
        );
        assert_eq!(fs::read(&destination).expect("read cached file"), *bytes);

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn cache_hit_is_revalidated_and_reheals_on_corruption() {
        let bytes = Arc::new(sample_bytes(512));
        let get_count = Arc::new(AtomicUsize::new(0));

        let server = {
            let bytes = Arc::clone(&bytes);
            let get_count = Arc::clone(&get_count);
            TestServer::spawn(move |stream| {
                handle_no_range_test_request(stream, Arc::clone(&bytes), Arc::clone(&get_count));
            })
        };

        let test_dir = scratch_dir("revalidate-download");
        let destination = test_dir.join("model.bin");
        let target = DownloadTarget {
            label: "Model".to_string(),
            url: server.url("/model.bin"),
            expected_size: bytes.len() as u64,
            destination: destination.clone(),
            sha256: sha_hex(&bytes),
        };

        download(vec![target.clone()], |_| {}, false)
            .await
            .expect("first download succeeds");
        assert_eq!(get_count.load(Ordering::SeqCst), 1);

        let mut data = fs::read(&destination).expect("read cached file");
        data[0] = data[0].wrapping_add(1);
        fs::write(&destination, &data).expect("corrupt cached file");

        download(vec![target], |_| {}, false)
            .await
            .expect("second download re-heals the corrupt cache");
        assert_eq!(
            get_count.load(Ordering::SeqCst),
            2,
            "corrupt cache must be re-downloaded, not served"
        );
        assert_eq!(fs::read(&destination).expect("read healed file"), *bytes);

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn existing_valid_file_without_sidecar_is_adopted() {
        let bytes = Arc::new(sample_bytes(512));
        let get_count = Arc::new(AtomicUsize::new(0));

        let server = {
            let bytes = Arc::clone(&bytes);
            let get_count = Arc::clone(&get_count);
            TestServer::spawn(move |stream| {
                handle_no_range_test_request(stream, Arc::clone(&bytes), Arc::clone(&get_count));
            })
        };

        let test_dir = scratch_dir("adopt-download");
        let destination = test_dir.join("model.bin");
        fs::write(&destination, bytes.as_slice()).expect("place existing file");

        let target = DownloadTarget {
            label: "Model".to_string(),
            url: server.url("/model.bin"),
            expected_size: bytes.len() as u64,
            destination: destination.clone(),
            sha256: sha_hex(&bytes),
        };

        download(vec![target], |_| {}, false)
            .await
            .expect("fetch adopts existing file");

        assert_eq!(
            get_count.load(Ordering::SeqCst),
            0,
            "an existing valid file must not be re-downloaded"
        );
        assert_eq!(fs::read(&destination).expect("read adopted file"), *bytes);

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn single_stream_download_resumes_from_partial_tmp() {
        let bytes = Arc::new(sample_bytes(512));
        let head_count = Arc::new(AtomicUsize::new(0));
        let range_get_count = Arc::new(AtomicUsize::new(0));
        let full_get_count = Arc::new(AtomicUsize::new(0));

        let server = {
            let bytes = Arc::clone(&bytes);
            let head_count = Arc::clone(&head_count);
            let range_get_count = Arc::clone(&range_get_count);
            let full_get_count = Arc::clone(&full_get_count);
            TestServer::spawn(move |stream| {
                handle_range_test_request(
                    stream,
                    Arc::clone(&bytes),
                    Arc::clone(&head_count),
                    Arc::clone(&range_get_count),
                    Arc::clone(&full_get_count),
                );
            })
        };

        let test_dir = scratch_dir("resume-download");
        let destination = test_dir.join("model.bin");
        let target = DownloadTarget {
            label: "Model".to_string(),
            url: server.url("/model.bin"),
            expected_size: bytes.len() as u64,
            destination: destination.clone(),
            sha256: sha_hex(&bytes),
        };
        fs::write(tmp_path_for(&destination), &bytes[..256]).expect("place partial tmp");
        write_partial_download_metadata(
            &destination,
            &target,
            &ResponseMetadata {
                etag: Some("\"test-etag\"".to_string()),
                last_modified: None,
            },
        )
        .expect("write partial sidecar");

        download(vec![target], |_| {}, false)
            .await
            .expect("resume succeeds");

        assert_eq!(
            fs::read(&destination).expect("read downloaded file"),
            *bytes
        );
        assert_eq!(
            range_get_count.load(Ordering::SeqCst),
            1,
            "resume must continue with a single ranged GET"
        );
        assert_eq!(full_get_count.load(Ordering::SeqCst), 0);
        assert!(!tmp_path_for(&destination).exists());
        assert!(!partial_metadata_path_for(&destination).exists());

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn single_stream_download_restarts_when_resume_validator_is_stale() {
        let bytes = Arc::new(sample_bytes(512));
        let head_count = Arc::new(AtomicUsize::new(0));
        let range_get_count = Arc::new(AtomicUsize::new(0));
        let full_get_count = Arc::new(AtomicUsize::new(0));

        let server = {
            let bytes = Arc::clone(&bytes);
            let head_count = Arc::clone(&head_count);
            let range_get_count = Arc::clone(&range_get_count);
            let full_get_count = Arc::clone(&full_get_count);
            TestServer::spawn(move |stream| {
                handle_range_test_request(
                    stream,
                    Arc::clone(&bytes),
                    Arc::clone(&head_count),
                    Arc::clone(&range_get_count),
                    Arc::clone(&full_get_count),
                );
            })
        };

        let test_dir = scratch_dir("stale-resume-download");
        let destination = test_dir.join("model.bin");
        let target = DownloadTarget {
            label: "Model".to_string(),
            url: server.url("/model.bin"),
            expected_size: bytes.len() as u64,
            destination: destination.clone(),
            sha256: sha_hex(&bytes),
        };
        fs::write(tmp_path_for(&destination), vec![0xAAu8; 256]).expect("place stale tmp");
        write_partial_download_metadata(
            &destination,
            &target,
            &ResponseMetadata {
                etag: Some("\"other-etag\"".to_string()),
                last_modified: None,
            },
        )
        .expect("write stale partial sidecar");

        download(vec![target], |_| {}, false)
            .await
            .expect("restart succeeds");

        assert_eq!(
            fs::read(&destination).expect("read downloaded file"),
            *bytes
        );
        assert_eq!(
            full_get_count.load(Ordering::SeqCst),
            1,
            "a stale validator must trigger a full restart, not an append"
        );
        assert_eq!(range_get_count.load(Ordering::SeqCst), 0);

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn single_stream_download_ignores_partial_without_sidecar() {
        let bytes = Arc::new(sample_bytes(512));
        let get_count = Arc::new(AtomicUsize::new(0));

        let server = {
            let bytes = Arc::clone(&bytes);
            let get_count = Arc::clone(&get_count);
            TestServer::spawn(move |stream| {
                handle_no_range_test_request(stream, Arc::clone(&bytes), Arc::clone(&get_count));
            })
        };

        let test_dir = scratch_dir("no-sidecar-resume-download");
        let destination = test_dir.join("model.bin");
        fs::write(tmp_path_for(&destination), &bytes[..256]).expect("place orphan tmp");

        let target = DownloadTarget {
            label: "Model".to_string(),
            url: server.url("/model.bin"),
            expected_size: bytes.len() as u64,
            destination: destination.clone(),
            sha256: sha_hex(&bytes),
        };

        download(vec![target], |_| {}, false)
            .await
            .expect("fresh download succeeds");

        assert_eq!(
            fs::read(&destination).expect("read downloaded file"),
            *bytes
        );
        assert_eq!(
            get_count.load(Ordering::SeqCst),
            1,
            "a partial without a sidecar must restart from scratch"
        );

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn single_stream_resume_restarts_when_server_resumes_from_wrong_offset() {
        let bytes = Arc::new(sample_bytes(512));
        let bad_resume_count = Arc::new(AtomicUsize::new(0));
        let full_get_count = Arc::new(AtomicUsize::new(0));

        let server = {
            let bytes = Arc::clone(&bytes);
            let bad_resume_count = Arc::clone(&bad_resume_count);
            let full_get_count = Arc::clone(&full_get_count);
            TestServer::spawn(move |stream| {
                handle_wrong_offset_resume_request(
                    stream,
                    Arc::clone(&bytes),
                    Arc::clone(&bad_resume_count),
                    Arc::clone(&full_get_count),
                );
            })
        };

        let test_dir = scratch_dir("wrong-offset-resume");
        let destination = test_dir.join("model.bin");
        let target = DownloadTarget {
            label: "Model".to_string(),
            url: server.url("/model.bin"),
            expected_size: bytes.len() as u64,
            destination: destination.clone(),
            sha256: sha_hex(&bytes),
        };
        fs::write(tmp_path_for(&destination), &bytes[..256]).expect("place partial tmp");
        write_partial_download_metadata(
            &destination,
            &target,
            &ResponseMetadata {
                etag: Some("\"test-etag\"".to_string()),
                last_modified: None,
            },
        )
        .expect("write partial sidecar");

        download(vec![target], |_| {}, false)
            .await
            .expect("restart after bad 206 succeeds");

        assert_eq!(
            fs::read(&destination).expect("read downloaded file"),
            *bytes,
            "a wrong-offset 206 must never append duplicate bytes"
        );
        assert_eq!(bad_resume_count.load(Ordering::SeqCst), 1);
        assert_eq!(
            full_get_count.load(Ordering::SeqCst),
            1,
            "the retry must restart from scratch"
        );

        let _ = fs::remove_dir_all(test_dir);
    }

    fn handle_wrong_offset_resume_request(
        mut stream: TcpStream,
        bytes: Arc<Vec<u8>>,
        bad_resume_count: Arc<AtomicUsize>,
        full_get_count: Arc<AtomicUsize>,
    ) {
        let mut reader = BufReader::new(stream.try_clone().expect("clone test stream"));
        let mut request_line = String::new();
        if reader.read_line(&mut request_line).is_err() {
            return;
        }
        let mut has_range = false;
        loop {
            let mut line = String::new();
            if reader.read_line(&mut line).is_err() || line == "\r\n" || line.is_empty() {
                break;
            }
            if let Some((name, _)) = line.split_once(':')
                && name.eq_ignore_ascii_case("range")
            {
                has_range = true;
            }
        }

        if request_line.starts_with("HEAD ") {
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nAccept-Ranges: bytes\r\nETag: \"test-etag\"\r\nConnection: close\r\n\r\n",
                bytes.len()
            );
            let _ = stream.write_all(response.as_bytes());
            return;
        }

        if has_range {
            bad_resume_count.fetch_add(1, Ordering::SeqCst);
            let response = format!(
                "HTTP/1.1 206 Partial Content\r\nContent-Length: {len}\r\nContent-Range: bytes 0-{end}/{len}\r\nETag: \"test-etag\"\r\nConnection: close\r\n\r\n",
                len = bytes.len(),
                end = bytes.len() - 1
            );
            let _ = stream.write_all(response.as_bytes());
            let _ = stream.write_all(bytes.as_slice());
        } else {
            full_get_count.fetch_add(1, Ordering::SeqCst);
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                bytes.len()
            );
            let _ = stream.write_all(response.as_bytes());
            let _ = stream.write_all(bytes.as_slice());
        }
    }

    #[tokio::test]
    async fn cancelled_fetch_returns_the_cancelled_variant() {
        let test_dir = scratch_dir("cancel-download");
        let destination = test_dir.join("model.bin");

        let result = download(
            vec![DownloadTarget {
                label: "Model".to_string(),
                url: "http://127.0.0.1:1/model.bin".to_string(),
                expected_size: 1,
                destination: destination.clone(),
                sha256: "0".repeat(64),
            }],
            |_| {},
            true,
        )
        .await;

        assert!(matches!(result, Err(Error::Cancelled)));

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn cancelling_a_stalled_download_preserves_partial_for_retry() {
        let bytes = Arc::new(sample_bytes(512));
        let release = Arc::new(AtomicBool::new(false));
        let server = {
            let bytes = Arc::clone(&bytes);
            let release = Arc::clone(&release);
            TestServer::spawn(move |stream| {
                handle_stalled_test_request(stream, Arc::clone(&bytes), Arc::clone(&release));
            })
        };
        let test_dir = scratch_dir("cancel-stalled-download");
        let destination = test_dir.join("model.bin");
        let tmp = tmp_path_for(&destination);
        let target = DownloadTarget {
            label: "Model".to_string(),
            url: server.url("/model.bin"),
            expected_size: bytes.len() as u64,
            destination: destination.clone(),
            sha256: sha_hex(&bytes),
        };

        let cancellation = CancellationToken::new();
        let task = tokio::spawn({
            let token = cancellation.clone();
            let target = target.clone();
            async move {
                Downloader::new()?
                    .download(vec![target], |_| {}, token)
                    .await
            }
        });
        tokio::time::timeout(Duration::from_secs(5), async {
            while file_size(&tmp).unwrap_or(0) == 0 {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        cancellation.cancel();
        let result = tokio::time::timeout(Duration::from_secs(5), task).await;
        release.store(true, Ordering::SeqCst);

        assert!(matches!(result.unwrap().unwrap(), Err(Error::Cancelled)));
        assert!(file_size(&tmp).unwrap_or(0) > 0);
        assert!(!destination.exists());
        assert!(partial_metadata_path_for(&destination).is_file());
        download(vec![target], |_| {}, false).await.unwrap();
        assert_eq!(fs::read(&destination).unwrap(), *bytes);
        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn cached_download_adoption_removes_stale_partials() {
        let test_dir = scratch_dir("cached-adoption");
        let destination = test_dir.join("model.bin");
        fs::write(&destination, b"complete-model").expect("write model");
        fs::write(tmp_path_for(&destination), b"stale").expect("write tmp");
        fs::write(range_metadata_path_for(&destination), "{}").expect("write ranges sidecar");
        fs::write(partial_metadata_path_for(&destination), "{}").expect("write partial sidecar");

        let result = download(
            vec![DownloadTarget {
                label: "Model".to_string(),
                url: "http://127.0.0.1:1/model.bin".to_string(),
                expected_size: b"complete-model".len() as u64,
                destination: destination.clone(),
                sha256: sha_hex(b"complete-model"),
            }],
            |_| {},
            false,
        )
        .await;

        assert!(result.is_ok());
        assert!(destination.exists());
        assert!(!tmp_path_for(&destination).exists());
        assert!(!range_metadata_path_for(&destination).exists());
        assert!(!partial_metadata_path_for(&destination).exists());

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn sha_pinned_download_verifies_content() {
        let bytes = Arc::new(sample_bytes(2048));
        let get_count = Arc::new(AtomicUsize::new(0));
        let server = {
            let bytes = Arc::clone(&bytes);
            let get_count = Arc::clone(&get_count);
            TestServer::spawn(move |stream| {
                handle_no_range_test_request(stream, Arc::clone(&bytes), Arc::clone(&get_count));
            })
        };

        let test_dir = scratch_dir("sha-download");
        let destination = test_dir.join("model.bin");
        let mut expected = String::new();
        for byte in Sha256::digest(bytes.as_slice()) {
            expected.push_str(&format!("{byte:02x}"));
        }

        download(
            vec![DownloadTarget {
                label: "Model".to_string(),
                url: server.url("/model.bin"),
                expected_size: bytes.len() as u64,
                destination: destination.clone(),
                sha256: expected,
            }],
            |_| {},
            false,
        )
        .await
        .expect("sha-pinned download succeeds");
        assert_eq!(
            fs::read(&destination).expect("read downloaded file"),
            *bytes
        );

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn sha_mismatch_fails_immediately_without_installing() {
        let bytes = Arc::new(sample_bytes(2048));
        let get_count = Arc::new(AtomicUsize::new(0));
        let server = {
            let bytes = Arc::clone(&bytes);
            let get_count = Arc::clone(&get_count);
            TestServer::spawn(move |stream| {
                handle_no_range_test_request(stream, Arc::clone(&bytes), Arc::clone(&get_count));
            })
        };

        let test_dir = scratch_dir("sha-mismatch");
        let destination = test_dir.join("model.bin");

        let result = download(
            vec![DownloadTarget {
                label: "Model".to_string(),
                url: server.url("/model.bin"),
                expected_size: bytes.len() as u64,
                destination: destination.clone(),
                sha256: "0".repeat(64),
            }],
            |_| {},
            false,
        )
        .await;

        assert!(result.is_err());
        assert!(!destination.exists());
        assert_eq!(get_count.load(Ordering::SeqCst), 1);

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn ranged_sha_mismatch_fails_without_single_stream_fallback() {
        let bytes = Arc::new(sample_bytes(MIN_RANGE_DOWNLOAD_BYTES as usize + 123));
        let head_count = Arc::new(AtomicUsize::new(0));
        let range_get_count = Arc::new(AtomicUsize::new(0));
        let full_get_count = Arc::new(AtomicUsize::new(0));
        let server = {
            let bytes = Arc::clone(&bytes);
            let head_count = Arc::clone(&head_count);
            let range_get_count = Arc::clone(&range_get_count);
            let full_get_count = Arc::clone(&full_get_count);
            TestServer::spawn(move |stream| {
                handle_range_test_request(
                    stream,
                    Arc::clone(&bytes),
                    Arc::clone(&head_count),
                    Arc::clone(&range_get_count),
                    Arc::clone(&full_get_count),
                );
            })
        };

        let test_dir = scratch_dir("ranged-sha-mismatch");
        let destination = test_dir.join("model.bin");

        let result = download(
            vec![DownloadTarget {
                label: "Model".to_string(),
                url: server.url("/model.bin"),
                expected_size: bytes.len() as u64,
                destination: destination.clone(),
                sha256: "0".repeat(64),
            }],
            |_| {},
            false,
        )
        .await;

        assert!(result.is_err());
        assert!(!destination.exists());
        assert!(!tmp_path_for(&destination).exists());
        assert_eq!(
            range_get_count.load(Ordering::SeqCst),
            RANGE_DOWNLOAD_CONCURRENCY
        );
        assert_eq!(full_get_count.load(Ordering::SeqCst), 0);

        let _ = fs::remove_dir_all(test_dir);
    }

    #[tokio::test]
    async fn permanent_http_errors_stop_single_stream_retries() {
        for status in [401, 403, 404] {
            let requests = http_failure_requests(status, false).await;
            assert_eq!(requests.get(&None), Some(&1), "HTTP {status}");
        }
    }

    #[tokio::test]
    async fn permanent_http_errors_allow_one_full_stream_fallback() {
        for status in [401, 403, 404] {
            let requests = http_failure_requests(status, true).await;
            assert!(requests.keys().any(Option::is_some));
            assert_eq!(requests.get(&None), Some(&1), "HTTP {status}");
            assert!(
                requests.values().all(|count| *count == 1),
                "HTTP {status}: {requests:?}"
            );
        }
    }

    #[tokio::test]
    async fn other_http_errors_keep_single_stream_retries() {
        for status in [400, 416, 429, 500] {
            let requests = http_failure_requests(status, false).await;
            assert_eq!(requests.get(&None), Some(&MAX_ATTEMPTS), "HTTP {status}");
        }
    }

    #[tokio::test]
    async fn recoverable_http_failures_still_download() {
        for (ranged, status) in [
            (false, 429),
            (false, 500),
            (true, 200),
            (true, 403),
            (true, 416),
        ] {
            let bytes = Arc::new(sample_bytes(MIN_RANGE_DOWNLOAD_BYTES as usize));
            let full_gets = Arc::new(AtomicUsize::new(0));
            let server = {
                let bytes = Arc::clone(&bytes);
                let full_gets = Arc::clone(&full_gets);
                TestServer::spawn(move |mut stream| {
                    let Some(request) = read_test_request(&stream) else {
                        return;
                    };
                    if request.line.starts_with("HEAD ") {
                        let ranges = if ranged {
                            "Accept-Ranges: bytes\r\n"
                        } else {
                            ""
                        };
                        let response = format!(
                            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n{ranges}Connection: close\r\n\r\n",
                            bytes.len()
                        );
                        let _ = stream.write_all(response.as_bytes());
                        return;
                    }
                    if request.range.is_some()
                        || (!ranged && full_gets.fetch_add(1, Ordering::SeqCst) == 0)
                    {
                        let response = format!(
                            "HTTP/1.1 {status} Test\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        );
                        let _ = stream.write_all(response.as_bytes());
                        return;
                    }
                    if ranged {
                        full_gets.fetch_add(1, Ordering::SeqCst);
                    }
                    let response = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        bytes.len()
                    );
                    let _ = stream.write_all(response.as_bytes());
                    let _ = stream.write_all(bytes.as_slice());
                })
            };
            let test_dir = scratch_dir(&format!("recoverable-{status}-{ranged}"));
            let destination = test_dir.join("model.bin");
            download(
                vec![DownloadTarget {
                    label: "Model".to_string(),
                    url: server.url("/model.bin"),
                    expected_size: bytes.len() as u64,
                    sha256: sha_hex(&bytes),
                    destination: destination.clone(),
                }],
                |_| {},
                false,
            )
            .await
            .expect("recoverable download");
            assert_eq!(fs::read(&destination).unwrap(), *bytes);
            assert_eq!(full_gets.load(Ordering::SeqCst), if ranged { 1 } else { 2 });
            let _ = fs::remove_dir_all(test_dir);
        }
    }

    #[tokio::test]
    async fn batch_http_errors_prefer_non_retryable_failure() {
        use crate::{Asset, AssetFile, AssetStore};

        let server = TestServer::spawn(|mut stream| {
            let Some(request) = read_test_request(&stream) else {
                return;
            };
            let (status, size) = if request.line.starts_with("HEAD ") {
                (200, 1)
            } else {
                let path = request.line.split_whitespace().nth(1).unwrap();
                (path[1..].parse::<u16>().unwrap(), 0)
            };
            let response = format!(
                "HTTP/1.1 {status} Test\r\nContent-Length: {size}\r\nConnection: close\r\n\r\n"
            );
            let _ = stream.write_all(response.as_bytes());
        });

        for (statuses, expected) in [([500, 403], 403), ([403, 500], 403), ([500, 502], 500)] {
            let assets = statuses.map(|status| {
                Asset::file(
                    vec![status.to_string()],
                    AssetFile {
                        name: "model".to_string(),
                        url: server.url(&format!("/{status}")),
                        size: 1,
                        sha256: "0".repeat(64),
                    },
                )
                .unwrap()
            });
            let root = scratch_dir("batch-retryability");
            let error = AssetStore::new(&root)
                .download(&assets, |_| {}, CancellationToken::new())
                .await
                .unwrap_err();
            assert!(
                matches!(
                    &error,
                    Error::Target { source, .. }
                        if matches!(**source, Error::Http(status) if status == expected)
                ),
                "{statuses:?}: {error}"
            );
            let _ = fs::remove_dir_all(root);
        }
    }

    async fn http_failure_requests(
        status: u16,
        ranged: bool,
    ) -> std::collections::HashMap<Option<String>, usize> {
        let requests = Arc::new(Mutex::new(std::collections::HashMap::new()));
        let server = {
            let requests = Arc::clone(&requests);
            TestServer::spawn(move |mut stream| {
                let Some(request) = read_test_request(&stream) else {
                    return;
                };
                let response = if request.line.starts_with("HEAD ") {
                    let ranges = if ranged {
                        "Accept-Ranges: bytes\r\n"
                    } else {
                        ""
                    };
                    format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {MIN_RANGE_DOWNLOAD_BYTES}\r\n{ranges}Connection: close\r\n\r\n"
                    )
                } else {
                    *requests.lock().unwrap().entry(request.range).or_insert(0) += 1;
                    format!(
                        "HTTP/1.1 {status} Failure\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    )
                };
                let _ = stream.write_all(response.as_bytes());
            })
        };
        let test_dir = scratch_dir(&format!("http-{status}-{ranged}"));
        let destination = test_dir.join("model.bin");
        let error = download(
            vec![DownloadTarget {
                label: "Model".to_string(),
                url: server.url("/model.bin"),
                expected_size: MIN_RANGE_DOWNLOAD_BYTES,
                destination: destination.clone(),
                sha256: "0".repeat(64),
            }],
            |_| {},
            false,
        )
        .await
        .expect_err("HTTP failure");
        let Error::Target { source, .. } = error else {
            panic!("missing download context")
        };
        let error = match *source {
            Error::Fallback { single, .. } => *single,
            error => error,
        };
        assert!(matches!(error, Error::Http(actual) if actual == status));
        assert!(!destination.exists());
        let _ = fs::remove_dir_all(test_dir);
        requests.lock().unwrap().clone()
    }

    #[tokio::test]
    async fn sha_pinned_target_adopts_cached_file_regardless_of_url() {
        let test_dir = scratch_dir("sha-cached");
        let destination = test_dir.join("model.bin");
        fs::write(&destination, b"model-bytes").expect("write cached file");
        let sha = sha256_file(&destination).expect("hash cached file");
        let old_target = DownloadTarget {
            label: "Model".to_string(),
            url: "http://cache.example.org/old-location".to_string(),
            expected_size: b"model-bytes".len() as u64,
            destination: destination.clone(),
            sha256: sha.clone(),
        };

        download(
            vec![DownloadTarget {
                url: "http://127.0.0.1:9/new-location".to_string(),
                ..old_target.clone()
            }],
            |_| {},
            false,
        )
        .await
        .expect("cached file adopted by checksum despite changed URL");

        fs::write(&destination, b"corrupted").expect("corrupt cached file");
        let result = download(
            vec![DownloadTarget {
                url: "http://127.0.0.1:9/new-location".to_string(),
                ..old_target
            }],
            |_| {},
            false,
        )
        .await;
        assert!(result.is_err());

        let _ = fs::remove_dir_all(test_dir);
    }

    fn sample_bytes(len: usize) -> Vec<u8> {
        (0..len).map(|index| (index % 251) as u8).collect()
    }

    fn sha_hex(bytes: &[u8]) -> String {
        let mut hex = String::with_capacity(64);
        for byte in Sha256::digest(bytes) {
            hex.push_str(&format!("{byte:02x}"));
        }
        hex
    }

    fn scratch_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("ensu-{name}-test-{}", now_ms()));
        fs::create_dir_all(&dir).expect("create test dir");
        dir
    }

    struct TestServer {
        address: std::net::SocketAddr,
        running: Arc<AtomicBool>,
        handle: Option<thread::JoinHandle<()>>,
    }

    impl TestServer {
        fn spawn(handler: impl Fn(TcpStream) + Send + Sync + 'static) -> Self {
            let listener = TcpListener::bind("127.0.0.1:0").expect("bind test server");
            listener
                .set_nonblocking(true)
                .expect("configure test server");
            let address = listener.local_addr().expect("test server address");
            let running = Arc::new(AtomicBool::new(true));
            let handler: Arc<dyn Fn(TcpStream) + Send + Sync> = Arc::new(handler);
            let handle = {
                let running = Arc::clone(&running);
                thread::spawn(move || {
                    while running.load(Ordering::SeqCst) {
                        match listener.accept() {
                            Ok((stream, _)) => {
                                stream.set_nonblocking(false).ok();
                                let handler = Arc::clone(&handler);
                                thread::spawn(move || handler(stream));
                            }
                            Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                                thread::sleep(Duration::from_millis(5));
                            }
                            Err(_) => break,
                        }
                    }
                })
            };
            Self {
                address,
                running,
                handle: Some(handle),
            }
        }

        fn url(&self, path: &str) -> String {
            format!("http://{}{}", self.address, path)
        }
    }

    impl Drop for TestServer {
        fn drop(&mut self) {
            self.running.store(false, Ordering::SeqCst);
            let _ = TcpStream::connect(self.address);
            if let Some(handle) = self.handle.take() {
                let _ = handle.join();
            }
        }
    }

    fn handle_no_range_test_request(
        mut stream: TcpStream,
        bytes: Arc<Vec<u8>>,
        get_count: Arc<AtomicUsize>,
    ) {
        let Some(request) = read_test_request(&stream) else {
            return;
        };

        let response = format!(
            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            bytes.len()
        );
        let _ = stream.write_all(response.as_bytes());
        if request.line.starts_with("HEAD ") {
            return;
        }
        get_count.fetch_add(1, Ordering::SeqCst);
        let _ = stream.write_all(bytes.as_slice());
    }

    fn handle_headerless_test_request(
        mut stream: TcpStream,
        bytes: Arc<Vec<u8>>,
        get_count: Arc<AtomicUsize>,
    ) {
        let Some(request) = read_test_request(&stream) else {
            return;
        };
        let _ = stream.write_all(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n");
        if request.line.starts_with("HEAD ") {
            return;
        }
        get_count.fetch_add(1, Ordering::SeqCst);
        let _ = stream.write_all(bytes.as_slice());
    }

    fn handle_stalled_test_request(
        mut stream: TcpStream,
        bytes: Arc<Vec<u8>>,
        release: Arc<AtomicBool>,
    ) {
        let Some(request) = read_test_request(&stream) else {
            return;
        };
        let response = format!(
            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nETag: \"test-etag\"\r\nConnection: close\r\n\r\n",
            bytes.len()
        );
        let _ = stream.write_all(response.as_bytes());
        if request.line.starts_with("HEAD ") {
            return;
        }
        let midpoint = bytes.len() / 2;
        let _ = stream.write_all(&bytes[..midpoint]);
        let _ = stream.flush();
        while !release.load(Ordering::SeqCst) {
            thread::sleep(Duration::from_millis(1));
        }
        let _ = stream.write_all(&bytes[midpoint..]);
    }

    fn handle_range_test_request(
        mut stream: TcpStream,
        bytes: Arc<Vec<u8>>,
        head_count: Arc<AtomicUsize>,
        range_get_count: Arc<AtomicUsize>,
        full_get_count: Arc<AtomicUsize>,
    ) {
        let Some(request) = read_test_request(&stream) else {
            return;
        };

        if request.line.starts_with("HEAD ") {
            head_count.fetch_add(1, Ordering::SeqCst);
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nAccept-Ranges: bytes\r\nETag: \"test-etag\"\r\nConnection: close\r\n\r\n",
                bytes.len()
            );
            let _ = stream.write_all(response.as_bytes());
            return;
        }

        let resume_allowed = request
            .if_range
            .as_deref()
            .is_none_or(|value| value == "\"test-etag\"");
        if let Some(range_header) = request.range.filter(|_| resume_allowed) {
            let Some((start, end)) = parse_test_range_header(&range_header, bytes.len() as u64)
            else {
                let _ = stream
                    .write_all(b"HTTP/1.1 416 Range Not Satisfiable\r\nConnection: close\r\n\r\n");
                return;
            };
            range_get_count.fetch_add(1, Ordering::SeqCst);
            let body = &bytes[start as usize..=end as usize];
            let response = format!(
                "HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\nContent-Range: bytes {}-{}/{}\r\nAccept-Ranges: bytes\r\nETag: \"test-etag\"\r\nConnection: close\r\n\r\n",
                body.len(),
                start,
                end,
                bytes.len()
            );
            let _ = stream.write_all(response.as_bytes());
            let _ = stream.write_all(body);
        } else {
            full_get_count.fetch_add(1, Ordering::SeqCst);
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nAccept-Ranges: bytes\r\nETag: \"test-etag\"\r\nConnection: close\r\n\r\n",
                bytes.len()
            );
            let _ = stream.write_all(response.as_bytes());
            let _ = stream.write_all(bytes.as_slice());
        }
    }

    struct TestRequest {
        line: String,
        range: Option<String>,
        if_range: Option<String>,
    }

    fn read_test_request(stream: &TcpStream) -> Option<TestRequest> {
        let mut reader = BufReader::new(stream.try_clone().ok()?);
        let mut request = TestRequest {
            line: String::new(),
            range: None,
            if_range: None,
        };
        reader.read_line(&mut request.line).ok()?;
        loop {
            let mut line = String::new();
            if reader.read_line(&mut line).ok()? == 0 || line == "\r\n" {
                break;
            }
            if let Some((name, value)) = line.split_once(':') {
                if name.eq_ignore_ascii_case("range") {
                    request.range = Some(value.trim().to_string());
                } else if name.eq_ignore_ascii_case("if-range") {
                    request.if_range = Some(value.trim().to_string());
                }
            }
        }
        Some(request)
    }

    fn parse_test_range_header(value: &str, total: u64) -> Option<(u64, u64)> {
        let value = value.strip_prefix("bytes=")?;
        let (start, end) = value.split_once('-')?;
        let start = start.parse().ok()?;
        let end = if end.is_empty() {
            total.checked_sub(1)?
        } else {
            end.parse().ok()?
        };
        if start > end || end >= total {
            return None;
        }
        Some((start, end))
    }
}
