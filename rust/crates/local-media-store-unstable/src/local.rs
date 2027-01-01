use std::collections::{BTreeSet, HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::sync::Mutex;

use rusqlite::{Connection, ErrorCode, OptionalExtension, Statement, Transaction, params};

use crate::schema::init_or_validate;
use crate::{
    AndroidIdentity, AndroidLiveIdentity, AssetAvailability, AssetLocator, BatchApplyReport,
    CaptureTimeSource, ChangedAlbum, ChangedScope, ChangedSource, ChangesBatch, DeviceAlbumSummary,
    DisplayTimeSource, Error, IosAlbumEvent, IosIncrementalBatch, LazyMetadataUpdate,
    LocalStoreIdentity, MediaType, PlaybackStyle, Result, ScanCompleteReport,
    ScanCompletionOutcome, ScanKind, ScanTicket, ScannedAlbum, ScannedAsset, ScopeState,
    SourceKind, TimelineCursor, UnseenPolicy, VisibleAsset, VisiblePage,
};

pub struct LocalGalleryStore {
    conn: Mutex<Connection>,
    identity: LocalStoreIdentity,
}

impl LocalGalleryStore {
    pub fn from_connection(mut conn: Connection) -> Result<Self> {
        let identity = init_or_validate(&mut conn)?;
        Ok(Self {
            conn: Mutex::new(conn),
            identity,
        })
    }

    pub fn open(path: impl AsRef<Path>) -> Result<Self> {
        let path = path.as_ref();
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)?;
        }
        let conn = Connection::open(path)?;
        Self::from_connection(conn)
    }

    pub fn open_or_reset(path: impl AsRef<Path>) -> Result<Self> {
        let path = path.as_ref();
        match Self::open(path) {
            Ok(store) => Ok(store),
            Err(Error::SchemaResetRequired { .. }) => {
                remove_sqlite_files(path)?;
                Self::open(path)
            }
            Err(Error::Sqlite(err)) if is_resettable_sqlite_error(&err) => {
                remove_sqlite_files(path)?;
                Self::open(path)
            }
            Err(other) => Err(other),
        }
    }

    pub fn identity(&self) -> LocalStoreIdentity {
        self.identity.clone()
    }

    pub fn scope_state(&self, scope_key: &str) -> Result<Option<ScopeState>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT scope_key, source_kind, library_epoch, visibility_epoch, \
                    media_store_version, checkpoint_blob, active_scan_id, last_full_reconcile_at \
             FROM local_library_state WHERE scope_key = ?1",
            params![scope_key],
            map_scope_state,
        )
        .optional()
        .map_err(Into::into)
    }

    pub fn list_scopes(&self) -> Result<Vec<ScopeState>> {
        let conn = self.lock()?;
        let mut stmt = conn.prepare(
            "SELECT scope_key, source_kind, library_epoch, visibility_epoch, \
                    media_store_version, checkpoint_blob, active_scan_id, last_full_reconcile_at \
             FROM local_library_state \
             ORDER BY scope_key ASC",
        )?;
        let rows = stmt.query_map([], map_scope_state)?;
        rows.collect::<std::result::Result<Vec<_>, _>>()
            .map_err(Into::into)
    }

    pub fn notify_permission_narrowed(
        &self,
        scope_key: &str,
        source_kind: SourceKind,
        now_us: i64,
    ) -> Result<i64> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        ensure_scope_row(&tx, scope_key, source_kind, now_us)?;
        let mut seq = SeqAlloc::load(&tx)?;
        let new_epoch = quarantine_scope(&tx, &mut seq, scope_key, now_us)?;
        seq.flush(&tx)?;
        tx.commit()?;
        Ok(new_epoch)
    }

    pub fn begin_scan(
        &self,
        scope_key: &str,
        source_kind: SourceKind,
        scan_id: &str,
        kind: ScanKind,
        media_store_version: Option<&str>,
        now_us: i64,
    ) -> Result<ScanTicket> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        ensure_scope_row(&tx, scope_key, source_kind, now_us)?;
        let (stored_version, has_checkpoint): (Option<String>, bool) = tx.query_row(
            "SELECT media_store_version, checkpoint_blob IS NOT NULL \
             FROM local_library_state WHERE scope_key = ?1",
            [scope_key],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        let android = source_kind == SourceKind::MediaStore;
        let media_store_version_changed = android
            && matches!((stored_version.as_deref(), media_store_version),
                (Some(previous), Some(current)) if previous != current);
        if kind == ScanKind::IdentitySweep && !android {
            return Err(Error::InvalidArgument(
                "only MediaStore supports identity sweeps",
            ));
        }
        if kind != ScanKind::Full && (!has_checkpoint || media_store_version_changed) {
            return Err(Error::StaleScan {
                scope_key: scope_key.to_owned(),
            });
        }
        if android != media_store_version.is_some() {
            return Err(Error::InvalidArgument(
                "only MediaStore scans require a version",
            ));
        }
        if android {
            tx.execute(
                "UPDATE local_sources SET pending_sweep_seq = NULL WHERE pending_sweep_seq = \
                 (SELECT scan_seq FROM local_library_state WHERE scope_key = ?1)",
                [scope_key],
            )?;
        }
        if media_store_version_changed {
            let mut seq = SeqAlloc::load(&tx)?;
            quarantine_scope(&tx, &mut seq, scope_key, now_us)?;
            retire_android_sources(&tx, &mut seq, scope_key)?;
            seq.flush(&tx)?;
        }
        let scan_seq: i64 = tx.query_row(
            "UPDATE local_library_meta SET scan_seq = scan_seq + 1 WHERE singleton = 1 \
             RETURNING scan_seq",
            [],
            |row| row.get(0),
        )?;
        let (library_epoch, visibility_epoch) = tx.query_row(
            "UPDATE local_library_state \
             SET active_scan_id = ?2, scan_seq = ?3, active_scan_kind = ?4, updated_at = ?5, \
                 library_epoch = library_epoch + ?6, \
                 media_store_version = ?7 \
             WHERE scope_key = ?1 RETURNING library_epoch, visibility_epoch",
            params![
                scope_key,
                scan_id,
                scan_seq,
                kind.as_str(),
                now_us,
                media_store_version_changed,
                media_store_version
            ],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        tx.commit()?;
        Ok(ScanTicket {
            scope_key: scope_key.to_owned(),
            source_kind,
            scan_id: scan_id.to_owned(),
            scan_seq,
            kind,
            library_epoch,
            visibility_epoch,
            media_store_version_changed,
        })
    }

    pub fn apply_asset_batch(
        &self,
        ticket: &ScanTicket,
        assets: &[ScannedAsset],
    ) -> Result<BatchApplyReport> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        let scan_started_at_us = verify_active_ticket(&tx, ticket)?;
        if ticket.kind == ScanKind::IdentitySweep {
            return Err(Error::InvalidArgument(
                "identity sweeps cannot upsert assets",
            ));
        }
        let mut seq = SeqAlloc::load(&tx)?;

        let mut report = BatchApplyReport {
            upserted: 0,
            revived: 0,
            deleted: 0,
            marked_unavailable: 0,
        };
        let incremental_android =
            ticket.source_kind == SourceKind::MediaStore && ticket.kind == ScanKind::Incremental;
        let mut reordered_sources = Vec::new();

        for asset in assets {
            let outcome = upsert_asset(&tx, &mut seq, ticket, scan_started_at_us, asset)?;
            report.upserted += 1;
            if outcome.revived {
                report.revived += 1;
            }
            if outcome.display_time_changed {
                reordered_sources.push(outcome.source_id);
            }
            if incremental_android {
                update_android_album_for_source_tx(
                    &tx,
                    &mut seq,
                    ticket,
                    outcome.source_id,
                    asset,
                )?;
            }
        }
        bump_live_albums_for_sources_tx(&tx, &mut seq, &reordered_sources)?;
        seq.flush(&tx)?;
        tx.commit()?;
        Ok(report)
    }

    pub fn apply_ios_album_event(&self, ticket: &ScanTicket, event: &IosAlbumEvent) -> Result<()> {
        if ticket.source_kind != SourceKind::PhotoKit {
            return Err(Error::InvalidLocator(
                "iOS album event requires PhotoKit scan ticket",
            ));
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        verify_active_ticket(&tx, ticket)?;
        let mut seq = SeqAlloc::load(&tx)?;
        apply_ios_album_event_tx(
            &tx,
            &mut seq,
            ticket,
            event,
            ticket.kind == ScanKind::Incremental,
        )?;
        seq.flush(&tx)?;
        tx.commit()?;
        Ok(())
    }

    pub fn apply_ios_incremental_batch(
        &self,
        ticket: &ScanTicket,
        batch: &IosIncrementalBatch,
    ) -> Result<BatchApplyReport> {
        if ticket.source_kind != SourceKind::PhotoKit {
            return Err(Error::InvalidLocator(
                "iOS incremental batch requires PhotoKit scan ticket",
            ));
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        let scan_started_at_us = verify_active_ticket(&tx, ticket)?;
        if ticket.kind != ScanKind::Incremental {
            return Err(Error::InvalidArgument(
                "iOS incremental batch requires an incremental scan",
            ));
        }
        let mut seq = SeqAlloc::load(&tx)?;

        let mut report = BatchApplyReport {
            upserted: 0,
            revived: 0,
            deleted: 0,
            marked_unavailable: 0,
        };
        let mut reordered_sources = Vec::new();

        for asset in &batch.upserted_assets {
            let outcome = upsert_asset(&tx, &mut seq, ticket, scan_started_at_us, asset)?;
            report.upserted += 1;
            if outcome.revived {
                report.revived += 1;
            }
            if outcome.display_time_changed {
                reordered_sources.push(outcome.source_id);
            }
        }

        for deleted_id in &batch.deleted_asset_ids {
            let target_id: Option<i64> = tx
                .query_row(
                    "SELECT source_id FROM local_sources \
                     WHERE scope_key = ?1 AND library_epoch = ?2 AND photokit_local_id = ?3 \
                       AND availability != ?4",
                    params![
                        ticket.scope_key,
                        ticket.library_epoch,
                        deleted_id,
                        AssetAvailability::DeletedOrHidden.to_i64(),
                    ],
                    |row| row.get(0),
                )
                .optional()?;
            if let Some(source_id) = target_id {
                let change_seq = seq.next();
                tx.execute(
                    "UPDATE local_sources SET availability = ?2, change_seq = ?3 \
                     WHERE source_id = ?1",
                    params![
                        source_id,
                        AssetAvailability::DeletedOrHidden.to_i64(),
                        change_seq,
                    ],
                )?;
                report.deleted += 1;
            }
        }

        for unavail_id in &batch.unavailable_asset_ids {
            let target_id: Option<i64> = tx
                .query_row(
                    "SELECT source_id FROM local_sources \
                     WHERE scope_key = ?1 AND library_epoch = ?2 AND photokit_local_id = ?3 \
                       AND availability != ?4",
                    params![
                        ticket.scope_key,
                        ticket.library_epoch,
                        unavail_id,
                        AssetAvailability::LimitedUnseen.to_i64(),
                    ],
                    |row| row.get(0),
                )
                .optional()?;
            if let Some(source_id) = target_id {
                let change_seq = seq.next();
                tx.execute(
                    "UPDATE local_sources SET availability = ?2, change_seq = ?3 \
                     WHERE source_id = ?1",
                    params![
                        source_id,
                        AssetAvailability::LimitedUnseen.to_i64(),
                        change_seq,
                    ],
                )?;
                report.marked_unavailable += 1;
            }
        }

        for event in &batch.album_events {
            apply_ios_album_event_tx(&tx, &mut seq, ticket, event, true)?;
        }

        for album_key in &batch.deleted_album_keys {
            let is_live: bool = tx
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM device_albums WHERE album_key = ?1 AND is_deleted = 0)",
                    params![album_key],
                    |row| row.get(0),
                )?;
            if is_live {
                let change_seq = seq.next();
                tx.execute(
                    "UPDATE device_albums SET is_deleted = 1, change_seq = ?2 WHERE album_key = ?1",
                    params![album_key, change_seq],
                )?;
            }
            tx.execute(
                "DELETE FROM device_album_memberships WHERE album_key = ?1",
                params![album_key],
            )?;
        }

        bump_live_albums_for_sources_tx(&tx, &mut seq, &reordered_sources)?;

        seq.flush(&tx)?;
        tx.commit()?;
        Ok(report)
    }

    pub fn apply_android_identity_sweep_page(
        &self,
        ticket: &ScanTicket,
        min_id_exclusive: i64,
        max_id_inclusive: Option<i64>,
        live_identities: &[AndroidLiveIdentity],
    ) -> Result<u64> {
        if ticket.source_kind != SourceKind::MediaStore {
            return Err(Error::InvalidLocator(
                "Android identity sweep requires MediaStore scan ticket",
            ));
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        verify_active_ticket(&tx, ticket)?;
        if ticket.kind != ScanKind::IdentitySweep {
            return Err(Error::InvalidArgument("expected an identity sweep ticket"));
        }
        let live: HashSet<_> = live_identities
            .iter()
            .map(|id| (id.media_store_id, id.generation_added))
            .collect();
        let mut staged = 0_u64;
        {
            let mut candidates = tx.prepare(
                "SELECT source_id, media_store_id, generation_added FROM local_sources \
                 WHERE scope_key = ?1 AND library_epoch = ?2 AND verified_visibility_epoch = ?3 \
                   AND media_store_id > ?4 AND media_store_id <= ?5 \
                   AND availability IN (?6, ?7, ?8)",
            )?;
            let mut stage = tx.prepare(
                "UPDATE local_sources SET pending_sweep_seq = ?2 \
                 WHERE source_id = ?1 AND pending_sweep_seq IS NOT ?2",
            )?;
            let mut rows = candidates.query(params![
                ticket.scope_key,
                ticket.library_epoch,
                ticket.visibility_epoch,
                min_id_exclusive,
                max_id_inclusive.unwrap_or(i64::MAX),
                AssetAvailability::Available.to_i64(),
                AssetAvailability::TrashedOnDevice.to_i64(),
                AssetAvailability::PendingOnDevice.to_i64(),
            ])?;
            while let Some(row) = rows.next()? {
                if !live.contains(&(row.get(1)?, row.get(2)?)) {
                    staged +=
                        stage.execute(params![row.get::<_, i64>(0)?, ticket.scan_seq])? as u64;
                }
            }
        }
        tx.commit()?;
        Ok(staged)
    }

    pub fn complete_scan(
        &self,
        ticket: &ScanTicket,
        outcome: &ScanCompletionOutcome,
    ) -> Result<ScanCompleteReport> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        verify_active_ticket(&tx, ticket)?;
        let mut seq = SeqAlloc::load(&tx)?;

        let report = match outcome {
            ScanCompletionOutcome::FullCompleted {
                checkpoint_blob,
                unseen_policy,
                media_store_version,
                android_albums,
                completed_at_us,
            } => {
                if ticket.kind != ScanKind::Full {
                    return Err(Error::InvalidArgument(
                        "full completion requires a full scan",
                    ));
                }
                let target_avail = match unseen_policy {
                    UnseenPolicy::MarkDeletedOrHidden => AssetAvailability::DeletedOrHidden,
                    UnseenPolicy::MarkAccessLost => AssetAvailability::LimitedUnseen,
                };
                let unseen_ids: Vec<i64> = {
                    let mut stmt = tx.prepare(
                        "SELECT source_id FROM local_sources \
                         WHERE scope_key = ?1 AND library_epoch = ?2 \
                           AND last_seen_scan_seq != ?3 \
                           AND availability NOT IN (?4, ?5)",
                    )?;
                    let rows = stmt.query_map(
                        params![
                            ticket.scope_key,
                            ticket.library_epoch,
                            ticket.scan_seq,
                            target_avail.to_i64(),
                            AssetAvailability::DeletedOrHidden.to_i64(),
                        ],
                        |row| row.get(0),
                    )?;
                    rows.collect::<std::result::Result<Vec<_>, _>>()?
                };
                let unseen_marked = unseen_ids.len() as u64;
                for source_id in unseen_ids {
                    let change_seq = seq.next();
                    tx.execute(
                        "UPDATE local_sources SET availability = ?2, change_seq = ?3 \
                         WHERE source_id = ?1",
                        params![source_id, target_avail.to_i64(), change_seq],
                    )?;
                }

                if ticket.source_kind == SourceKind::MediaStore {
                    rebuild_android_albums_tx(&tx, &mut seq, ticket, android_albums)?;
                }
                finalize_albums_full_tx(&tx, &mut seq, ticket)?;

                publish_checkpoint(
                    &tx,
                    &mut seq,
                    ticket,
                    checkpoint_blob,
                    media_store_version.as_deref(),
                    *completed_at_us,
                )?;
                ScanCompleteReport {
                    unseen_marked,
                    visibility_epoch: ticket.visibility_epoch,
                    evict_previews: ticket.media_store_version_changed,
                    checkpoint_advanced: true,
                }
            }
            ScanCompletionOutcome::IncrementalApplied {
                checkpoint_blob,
                media_store_version,
                completed_at_us,
            } => {
                if ticket.kind == ScanKind::Full {
                    return Err(Error::InvalidArgument("full scan requires full completion"));
                }
                let (unseen_marked, swept_albums) = if ticket.kind == ScanKind::IdentitySweep {
                    commit_android_sweep(&tx, &mut seq, ticket)?
                } else {
                    (0, BTreeSet::new())
                };
                if ticket.source_kind == SourceKind::MediaStore {
                    finalize_android_albums_incremental_tx(&tx, &mut seq, ticket)?;
                    for album_key in swept_albums {
                        bump_live_album_change_seq_tx(&tx, &mut seq, &album_key)?;
                    }
                }
                publish_checkpoint(
                    &tx,
                    &mut seq,
                    ticket,
                    checkpoint_blob,
                    media_store_version.as_deref(),
                    *completed_at_us,
                )?;
                ScanCompleteReport {
                    unseen_marked,
                    visibility_epoch: ticket.visibility_epoch,
                    evict_previews: false,
                    checkpoint_advanced: true,
                }
            }
            ScanCompletionOutcome::InvalidatedTransient {
                volume_offline: false,
                completed_at_us,
            } => {
                tx.execute(
                    "UPDATE local_library_state \
                     SET active_scan_id = NULL, active_scan_kind = NULL, updated_at = ?2 \
                     WHERE scope_key = ?1",
                    params![ticket.scope_key, completed_at_us],
                )?;
                ScanCompleteReport {
                    unseen_marked: 0,
                    visibility_epoch: ticket.visibility_epoch,
                    evict_previews: false,
                    checkpoint_advanced: false,
                }
            }
            ScanCompletionOutcome::AccessLost { completed_at_us }
            | ScanCompletionOutcome::InvalidatedPermissionOrVisibility { completed_at_us }
            | ScanCompletionOutcome::InvalidatedTransient {
                volume_offline: true,
                completed_at_us,
            } => {
                let visibility_epoch =
                    quarantine_scope(&tx, &mut seq, &ticket.scope_key, *completed_at_us)?;
                let unseen_marked = match outcome {
                    ScanCompletionOutcome::AccessLost { .. } => {
                        mark_unavailable(&tx, &mut seq, ticket, AssetAvailability::LimitedUnseen)?
                    }
                    ScanCompletionOutcome::InvalidatedTransient { .. } => {
                        mark_unavailable(&tx, &mut seq, ticket, AssetAvailability::VolumeOffline)?
                    }
                    _ => 0,
                };
                ScanCompleteReport {
                    unseen_marked,
                    visibility_epoch,
                    evict_previews: true,
                    checkpoint_advanced: false,
                }
            }
        };

        seq.flush(&tx)?;
        tx.commit()?;
        Ok(report)
    }

    pub fn query_visible_page(
        &self,
        scope_key: Option<&str>,
        cursor: Option<TimelineCursor>,
        limit: u32,
    ) -> Result<VisiblePage> {
        let conn = self.lock()?;
        let fetch_limit = i64::from(limit.max(1)) + 1;
        let items = match (scope_key, cursor) {
            (Some(scope), Some(cur)) => {
                let sql = format!(
                    "SELECT {VISIBLE_ASSET_COLUMNS} \
                     FROM visible_sources ls \
                     WHERE ls.scope_key = ?1 \
                       AND (ls.display_time_us, ls.source_id) < (?2, ?3) \
                     ORDER BY ls.display_time_us DESC, ls.source_id DESC \
                     LIMIT ?4"
                );
                let mut stmt = conn.prepare(&sql)?;
                let rows = stmt.query_map(
                    params![scope, cur.display_time_us, cur.source_id, fetch_limit],
                    map_visible_asset,
                )?;
                rows.collect::<std::result::Result<Vec<_>, _>>()?
            }
            (Some(scope), None) => {
                let sql = format!(
                    "SELECT {VISIBLE_ASSET_COLUMNS} \
                     FROM visible_sources ls \
                     WHERE ls.scope_key = ?1 \
                     ORDER BY ls.display_time_us DESC, ls.source_id DESC \
                     LIMIT ?2"
                );
                let mut stmt = conn.prepare(&sql)?;
                let rows = stmt.query_map(params![scope, fetch_limit], map_visible_asset)?;
                rows.collect::<std::result::Result<Vec<_>, _>>()?
            }
            (None, Some(cur)) => {
                let sql = format!(
                    "SELECT {VISIBLE_ASSET_COLUMNS} \
                     FROM visible_sources ls \
                     WHERE (ls.display_time_us, ls.source_id) < (?1, ?2) \
                     ORDER BY ls.display_time_us DESC, ls.source_id DESC \
                     LIMIT ?3"
                );
                let mut stmt = conn.prepare(&sql)?;
                let rows = stmt.query_map(
                    params![cur.display_time_us, cur.source_id, fetch_limit],
                    map_visible_asset,
                )?;
                rows.collect::<std::result::Result<Vec<_>, _>>()?
            }
            (None, None) => {
                let sql = format!(
                    "SELECT {VISIBLE_ASSET_COLUMNS} \
                     FROM visible_sources ls \
                     ORDER BY ls.display_time_us DESC, ls.source_id DESC \
                     LIMIT ?1"
                );
                let mut stmt = conn.prepare(&sql)?;
                let rows = stmt.query_map(params![fetch_limit], map_visible_asset)?;
                rows.collect::<std::result::Result<Vec<_>, _>>()?
            }
        };

        let page_len = limit.max(1) as usize;
        let has_more = items.len() > page_len;
        let mut page_items = items;
        if has_more {
            page_items.truncate(page_len);
        }
        let next_cursor = if has_more {
            page_items.last().map(|item| TimelineCursor {
                display_time_us: item.display_time_us,
                source_id: item.source_id,
            })
        } else {
            None
        };
        Ok(VisiblePage {
            items: page_items,
            next_cursor,
        })
    }

    pub fn check_asset_visible(
        &self,
        source_id: i64,
        expected_visibility_epoch: i64,
    ) -> Result<bool> {
        let conn = self.lock()?;
        let visible: bool = conn.query_row(
            "SELECT EXISTS( \
                SELECT 1 FROM visible_sources ls \
                WHERE ls.source_id = ?1 \
                  AND ls.verified_visibility_epoch = ?2 \
            )",
            params![source_id, expected_visibility_epoch],
            |row| row.get(0),
        )?;
        Ok(visible)
    }

    pub fn list_albums(&self, scope_key: Option<&str>) -> Result<Vec<DeviceAlbumSummary>> {
        let conn = self.lock()?;
        let map_row = |row: &rusqlite::Row<'_>| {
            let kind_str: String = row.get(2)?;
            let count: i64 = row.get(6)?;
            Ok(DeviceAlbumSummary {
                album_key: row.get(0)?,
                scope_key: row.get(1)?,
                source_kind: SourceKind::parse(&kind_str)?,
                title: row.get(3)?,
                album_kind: row.get(4)?,
                relative_path: row.get(5)?,
                visible_count: count.max(0) as u64,
                cover_source_id: row.get(7)?,
            })
        };

        let cte_all = "WITH ranked AS ( \
                           SELECT dam.album_key, ls.source_id, \
                                  ROW_NUMBER() OVER ( \
                                      PARTITION BY dam.album_key \
                                      ORDER BY ls.display_time_us DESC, ls.source_id DESC \
                                  ) AS rn \
                           FROM device_album_memberships dam \
                           JOIN visible_sources ls ON ls.source_id = dam.source_id \
                       ), agg AS ( \
                           SELECT album_key, COUNT(*) AS visible_count, \
                                  MAX(CASE WHEN rn = 1 THEN source_id END) AS cover_id \
                           FROM ranked GROUP BY album_key \
                       ) \
                       SELECT da.album_key, da.scope_key, da.source_kind, da.title, \
                              da.album_kind, da.relative_path, \
                              COALESCE(agg.visible_count, 0) AS visible_count, agg.cover_id \
                       FROM device_albums da \
                       JOIN visible_scopes st ON st.scope_key = da.scope_key \
                       LEFT JOIN agg ON agg.album_key = da.album_key \
                       WHERE da.is_deleted = 0 \
                         AND da.verified_visibility_epoch = st.visibility_epoch \
                       ORDER BY da.title ASC, da.album_key ASC";

        let cte_scoped = "WITH ranked AS ( \
                              SELECT dam.album_key, ls.source_id, \
                                     ROW_NUMBER() OVER ( \
                                         PARTITION BY dam.album_key \
                                         ORDER BY ls.display_time_us DESC, ls.source_id DESC \
                                     ) AS rn \
                              FROM device_album_memberships dam \
                              JOIN visible_sources ls ON ls.source_id = dam.source_id \
                              WHERE ls.scope_key = ?1 \
                          ), agg AS ( \
                              SELECT album_key, COUNT(*) AS visible_count, \
                                     MAX(CASE WHEN rn = 1 THEN source_id END) AS cover_id \
                              FROM ranked GROUP BY album_key \
                          ) \
                          SELECT da.album_key, da.scope_key, da.source_kind, da.title, \
                                 da.album_kind, da.relative_path, \
                                 COALESCE(agg.visible_count, 0) AS visible_count, agg.cover_id \
                          FROM device_albums da \
                          JOIN visible_scopes st ON st.scope_key = da.scope_key \
                          LEFT JOIN agg ON agg.album_key = da.album_key \
                          WHERE da.is_deleted = 0 \
                            AND da.scope_key = ?1 \
                            AND da.verified_visibility_epoch = st.visibility_epoch \
                          ORDER BY da.title ASC, da.album_key ASC";

        match scope_key {
            Some(scope) => {
                let mut stmt = conn.prepare(cte_scoped)?;
                let rows = stmt.query_map(params![scope], map_row)?;
                rows.collect::<std::result::Result<Vec<_>, _>>()
                    .map_err(Into::into)
            }
            None => {
                let mut stmt = conn.prepare(cte_all)?;
                let rows = stmt.query_map([], map_row)?;
                rows.collect::<std::result::Result<Vec<_>, _>>()
                    .map_err(Into::into)
            }
        }
    }

    // Resume with `next_change_seq`. Using `max_change_seq` can skip later pages.
    pub fn changes_since(
        &self,
        expected_store_id: &str,
        after_change_seq: i64,
        limit: u32,
    ) -> Result<ChangesBatch> {
        if expected_store_id != self.identity.store_id {
            return Err(Error::StoreIdMismatch {
                expected: expected_store_id.to_owned(),
                actual: self.identity.store_id.clone(),
            });
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;

        let next_seq: i64 = tx.query_row(
            "SELECT next_change_seq FROM local_library_meta WHERE singleton = 1",
            [],
            |row| row.get(0),
        )?;
        let store_max = (next_seq - 1).max(0);
        if after_change_seq > store_max {
            return Err(Error::CursorAheadOfStore {
                cursor: after_change_seq,
                store_max,
            });
        }

        let page_len = limit.max(1) as usize;
        let fetch_limit = (page_len + 1) as i64;
        let mut entries: Vec<(i64, i64, i64, String)> = {
            let mut stmt = tx.prepare(
                "SELECT change_seq, 0 AS kind, source_id, '' AS entity_key \
                 FROM local_sources \
                 WHERE change_seq > ?1 \
                 UNION ALL \
                 SELECT change_seq, 1 AS kind, 0 AS source_id, album_key AS entity_key \
                 FROM device_albums \
                 WHERE change_seq > ?1 \
                 UNION ALL \
                 SELECT change_seq, 2 AS kind, 0 AS source_id, scope_key AS entity_key \
                 FROM local_library_state \
                 WHERE change_seq > 0 AND change_seq > ?1 \
                 ORDER BY change_seq ASC \
                 LIMIT ?2",
            )?;
            let rows = stmt.query_map(params![after_change_seq, fetch_limit], |row| {
                Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
            })?;
            rows.collect::<std::result::Result<Vec<_>, _>>()?
        };

        let has_more = entries.len() > page_len;
        if has_more {
            entries.truncate(page_len);
        }
        let next_change_seq = if has_more {
            entries.last().map_or(after_change_seq, |e| e.0)
        } else {
            store_max
        };

        let mut fetch_source = tx.prepare(
            "SELECT source_id, change_seq, scope_key, library_epoch, verified_visibility_epoch, \
                    source_kind, photokit_local_id, volume_name, media_store_id, generation_added, \
                    media_type, subtypes_mask, playback_style, is_favorite, is_drm, \
                    capture_time_us, capture_time_source, display_time_us, \
                    display_time_source, availability, observation_gen, hash_obs_gen, \
                    has_adjustments, burst_id, represents_burst, mime_type, capture_fps_milli, \
                    document_id, original_document_id, instance_id, revision_stamp, cloud_id, \
                    adjustment_hash, content_hash, image_hash, video_hash \
             FROM local_sources \
             WHERE source_id = ?1",
        )?;
        let mut fetch_album = tx.prepare(
            "SELECT album_key, change_seq, scope_key, title, relative_path, is_deleted \
             FROM device_albums \
             WHERE album_key = ?1",
        )?;
        let mut fetch_scope = tx.prepare(
            "SELECT st.scope_key, st.change_seq, st.source_kind, st.library_epoch, \
                    st.visibility_epoch, \
                    EXISTS(SELECT 1 FROM visible_scopes vs WHERE vs.scope_key = st.scope_key) \
             FROM local_library_state st \
             WHERE st.scope_key = ?1",
        )?;

        let mut sources = Vec::new();
        let mut albums = Vec::new();
        let mut scopes = Vec::new();
        for (_seq, kind, source_id, entity_key) in entries {
            match kind {
                0 => {
                    let source = fetch_source.query_row(params![source_id], map_changed_source)?;
                    sources.push(source);
                }
                1 => {
                    let album = fetch_album.query_row(params![entity_key], |row| {
                        let deleted: i64 = row.get(5)?;
                        Ok(ChangedAlbum {
                            album_key: row.get(0)?,
                            change_seq: row.get(1)?,
                            scope_key: row.get(2)?,
                            title: row.get(3)?,
                            relative_path: row.get(4)?,
                            is_deleted: deleted != 0,
                        })
                    })?;
                    albums.push(album);
                }
                _ => {
                    let scope = fetch_scope.query_row(params![entity_key], |row| {
                        let kind_str: String = row.get(2)?;
                        Ok(ChangedScope {
                            scope_key: row.get(0)?,
                            change_seq: row.get(1)?,
                            source_kind: SourceKind::parse(&kind_str)?,
                            library_epoch: row.get(3)?,
                            visibility_epoch: row.get(4)?,
                            is_visible: row.get(5)?,
                        })
                    })?;
                    scopes.push(scope);
                }
            }
        }

        Ok(ChangesBatch {
            store_id: self.identity.store_id.clone(),
            max_change_seq: store_max,
            next_change_seq,
            has_more,
            sources,
            albums,
            scopes,
        })
    }

    pub fn update_lazy_metadata(
        &self,
        source_id: i64,
        expected_observation_gen: Option<i64>,
        update: &LazyMetadataUpdate,
    ) -> Result<bool> {
        let writes_content_hash = update.content_hash.is_some()
            || update.image_hash.is_some()
            || update.video_hash.is_some();
        let writes_any_hash = writes_content_hash || update.adjustment_hash.is_some();
        if writes_any_hash && expected_observation_gen.is_none() {
            return Err(Error::InvalidArgument(
                "hash update requires expected_observation_gen",
            ));
        }

        let mut conn = self.lock()?;
        let tx = conn.transaction()?;

        let current_obs_gen: Option<i64> = tx
            .query_row(
                "SELECT observation_gen FROM visible_sources WHERE source_id = ?1",
                params![source_id],
                |row| row.get(0),
            )
            .optional()?;
        let Some(current_obs_gen) = current_obs_gen else {
            return Ok(false);
        };
        if let Some(expected) = expected_observation_gen
            && expected != current_obs_gen
        {
            return Ok(false);
        }

        let mut seq = SeqAlloc::load(&tx)?;
        let change_seq = seq.next();
        let new_hash_obs_gen = writes_content_hash.then_some(current_obs_gen);
        tx.execute(
            "UPDATE local_sources \
             SET display_name    = COALESCE(?2, display_name), \
                 size_bytes      = COALESCE(?3, size_bytes), \
                 cloud_id        = COALESCE(?4, cloud_id), \
                 adjustment_hash = COALESCE(?5, adjustment_hash), \
                 content_hash    = COALESCE(?6, content_hash), \
                 image_hash      = COALESCE(?7, image_hash), \
                 video_hash      = COALESCE(?8, video_hash), \
                 hash_obs_gen    = COALESCE(?9, hash_obs_gen), \
                 change_seq      = ?10 \
             WHERE source_id = ?1",
            params![
                source_id,
                update.display_name,
                update.size_bytes,
                update.cloud_id,
                update.adjustment_hash,
                update.content_hash,
                update.image_hash,
                update.video_hash,
                new_hash_obs_gen,
                change_seq,
            ],
        )?;
        seq.flush(&tx)?;
        tx.commit()?;
        Ok(true)
    }

    pub fn update_exif_capture_time(&self, source_id: i64, capture_time_us: i64) -> Result<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction()?;
        let old_display_time_us: Option<i64> = tx
            .query_row(
                "SELECT display_time_us FROM visible_sources WHERE source_id = ?1 \
                 AND capture_time_source != 'os_capture'",
                params![source_id],
                |row| row.get(0),
            )
            .optional()?;
        let Some(old_display_time_us) = old_display_time_us else {
            return Ok(false);
        };
        let mut seq = SeqAlloc::load(&tx)?;
        let change_seq = seq.next();
        tx.execute(
            "UPDATE local_sources \
             SET capture_time_us = ?2, \
                 capture_time_source = ?3, \
                 display_time_us = ?2, \
                 display_time_source = ?4, \
                 change_seq = ?5 \
             WHERE source_id = ?1",
            params![
                source_id,
                capture_time_us,
                CaptureTimeSource::ExifDto.as_str(),
                DisplayTimeSource::Capture.as_str(),
                change_seq,
            ],
        )?;
        if old_display_time_us != capture_time_us {
            bump_live_albums_for_sources_tx(&tx, &mut seq, &[source_id])?;
        }
        seq.flush(&tx)?;
        tx.commit()?;
        Ok(true)
    }

    fn lock(&self) -> Result<std::sync::MutexGuard<'_, Connection>> {
        self.conn.lock().map_err(|_| Error::LockPoisoned)
    }
}

struct SeqAlloc {
    next: i64,
    dirty: bool,
}

impl SeqAlloc {
    fn load(tx: &Transaction<'_>) -> Result<Self> {
        let next: i64 = tx.query_row(
            "SELECT next_change_seq FROM local_library_meta WHERE singleton = 1",
            [],
            |row| row.get(0),
        )?;
        Ok(Self { next, dirty: false })
    }

    fn next(&mut self) -> i64 {
        let seq = self.next;
        self.next += 1;
        self.dirty = true;
        seq
    }

    fn flush(&mut self, tx: &Transaction<'_>) -> Result<()> {
        if self.dirty {
            tx.execute(
                "UPDATE local_library_meta SET next_change_seq = ?1 WHERE singleton = 1",
                params![self.next],
            )?;
            self.dirty = false;
        }
        Ok(())
    }
}

struct UpsertOutcome {
    source_id: i64,
    revived: bool,
    display_time_changed: bool,
}

fn is_resettable_sqlite_error(err: &rusqlite::Error) -> bool {
    matches!(
        err,
        rusqlite::Error::SqliteFailure(ffi, _)
            if matches!(ffi.code, ErrorCode::NotADatabase | ErrorCode::DatabaseCorrupt)
    )
}

fn map_scope_state(row: &rusqlite::Row<'_>) -> rusqlite::Result<ScopeState> {
    let kind_str: String = row.get(1)?;
    Ok(ScopeState {
        scope_key: row.get(0)?,
        source_kind: SourceKind::parse(&kind_str)?,
        library_epoch: row.get(2)?,
        visibility_epoch: row.get(3)?,
        media_store_version: row.get(4)?,
        checkpoint_blob: row.get(5)?,
        active_scan_id: row.get(6)?,
        last_full_reconcile_at: row.get(7)?,
    })
}

fn ensure_scope_row(
    tx: &Transaction<'_>,
    scope_key: &str,
    source_kind: SourceKind,
    now_us: i64,
) -> Result<()> {
    let existing: Option<String> = tx
        .query_row(
            "SELECT source_kind FROM local_library_state WHERE scope_key = ?1",
            params![scope_key],
            |row| row.get(0),
        )
        .optional()?;
    if let Some(found_raw) = existing {
        let found = SourceKind::parse(&found_raw)?;
        if found != source_kind {
            return Err(Error::InvalidLocator(
                "scope_key already registered for a different source_kind",
            ));
        }
        return Ok(());
    }
    tx.execute(
        "INSERT INTO local_library_state \
         (scope_key, source_kind, library_epoch, visibility_epoch, updated_at) \
         VALUES (?1, ?2, 1, 1, ?3)",
        params![scope_key, source_kind.as_str(), now_us],
    )?;
    Ok(())
}

fn publish_checkpoint(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    ticket: &ScanTicket,
    checkpoint: &[u8],
    media_store_version: Option<&str>,
    completed_at_us: i64,
) -> Result<()> {
    let was_visible: bool = tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM visible_scopes WHERE scope_key = ?1)",
        params![ticket.scope_key],
        |row| row.get(0),
    )?;
    let reactivate_seq = if was_visible { None } else { Some(seq.next()) };
    let published = tx.execute(
        "UPDATE local_library_state SET checkpoint_blob = ?2, updated_at = ?3, \
             last_full_reconcile_at = CASE WHEN active_scan_kind = 'full' THEN ?3 \
                                           ELSE last_full_reconcile_at END, \
             active_scan_id = NULL, active_scan_kind = NULL, \
             change_seq = COALESCE(?5, change_seq) \
         WHERE scope_key = ?1 AND media_store_version IS ?4 \
           AND (active_scan_kind = 'full' OR checkpoint_blob IS NOT NULL)",
        params![
            ticket.scope_key,
            checkpoint,
            completed_at_us,
            media_store_version,
            reactivate_seq,
        ],
    )?;
    if published == 0 {
        return Err(Error::StaleScan {
            scope_key: ticket.scope_key.clone(),
        });
    }
    Ok(())
}

fn commit_android_sweep(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    ticket: &ScanTicket,
) -> Result<(u64, BTreeSet<String>)> {
    let mut stmt =
        tx.prepare("SELECT source_id FROM local_sources WHERE pending_sweep_seq = ?1")?;
    let ids = stmt
        .query_map([ticket.scan_seq], |row| row.get::<_, i64>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut tombstone = tx.prepare(
        "UPDATE local_sources SET availability = ?2, change_seq = ?3, pending_sweep_seq = NULL \
         WHERE source_id = ?1",
    )?;
    let mut remove_member = tx
        .prepare("DELETE FROM device_album_memberships WHERE source_id = ?1 RETURNING album_key")?;
    let mut affected_albums = BTreeSet::new();
    for id in &ids {
        tombstone.execute(params![
            id,
            AssetAvailability::DeletedOrHidden.to_i64(),
            seq.next()
        ])?;
        let mut rows = remove_member.query([id])?;
        while let Some(row) = rows.next()? {
            affected_albums.insert(row.get::<_, String>(0)?);
        }
    }
    Ok((ids.len() as u64, affected_albums))
}

fn mark_unavailable(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    ticket: &ScanTicket,
    availability: AssetAvailability,
) -> Result<u64> {
    let mut stmt = tx.prepare(
        "SELECT source_id FROM local_sources WHERE scope_key = ?1 AND library_epoch = ?2 \
         AND availability IN (?3, ?4, ?5)",
    )?;
    let ids = stmt
        .query_map(
            params![
                ticket.scope_key,
                ticket.library_epoch,
                AssetAvailability::Available.to_i64(),
                AssetAvailability::TrashedOnDevice.to_i64(),
                AssetAvailability::PendingOnDevice.to_i64()
            ],
            |row| row.get::<_, i64>(0),
        )?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut update = tx.prepare(
        "UPDATE local_sources SET availability = ?2, change_seq = ?3 WHERE source_id = ?1",
    )?;
    for id in &ids {
        update.execute(params![id, availability.to_i64(), seq.next()])?;
    }
    Ok(ids.len() as u64)
}

fn quarantine_scope(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    scope_key: &str,
    now_us: i64,
) -> Result<i64> {
    let change_seq = seq.next();
    tx.query_row(
        "UPDATE local_library_state \
         SET visibility_epoch = visibility_epoch + 1, checkpoint_blob = NULL, \
             active_scan_id = NULL, active_scan_kind = NULL, updated_at = ?2, \
             change_seq = ?3 \
         WHERE scope_key = ?1 RETURNING visibility_epoch",
        params![scope_key, now_us, change_seq],
        |row| row.get(0),
    )
    .map_err(Into::into)
}

fn retire_android_sources(tx: &Transaction<'_>, seq: &mut SeqAlloc, scope_key: &str) -> Result<()> {
    let mut stmt = tx.prepare(
        "SELECT source_id FROM local_sources \
         WHERE scope_key = ?1 AND library_epoch = \
           (SELECT library_epoch FROM local_library_state WHERE scope_key = ?1)",
    )?;
    let mut retire = tx.prepare(
        "UPDATE local_sources SET change_seq = ?2, availability = ?3, cloud_id = NULL, \
             hash_obs_gen = NULL, content_hash = NULL, image_hash = NULL, video_hash = NULL, \
             adjustment_hash = NULL, pending_sweep_seq = NULL WHERE source_id = ?1",
    )?;
    for id in stmt.query_map([scope_key], |row| row.get::<_, i64>(0))? {
        retire.execute(params![
            id?,
            seq.next(),
            AssetAvailability::DeletedOrHidden.to_i64()
        ])?;
    }
    tx.execute(
        "DELETE FROM device_album_memberships WHERE album_key IN \
         (SELECT album_key FROM device_albums WHERE scope_key = ?1)",
        [scope_key],
    )?;
    Ok(())
}

fn verify_active_ticket(tx: &Transaction<'_>, ticket: &ScanTicket) -> Result<i64> {
    let scan_started_at_us: Option<i64> = tx
        .query_row(
            "SELECT updated_at FROM local_library_state \
             WHERE scope_key = ?1 AND source_kind = ?2 AND library_epoch = ?3 \
               AND visibility_epoch = ?4 AND active_scan_id = ?5 AND scan_seq = ?6 \
               AND active_scan_kind = ?7",
            params![
                ticket.scope_key,
                ticket.source_kind.as_str(),
                ticket.library_epoch,
                ticket.visibility_epoch,
                ticket.scan_id,
                ticket.scan_seq,
                ticket.kind.as_str()
            ],
            |row| row.get(0),
        )
        .optional()?;
    scan_started_at_us.ok_or_else(|| Error::StaleScan {
        scope_key: ticket.scope_key.clone(),
    })
}

#[derive(Clone, Copy)]
struct ResolvedTimestamps {
    capture_time_us: Option<i64>,
    capture_time_source: CaptureTimeSource,
    display_time_us: i64,
    display_time_source: DisplayTimeSource,
}

fn resolve_timestamps(
    capture_time_us: Option<i64>,
    existing_exif_us: Option<i64>,
    modified_at_us: Option<i64>,
    added_at_us: Option<i64>,
    first_seen_us: i64,
) -> ResolvedTimestamps {
    let (capture_time_us, capture_time_source) = if let Some(t) = capture_time_us {
        (Some(t), CaptureTimeSource::OsCapture)
    } else if let Some(t) = existing_exif_us {
        (Some(t), CaptureTimeSource::ExifDto)
    } else {
        (None, CaptureTimeSource::None)
    };
    let (display_time_us, display_time_source) = if let Some(t) = capture_time_us {
        (t, DisplayTimeSource::Capture)
    } else if let Some(t) = modified_at_us {
        (t, DisplayTimeSource::Modified)
    } else if let Some(t) = added_at_us {
        (t, DisplayTimeSource::Added)
    } else {
        (first_seen_us, DisplayTimeSource::FirstSeen)
    };
    ResolvedTimestamps {
        capture_time_us,
        capture_time_source,
        display_time_us,
        display_time_source,
    }
}

fn upsert_asset(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    ticket: &ScanTicket,
    scan_started_at_us: i64,
    asset: &ScannedAsset,
) -> Result<UpsertOutcome> {
    if asset.locator.source_kind() != ticket.source_kind {
        return Err(Error::InvalidLocator(
            "asset locator source_kind does not match scan ticket",
        ));
    }

    let (existing, photokit_id, vol, ms_id, gen_add) = match &asset.locator {
        AssetLocator::PhotoKit { local_id } => {
            if local_id.is_empty() {
                return Err(Error::InvalidLocator("empty PhotoKit local_id"));
            }
            let found =
                find_existing_photokit(tx, &ticket.scope_key, ticket.library_epoch, local_id)?;
            (found, Some(local_id.as_str()), None, None, None)
        }
        AssetLocator::MediaStore { identity } => {
            if identity.volume_name.is_empty() {
                return Err(Error::InvalidLocator("empty MediaStore volume_name"));
            }
            if identity.volume_name != ticket.scope_key {
                return Err(Error::InvalidLocator(
                    "MediaStore volume_name does not match scan ticket scope_key",
                ));
            }
            let found = find_existing_android(tx, ticket, identity)?;
            (
                found,
                None,
                Some(identity.volume_name.as_str()),
                Some(identity.media_store_id),
                Some(identity.generation_added),
            )
        }
    };

    if let Some(found) = existing {
        let content_changed = found.content_changed(asset);
        let observation_changed =
            content_changed || found.generation_modified != asset.generation_modified;
        let timestamps = resolve_timestamps(
            asset.capture_time_us,
            found.capture_time_us.filter(|_| {
                found.capture_time_source == CaptureTimeSource::ExifDto && !content_changed
            }),
            asset.modified_at_us,
            asset.added_at_us.or(found.added_at_us),
            found.first_seen_us,
        );
        let changed = observation_changed || found.metadata_changed(asset, timestamps);
        let epoch_changed = found.verified_visibility_epoch != ticket.visibility_epoch;

        if !changed {
            if ticket.kind == ScanKind::Incremental && !epoch_changed {
                return Ok(UpsertOutcome {
                    source_id: found.source_id,
                    revived: false,
                    display_time_changed: false,
                });
            }
            if epoch_changed {
                let change_seq = seq.next();
                tx.execute(
                    "UPDATE local_sources \
                     SET change_seq = ?2, \
                         last_seen_scan_seq = ?3, \
                         verified_visibility_epoch = ?4 \
                     WHERE source_id = ?1",
                    params![
                        found.source_id,
                        change_seq,
                        ticket.scan_seq,
                        ticket.visibility_epoch
                    ],
                )?;
            } else {
                tx.execute(
                    "UPDATE local_sources SET last_seen_scan_seq = ?2 WHERE source_id = ?1",
                    params![found.source_id, ticket.scan_seq],
                )?;
            }
            return Ok(UpsertOutcome {
                source_id: found.source_id,
                revived: false,
                display_time_changed: false,
            });
        }

        let change_seq = seq.next();
        let obs_gen = if observation_changed {
            found.observation_gen + 1
        } else {
            found.observation_gen
        };
        let revived = found.availability != AssetAvailability::Available
            && asset.availability == AssetAvailability::Available;
        let display_time_changed = asset.availability == AssetAvailability::Available
            && found.display_time_us != timestamps.display_time_us;

        tx.execute(
            "UPDATE local_sources \
             SET change_seq = ?2, \
                 last_seen_scan_seq = ?3, \
                 verified_visibility_epoch = ?4, \
                 media_type = ?5, \
                 subtypes_mask = ?6, \
                 playback_style = ?7, \
                 source_type = ?8, \
                 is_icloud_shared = ?9, \
                 is_hidden = ?10, \
                 is_favorite = ?11, \
                 is_drm = ?12, \
                 capture_time_us = ?13, \
                 capture_time_source = ?14, \
                 display_time_us = ?15, \
                 display_time_source = ?16, \
                 modified_at_us = ?17, \
                 added_at_us = COALESCE(?18, added_at_us), \
                 pixel_w = COALESCE(?19, pixel_w), \
                 pixel_h = COALESCE(?20, pixel_h), \
                 orientation = COALESCE(?21, orientation), \
                 duration_ms = COALESCE(?22, duration_ms), \
                 capture_fps_milli = COALESCE(?23, capture_fps_milli), \
                 relative_path = ?24, \
                 mime_type = COALESCE(?25, mime_type), \
                 document_id = COALESCE(?26, document_id), \
                 original_document_id = COALESCE(?27, original_document_id), \
                 instance_id = COALESCE(?28, instance_id), \
                 revision_stamp = ?29, \
                 generation_modified = ?30, \
                 burst_id = ?31, \
                 represents_burst = ?32, \
                 has_adjustments = ?33, \
                 adjustment_hash = CASE WHEN ?33 AND ?37 = observation_gen THEN adjustment_hash END, \
                 display_name = COALESCE(?34, display_name), \
                 size_bytes = COALESCE(?35, size_bytes), \
                 cloud_id = COALESCE(?36, cloud_id), \
                 content_hash = CASE WHEN ?37 = observation_gen THEN content_hash END, \
                 image_hash = CASE WHEN ?37 = observation_gen THEN image_hash END, \
                 video_hash = CASE WHEN ?37 = observation_gen THEN video_hash END, \
                 hash_obs_gen = CASE WHEN ?37 = observation_gen THEN hash_obs_gen END, \
                 observation_gen = ?37, \
                 availability = ?38 \
             WHERE source_id = ?1",
            params![
                found.source_id,
                change_seq,
                ticket.scan_seq,
                ticket.visibility_epoch,
                asset.media_type.to_i64(),
                asset.subtypes_mask,
                asset.playback_style.to_i64(),
                asset.source_type,
                i64::from(asset.is_icloud_shared),
                i64::from(asset.is_hidden),
                i64::from(asset.is_favorite),
                i64::from(asset.is_drm),
                timestamps.capture_time_us,
                timestamps.capture_time_source.as_str(),
                timestamps.display_time_us,
                timestamps.display_time_source.as_str(),
                asset.modified_at_us,
                asset.added_at_us,
                asset.pixel_w,
                asset.pixel_h,
                asset.orientation,
                asset.duration_ms,
                asset.capture_fps_milli,
                asset.relative_path,
                asset.mime_type,
                asset.document_id,
                asset.original_document_id,
                asset.instance_id,
                asset.revision_stamp,
                asset.generation_modified,
                asset.burst_id,
                i64::from(asset.represents_burst),
                i64::from(asset.has_adjustments),
                asset.display_name,
                asset.size_bytes,
                asset.cloud_id,
                obs_gen,
                asset.availability.to_i64(),
            ],
        )?;
        return Ok(UpsertOutcome {
            source_id: found.source_id,
            revived,
            display_time_changed,
        });
    }

    let timestamps = resolve_timestamps(
        asset.capture_time_us,
        None,
        asset.modified_at_us,
        asset.added_at_us,
        scan_started_at_us,
    );
    let change_seq = seq.next();
    tx.execute(
        "INSERT INTO local_sources ( \
            change_seq, scope_key, library_epoch, source_kind, photokit_local_id, \
            volume_name, media_store_id, generation_added, last_seen_scan_seq, \
            verified_visibility_epoch, media_type, subtypes_mask, playback_style, source_type, \
            is_icloud_shared, is_hidden, is_favorite, is_drm, capture_time_us, \
            capture_time_source, display_time_us, display_time_source, modified_at_us, \
            added_at_us, pixel_w, pixel_h, orientation, duration_ms, capture_fps_milli, \
            relative_path, mime_type, document_id, original_document_id, instance_id, \
            revision_stamp, generation_modified, burst_id, represents_burst, \
            has_adjustments, display_name, size_bytes, cloud_id, observation_gen, availability, first_seen_us \
         ) VALUES ( \
            ?1, ?2, ?3, ?4, ?5, \
            ?6, ?7, ?8, ?9, \
            ?10, ?11, ?12, ?13, ?14, \
            ?15, ?16, ?17, ?18, ?19, \
            ?20, ?21, ?22, ?23, \
            ?24, ?25, ?26, ?27, ?28, ?29, \
            ?30, ?31, ?32, ?33, ?34, \
            ?35, ?36, ?37, ?38, \
            ?39, ?40, ?41, ?42, 1, ?43, ?44 \
         )",
        params![
            change_seq,
            ticket.scope_key,
            ticket.library_epoch,
            asset.locator.source_kind().as_str(),
            photokit_id,
            vol,
            ms_id,
            gen_add,
            ticket.scan_seq,
            ticket.visibility_epoch,
            asset.media_type.to_i64(),
            asset.subtypes_mask,
            asset.playback_style.to_i64(),
            asset.source_type,
            i64::from(asset.is_icloud_shared),
            i64::from(asset.is_hidden),
            i64::from(asset.is_favorite),
            i64::from(asset.is_drm),
            asset.capture_time_us,
            timestamps.capture_time_source.as_str(),
            timestamps.display_time_us,
            timestamps.display_time_source.as_str(),
            asset.modified_at_us,
            asset.added_at_us,
            asset.pixel_w,
            asset.pixel_h,
            asset.orientation,
            asset.duration_ms,
            asset.capture_fps_milli,
            asset.relative_path,
            asset.mime_type,
            asset.document_id,
            asset.original_document_id,
            asset.instance_id,
            asset.revision_stamp,
            asset.generation_modified,
            asset.burst_id,
            i64::from(asset.represents_burst),
            i64::from(asset.has_adjustments),
            asset.display_name,
            asset.size_bytes,
            asset.cloud_id,
            asset.availability.to_i64(),
            scan_started_at_us,
        ],
    )?;
    let source_id = tx.last_insert_rowid();

    Ok(UpsertOutcome {
        source_id,
        revived: false,
        display_time_changed: false,
    })
}

const VISIBLE_ASSET_COLUMNS: &str = "\
    ls.source_id, ls.scope_key, ls.library_epoch, ls.verified_visibility_epoch, \
    ls.source_kind, ls.photokit_local_id, ls.volume_name, ls.media_store_id, \
    ls.generation_added, ls.media_type, ls.subtypes_mask, \
    ls.playback_style, ls.is_favorite, ls.is_drm, ls.capture_time_us, \
    ls.capture_time_source, ls.display_time_us, ls.display_time_source, \
    ls.pixel_w, ls.pixel_h, ls.duration_ms, ls.capture_fps_milli, \
    ls.display_name, ls.relative_path, ls.mime_type, \
    COALESCE(ls.revision_stamp, CAST(ls.generation_modified AS TEXT)), \
    ls.burst_id, ls.represents_burst, ls.has_adjustments, \
    ls.original_document_id, ls.orientation";

const EXISTING_ROW_COLUMNS: &str = "source_id, first_seen_us, verified_visibility_epoch, availability, \
    observation_gen, media_type, subtypes_mask, playback_style, source_type, is_icloud_shared, \
    is_hidden, is_favorite, is_drm, capture_time_us, display_time_us, modified_at_us, \
    added_at_us, pixel_w, pixel_h, orientation, duration_ms, capture_fps_milli, relative_path, \
    mime_type, document_id, original_document_id, instance_id, revision_stamp, \
    generation_modified, burst_id, represents_burst, has_adjustments, display_name, size_bytes, \
    cloud_id, capture_time_source, display_time_source";

struct ExistingRow {
    source_id: i64,
    first_seen_us: i64,
    capture_time_source: CaptureTimeSource,
    display_time_source: DisplayTimeSource,
    verified_visibility_epoch: i64,
    availability: AssetAvailability,
    observation_gen: i64,
    media_type: MediaType,
    subtypes_mask: i64,
    playback_style: PlaybackStyle,
    source_type: i64,
    is_icloud_shared: bool,
    is_hidden: bool,
    is_favorite: bool,
    is_drm: bool,
    capture_time_us: Option<i64>,
    display_time_us: i64,
    modified_at_us: Option<i64>,
    added_at_us: Option<i64>,
    pixel_w: Option<i32>,
    pixel_h: Option<i32>,
    orientation: Option<i32>,
    duration_ms: Option<i64>,
    capture_fps_milli: Option<i32>,
    relative_path: Option<String>,
    mime_type: Option<String>,
    document_id: Option<String>,
    original_document_id: Option<String>,
    instance_id: Option<String>,
    revision_stamp: Option<String>,
    generation_modified: Option<i64>,
    burst_id: Option<String>,
    represents_burst: bool,
    has_adjustments: bool,
    display_name: Option<String>,
    size_bytes: Option<i64>,
    cloud_id: Option<String>,
}

impl ExistingRow {
    fn from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<Self> {
        Ok(Self {
            source_id: row.get(0)?,
            first_seen_us: row.get(1)?,
            verified_visibility_epoch: row.get(2)?,
            availability: AssetAvailability::from_i64(row.get(3)?)?,
            observation_gen: row.get(4)?,
            media_type: MediaType::from_i64(row.get(5)?)?,
            subtypes_mask: row.get(6)?,
            playback_style: PlaybackStyle::from_i64(row.get(7)?)?,
            source_type: row.get(8)?,
            is_icloud_shared: row.get::<_, i64>(9)? != 0,
            is_hidden: row.get::<_, i64>(10)? != 0,
            is_favorite: row.get::<_, i64>(11)? != 0,
            is_drm: row.get::<_, i64>(12)? != 0,
            capture_time_us: row.get(13)?,
            display_time_us: row.get(14)?,
            modified_at_us: row.get(15)?,
            added_at_us: row.get(16)?,
            pixel_w: row.get(17)?,
            pixel_h: row.get(18)?,
            orientation: row.get(19)?,
            duration_ms: row.get(20)?,
            capture_fps_milli: row.get(21)?,
            relative_path: row.get(22)?,
            mime_type: row.get(23)?,
            document_id: row.get(24)?,
            original_document_id: row.get(25)?,
            instance_id: row.get(26)?,
            revision_stamp: row.get(27)?,
            generation_modified: row.get(28)?,
            burst_id: row.get(29)?,
            represents_burst: row.get::<_, i64>(30)? != 0,
            has_adjustments: row.get::<_, i64>(31)? != 0,
            display_name: row.get(32)?,
            size_bytes: row.get(33)?,
            cloud_id: row.get(34)?,
            capture_time_source: CaptureTimeSource::parse(&row.get::<_, String>(35)?)?,
            display_time_source: DisplayTimeSource::parse(&row.get::<_, String>(36)?)?,
        })
    }

    fn content_changed(&self, asset: &ScannedAsset) -> bool {
        self.revision_stamp != asset.revision_stamp
            || self.modified_at_us != asset.modified_at_us
            || self.has_adjustments != asset.has_adjustments
            || self
                .size_bytes
                .zip(asset.size_bytes)
                .is_some_and(|(old, new)| old != new)
            || (asset.instance_id.is_some() && self.instance_id != asset.instance_id)
            || (asset.pixel_w.is_some() && self.pixel_w != asset.pixel_w)
            || (asset.pixel_h.is_some() && self.pixel_h != asset.pixel_h)
    }

    fn metadata_changed(&self, asset: &ScannedAsset, timestamps: ResolvedTimestamps) -> bool {
        self.availability != asset.availability
            || self.media_type != asset.media_type
            || self.subtypes_mask != asset.subtypes_mask
            || self.playback_style != asset.playback_style
            || self.source_type != asset.source_type
            || self.is_icloud_shared != asset.is_icloud_shared
            || self.is_hidden != asset.is_hidden
            || self.is_favorite != asset.is_favorite
            || self.is_drm != asset.is_drm
            || self.capture_time_us != timestamps.capture_time_us
            || self.capture_time_source != timestamps.capture_time_source
            || self.display_time_us != timestamps.display_time_us
            || self.display_time_source != timestamps.display_time_source
            || (asset.added_at_us.is_some() && self.added_at_us != asset.added_at_us)
            || (asset.orientation.is_some() && self.orientation != asset.orientation)
            || (asset.duration_ms.is_some() && self.duration_ms != asset.duration_ms)
            || (asset.capture_fps_milli.is_some()
                && self.capture_fps_milli != asset.capture_fps_milli)
            || self.relative_path != asset.relative_path
            || (asset.mime_type.is_some() && self.mime_type != asset.mime_type)
            || (asset.document_id.is_some() && self.document_id != asset.document_id)
            || (asset.original_document_id.is_some()
                && self.original_document_id != asset.original_document_id)
            || self.burst_id != asset.burst_id
            || self.represents_burst != asset.represents_burst
            || (asset.display_name.is_some() && self.display_name != asset.display_name)
            || (asset.size_bytes.is_some() && self.size_bytes.is_none())
            || (asset.cloud_id.is_some() && self.cloud_id != asset.cloud_id)
    }
}

fn find_existing_photokit(
    tx: &Transaction<'_>,
    scope_key: &str,
    library_epoch: i64,
    photokit_local_id: &str,
) -> Result<Option<ExistingRow>> {
    let sql = format!(
        "SELECT {EXISTING_ROW_COLUMNS} FROM local_sources \
         WHERE scope_key = ?1 AND library_epoch = ?2 AND photokit_local_id = ?3"
    );
    tx.query_row(
        &sql,
        params![scope_key, library_epoch, photokit_local_id],
        ExistingRow::from_row,
    )
    .optional()
    .map_err(Into::into)
}

fn find_existing_android(
    tx: &Transaction<'_>,
    ticket: &ScanTicket,
    id: &AndroidIdentity,
) -> Result<Option<ExistingRow>> {
    let sql = format!(
        "SELECT {EXISTING_ROW_COLUMNS} FROM local_sources \
         WHERE library_epoch = ?1 AND volume_name = ?2 \
           AND media_store_id = ?3 AND generation_added = ?4"
    );
    tx.query_row(
        &sql,
        params![
            ticket.library_epoch,
            id.volume_name,
            id.media_store_id,
            id.generation_added
        ],
        ExistingRow::from_row,
    )
    .optional()
    .map_err(Into::into)
}

struct AlbumUpsertFields<'a> {
    album_key: &'a str,
    source_kind: SourceKind,
    title: &'a str,
    album_kind: &'a str,
    relative_path: Option<&'a str>,
    bucket_id: Option<&'a str>,
    is_cloud_shared: bool,
}

fn upsert_album_if_changed_tx(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    ticket: &ScanTicket,
    fields: &AlbumUpsertFields<'_>,
) -> Result<bool> {
    type ExistingAlbum = (
        String,
        String,
        String,
        Option<String>,
        Option<String>,
        i64,
        i64,
        i64,
    );
    let existing: Option<ExistingAlbum> = tx
        .query_row(
            "SELECT scope_key, title, album_kind, relative_path, bucket_id, \
                    is_cloud_shared, verified_visibility_epoch, is_deleted \
             FROM device_albums WHERE album_key = ?1",
            params![fields.album_key],
            |row| {
                Ok((
                    row.get(0)?,
                    row.get(1)?,
                    row.get(2)?,
                    row.get(3)?,
                    row.get(4)?,
                    row.get(5)?,
                    row.get(6)?,
                    row.get(7)?,
                ))
            },
        )
        .optional()?;

    let cloud_flag = i64::from(fields.is_cloud_shared);
    if let Some((
        old_scope,
        old_title,
        old_kind,
        old_rel,
        old_bucket,
        old_cloud,
        old_epoch,
        old_deleted,
    )) = existing
    {
        let merged_bucket = fields.bucket_id.or(old_bucket.as_deref());
        let changed = old_scope != ticket.scope_key
            || old_title != fields.title
            || old_kind != fields.album_kind
            || old_rel.as_deref() != fields.relative_path
            || old_bucket.as_deref() != merged_bucket
            || old_cloud != cloud_flag
            || old_epoch != ticket.visibility_epoch
            || old_deleted != 0;
        if changed {
            let change_seq = seq.next();
            tx.execute(
                "UPDATE device_albums \
                 SET scope_key = ?2, \
                     title = ?3, \
                     album_kind = ?4, \
                     relative_path = ?5, \
                     bucket_id = ?6, \
                     is_cloud_shared = ?7, \
                     last_seen_scan_seq = ?8, \
                     verified_visibility_epoch = ?9, \
                     change_seq = ?10, \
                     is_deleted = 0 \
                 WHERE album_key = ?1",
                params![
                    fields.album_key,
                    ticket.scope_key,
                    fields.title,
                    fields.album_kind,
                    fields.relative_path,
                    merged_bucket,
                    cloud_flag,
                    ticket.scan_seq,
                    ticket.visibility_epoch,
                    change_seq,
                ],
            )?;
        } else {
            tx.execute(
                "UPDATE device_albums SET last_seen_scan_seq = ?2 WHERE album_key = ?1",
                params![fields.album_key, ticket.scan_seq],
            )?;
        }
        return Ok(changed);
    }

    let change_seq = seq.next();
    tx.execute(
        "INSERT INTO device_albums ( \
            album_key, scope_key, source_kind, title, album_kind, \
            relative_path, bucket_id, is_cloud_shared, last_seen_scan_seq, \
            verified_visibility_epoch, change_seq, is_deleted \
         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, 0)",
        params![
            fields.album_key,
            ticket.scope_key,
            fields.source_kind.as_str(),
            fields.title,
            fields.album_kind,
            fields.relative_path,
            fields.bucket_id,
            cloud_flag,
            ticket.scan_seq,
            ticket.visibility_epoch,
            change_seq,
        ],
    )?;
    Ok(true)
}

struct AlbumMemberships<'a> {
    touch: Statement<'a>,
    insert: Statement<'a>,
}

impl<'a> AlbumMemberships<'a> {
    fn new(tx: &'a Transaction<'_>) -> Result<Self> {
        Ok(Self {
            touch: tx.prepare(
                "UPDATE device_album_memberships SET last_seen_scan_seq = ?3 \
                 WHERE album_key = ?1 AND source_id = ?2",
            )?,
            insert: tx.prepare(
                "INSERT INTO device_album_memberships (album_key, source_id, last_seen_scan_seq) \
                 VALUES (?1, ?2, ?3)",
            )?,
        })
    }

    fn record(&mut self, album: &str, source_id: i64, scan_seq: i64) -> Result<bool> {
        let params = params![album, source_id, scan_seq];
        if self.touch.execute(params)? != 0 {
            return Ok(false);
        }
        self.insert.execute(params)?;
        Ok(true)
    }
}

fn bump_live_album_change_seq_tx(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    album_key: &str,
) -> Result<()> {
    let is_live: bool = tx.query_row(
        "SELECT EXISTS(SELECT 1 FROM device_albums WHERE album_key = ?1 AND is_deleted = 0)",
        params![album_key],
        |row| row.get(0),
    )?;
    if is_live {
        let change_seq = seq.next();
        tx.execute(
            "UPDATE device_albums SET change_seq = ?2 WHERE album_key = ?1",
            params![album_key, change_seq],
        )?;
    }
    Ok(())
}

fn bump_live_albums_for_sources_tx(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    source_ids: &[i64],
) -> Result<()> {
    if source_ids.is_empty() {
        return Ok(());
    }
    let mut memberships =
        tx.prepare("SELECT album_key FROM device_album_memberships WHERE source_id = ?1")?;
    let mut album_keys = BTreeSet::new();
    for &source_id in source_ids {
        let mut rows = memberships.query([source_id])?;
        while let Some(row) = rows.next()? {
            album_keys.insert(row.get::<_, String>(0)?);
        }
    }
    for album_key in album_keys {
        bump_live_album_change_seq_tx(tx, seq, &album_key)?;
    }
    Ok(())
}

fn prune_stale_album_memberships_tx(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    ticket: &ScanTicket,
) -> Result<()> {
    let mut stmt = tx.prepare(
        "DELETE FROM device_album_memberships \
         WHERE album_key IN (SELECT album_key FROM device_albums WHERE scope_key = ?1) \
           AND last_seen_scan_seq != ?2 \
         RETURNING album_key",
    )?;
    let affected_albums = stmt
        .query_map(params![ticket.scope_key, ticket.scan_seq], |row| {
            row.get::<_, String>(0)
        })?
        .collect::<rusqlite::Result<BTreeSet<_>>>()?;
    for album_key in affected_albums {
        bump_live_album_change_seq_tx(tx, seq, &album_key)?;
    }
    Ok(())
}

fn delete_memberships_for_source_tx(
    tx: &Transaction<'_>,
    source_id: i64,
    keep_album_key: Option<&str>,
) -> Result<BTreeSet<String>> {
    let mut stmt = tx.prepare(
        "DELETE FROM device_album_memberships \
         WHERE source_id = ?1 AND (?2 IS NULL OR album_key != ?2) \
         RETURNING album_key",
    )?;
    let removed = stmt
        .query_map(params![source_id, keep_album_key], |row| row.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    Ok(removed)
}

fn apply_ios_album_event_tx(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    ticket: &ScanTicket,
    event: &IosAlbumEvent,
    prune_on_end: bool,
) -> Result<()> {
    match event {
        IosAlbumEvent::AlbumBegin { album } => {
            if album.source_kind != SourceKind::PhotoKit {
                return Err(Error::InvalidLocator(
                    "iOS album event requires PhotoKit source_kind",
                ));
            }
            upsert_album_if_changed_tx(
                tx,
                seq,
                ticket,
                &AlbumUpsertFields {
                    album_key: &album.album_key,
                    source_kind: album.source_kind,
                    title: &album.title,
                    album_kind: &album.album_kind,
                    relative_path: album.relative_path.as_deref(),
                    bucket_id: album.bucket_id.as_deref(),
                    is_cloud_shared: album.is_cloud_shared,
                },
            )?;
            tx.execute(
                "UPDATE device_album_memberships SET last_seen_scan_seq = 0 \
                 WHERE album_key = ?1 AND last_seen_scan_seq = ?2",
                params![album.album_key, ticket.scan_seq],
            )?;
        }
        IosAlbumEvent::AlbumMembersChunk {
            album_key,
            ios_local_ids,
        } => {
            let mut find_src = tx.prepare(
                "SELECT source_id FROM local_sources \
                 WHERE scope_key = ?1 AND library_epoch = ?2 AND photokit_local_id = ?3",
            )?;
            let mut memberships = AlbumMemberships::new(tx)?;
            let mut inserted_any = false;
            for local_id in ios_local_ids {
                let source_id: Option<i64> = find_src
                    .query_row(
                        params![ticket.scope_key, ticket.library_epoch, local_id],
                        |row| row.get(0),
                    )
                    .optional()?;
                if let Some(source_id) = source_id {
                    inserted_any |= memberships.record(album_key, source_id, ticket.scan_seq)?;
                }
            }
            if inserted_any {
                bump_live_album_change_seq_tx(tx, seq, album_key)?;
            }
        }
        IosAlbumEvent::AlbumEnd { album_key } => {
            if prune_on_end {
                let removed = tx.execute(
                    "DELETE FROM device_album_memberships \
                     WHERE album_key = ?1 \
                       AND last_seen_scan_seq != ?2",
                    params![album_key, ticket.scan_seq],
                )?;
                if removed > 0 {
                    bump_live_album_change_seq_tx(tx, seq, album_key)?;
                }
            }
        }
    }
    Ok(())
}

fn finalize_albums_full_tx(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    ticket: &ScanTicket,
) -> Result<()> {
    let stale_albums: Vec<String> = {
        let mut stmt = tx.prepare(
            "SELECT album_key FROM device_albums \
             WHERE scope_key = ?1 AND is_deleted = 0 \
               AND last_seen_scan_seq != ?2",
        )?;
        let rows = stmt.query_map(params![ticket.scope_key, ticket.scan_seq], |row| row.get(0))?;
        rows.collect::<std::result::Result<Vec<_>, _>>()?
    };
    for album_key in stale_albums {
        let change_seq = seq.next();
        tx.execute(
            "UPDATE device_albums SET is_deleted = 1, change_seq = ?2 WHERE album_key = ?1",
            params![album_key, change_seq],
        )?;
        tx.execute(
            "DELETE FROM device_album_memberships WHERE album_key = ?1",
            params![album_key],
        )?;
    }
    prune_stale_album_memberships_tx(tx, seq, ticket)
}

fn update_android_album_for_source_tx(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    ticket: &ScanTicket,
    source_id: i64,
    asset: &ScannedAsset,
) -> Result<()> {
    let Some(rel_path) = asset
        .relative_path
        .as_deref()
        .filter(|_| asset.availability == AssetAvailability::Available)
    else {
        for album_key in delete_memberships_for_source_tx(tx, source_id, None)? {
            bump_live_album_change_seq_tx(tx, seq, &album_key)?;
        }
        return Ok(());
    };
    let album_key = format!("{}:{rel_path}", ticket.scope_key);
    let title = derive_folder_title(rel_path);
    let album_changed = upsert_album_if_changed_tx(
        tx,
        seq,
        ticket,
        &AlbumUpsertFields {
            album_key: &album_key,
            source_kind: SourceKind::MediaStore,
            title: &title,
            album_kind: "folder",
            relative_path: Some(rel_path),
            bucket_id: None,
            is_cloud_shared: false,
        },
    )?;
    let removed_albums = delete_memberships_for_source_tx(tx, source_id, Some(&album_key))?;
    for old_album_key in removed_albums {
        bump_live_album_change_seq_tx(tx, seq, &old_album_key)?;
    }
    if AlbumMemberships::new(tx)?.record(&album_key, source_id, ticket.scan_seq)? && !album_changed
    {
        bump_live_album_change_seq_tx(tx, seq, &album_key)?;
    }
    Ok(())
}

fn finalize_android_albums_incremental_tx(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    ticket: &ScanTicket,
) -> Result<()> {
    let emptied: Vec<String> = {
        let mut stmt = tx.prepare(
            "SELECT da.album_key FROM device_albums da \
             WHERE da.scope_key = ?1 AND da.is_deleted = 0 \
               AND NOT EXISTS ( \
                   SELECT 1 FROM device_album_memberships m \
                   JOIN local_sources ls ON ls.source_id = m.source_id \
                   WHERE m.album_key = da.album_key AND ls.availability = 0 \
               )",
        )?;
        let rows = stmt.query_map(params![ticket.scope_key], |row| row.get(0))?;
        rows.collect::<std::result::Result<Vec<_>, _>>()?
    };
    for album_key in emptied {
        let change_seq = seq.next();
        tx.execute(
            "UPDATE device_albums SET is_deleted = 1, change_seq = ?2 WHERE album_key = ?1",
            params![album_key, change_seq],
        )?;
        tx.execute(
            "DELETE FROM device_album_memberships WHERE album_key = ?1",
            params![album_key],
        )?;
    }

    let stale_epoch_albums: Vec<String> = {
        let mut stmt = tx.prepare(
            "SELECT album_key FROM device_albums \
             WHERE scope_key = ?1 AND is_deleted = 0 \
               AND verified_visibility_epoch != ?2",
        )?;
        let rows = stmt.query_map(params![ticket.scope_key, ticket.visibility_epoch], |row| {
            row.get(0)
        })?;
        rows.collect::<std::result::Result<Vec<_>, _>>()?
    };
    for album_key in stale_epoch_albums {
        let change_seq = seq.next();
        tx.execute(
            "UPDATE device_albums \
             SET verified_visibility_epoch = ?2, change_seq = ?3 \
             WHERE album_key = ?1",
            params![album_key, ticket.visibility_epoch, change_seq],
        )?;
    }
    Ok(())
}

fn rebuild_android_albums_tx(
    tx: &Transaction<'_>,
    seq: &mut SeqAlloc,
    ticket: &ScanTicket,
    provided_albums: &[ScannedAlbum],
) -> Result<()> {
    let provided_by_key: HashMap<&str, &ScannedAlbum> = provided_albums
        .iter()
        .map(|a| (a.album_key.as_str(), a))
        .collect();

    let rows: Vec<(i64, String, String)> = {
        let mut stmt = tx.prepare(
            "SELECT source_id, volume_name, relative_path \
             FROM local_sources \
             WHERE scope_key = ?1 AND library_epoch = ?2 \
               AND source_kind = 'media_store' \
               AND availability = 0 \
               AND volume_name IS NOT NULL AND relative_path IS NOT NULL",
        )?;
        let iter = stmt.query_map(params![ticket.scope_key, ticket.library_epoch], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?;
        iter.collect::<std::result::Result<Vec<_>, _>>()?
    };

    let mut grouped: HashMap<String, (String, Vec<i64>)> = HashMap::new();
    for (source_id, volume_name, relative_path) in rows {
        let key = format!("{volume_name}:{relative_path}");
        grouped
            .entry(key)
            .or_insert_with(|| (relative_path, Vec::new()))
            .1
            .push(source_id);
    }

    let mut memberships = AlbumMemberships::new(tx)?;
    for (album_key, (rel_path, members)) in &grouped {
        let provided = provided_by_key.get(album_key.as_str());
        let title = provided
            .map(|a| a.title.clone())
            .unwrap_or_else(|| derive_folder_title(rel_path));
        let bucket_id = provided.and_then(|a| a.bucket_id.as_deref());
        let album_changed = upsert_album_if_changed_tx(
            tx,
            seq,
            ticket,
            &AlbumUpsertFields {
                album_key,
                source_kind: SourceKind::MediaStore,
                title: &title,
                album_kind: "folder",
                relative_path: Some(rel_path),
                bucket_id,
                is_cloud_shared: false,
            },
        )?;
        let mut inserted_any = false;
        for &source_id in members {
            inserted_any |= memberships.record(album_key, source_id, ticket.scan_seq)?;
        }
        if inserted_any && !album_changed {
            bump_live_album_change_seq_tx(tx, seq, album_key)?;
        }
    }
    Ok(())
}

fn derive_folder_title(relative_path: &str) -> String {
    relative_path
        .trim_end_matches('/')
        .rsplit('/')
        .next()
        .filter(|segment| !segment.is_empty())
        .unwrap_or("Root")
        .to_owned()
}

fn map_visible_asset(row: &rusqlite::Row<'_>) -> rusqlite::Result<VisibleAsset> {
    let kind_str: String = row.get(4)?;
    let source_kind = SourceKind::parse(&kind_str)?;
    let locator = AssetLocator::from_columns(
        source_kind,
        row.get(5)?,
        row.get(6)?,
        row.get(7)?,
        row.get(8)?,
    )?;
    let cap_src: String = row.get(15)?;
    let disp_src: String = row.get(17)?;
    let mut pixel_w = row.get(18)?;
    let mut pixel_h = row.get(19)?;
    if source_kind == SourceKind::MediaStore
        && matches!(row.get::<_, Option<i32>>(30)?, Some(90 | 270))
    {
        std::mem::swap(&mut pixel_w, &mut pixel_h);
    }
    Ok(VisibleAsset {
        source_id: row.get(0)?,
        scope_key: row.get(1)?,
        library_epoch: row.get(2)?,
        visibility_epoch: row.get(3)?,
        locator,
        media_type: MediaType::from_i64(row.get(9)?)?,
        subtypes_mask: row.get(10)?,
        playback_style: PlaybackStyle::from_i64(row.get(11)?)?,
        is_favorite: row.get::<_, i64>(12)? != 0,
        is_drm: row.get::<_, i64>(13)? != 0,
        capture_time_us: row.get(14)?,
        capture_time_source: CaptureTimeSource::parse(&cap_src)?,
        display_time_us: row.get(16)?,
        display_time_source: DisplayTimeSource::parse(&disp_src)?,
        pixel_w,
        pixel_h,
        duration_ms: row.get(20)?,
        capture_fps_milli: row.get(21)?,
        display_name: row.get(22)?,
        relative_path: row.get(23)?,
        mime_type: row.get(24)?,
        revision_stamp: row.get(25)?,
        burst_id: row.get(26)?,
        represents_burst: row.get::<_, i64>(27)? != 0,
        has_adjustments: row.get::<_, i64>(28)? != 0,
        original_document_id: row.get(29)?,
    })
}

fn map_changed_source(row: &rusqlite::Row<'_>) -> rusqlite::Result<ChangedSource> {
    let kind_str: String = row.get(5)?;
    let source_kind = SourceKind::parse(&kind_str)?;
    let locator = AssetLocator::from_columns(
        source_kind,
        row.get(6)?,
        row.get(7)?,
        row.get(8)?,
        row.get(9)?,
    )?;
    let cap_src: String = row.get(16)?;
    let disp_src: String = row.get(18)?;
    let observation_gen: i64 = row.get(20)?;
    let hash_obs_gen: Option<i64> = row.get(21)?;
    let hashes_current = hash_obs_gen == Some(observation_gen);
    Ok(ChangedSource {
        source_id: row.get(0)?,
        change_seq: row.get(1)?,
        scope_key: row.get(2)?,
        library_epoch: row.get(3)?,
        verified_visibility_epoch: row.get(4)?,
        locator,
        media_type: MediaType::from_i64(row.get(10)?)?,
        subtypes_mask: row.get(11)?,
        playback_style: PlaybackStyle::from_i64(row.get(12)?)?,
        is_favorite: row.get::<_, i64>(13)? != 0,
        is_drm: row.get::<_, i64>(14)? != 0,
        capture_time_us: row.get(15)?,
        capture_time_source: CaptureTimeSource::parse(&cap_src)?,
        display_time_us: row.get(17)?,
        display_time_source: DisplayTimeSource::parse(&disp_src)?,
        availability: AssetAvailability::from_i64(row.get(19)?)?,
        observation_gen,
        hash_obs_gen,
        has_adjustments: row.get::<_, i64>(22)? != 0,
        burst_id: row.get(23)?,
        represents_burst: row.get::<_, i64>(24)? != 0,
        mime_type: row.get(25)?,
        capture_fps_milli: row.get(26)?,
        document_id: row.get(27)?,
        original_document_id: row.get(28)?,
        instance_id: row.get(29)?,
        revision_stamp: row.get(30)?,
        cloud_id: row.get(31)?,
        adjustment_hash: row.get(32)?,
        content_hash: if hashes_current { row.get(33)? } else { None },
        image_hash: if hashes_current { row.get(34)? } else { None },
        video_hash: if hashes_current { row.get(35)? } else { None },
    })
}

fn remove_sqlite_files(path: &Path) -> Result<()> {
    for suffix in ["", "-wal", "-shm"] {
        let candidate = if suffix.is_empty() {
            path.to_path_buf()
        } else {
            let mut os = path.as_os_str().to_os_string();
            os.push(suffix);
            os.into()
        };
        match fs::remove_file(&candidate) {
            Ok(()) => {}
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => {}
            Err(err) => return Err(err.into()),
        }
    }
    Ok(())
}
