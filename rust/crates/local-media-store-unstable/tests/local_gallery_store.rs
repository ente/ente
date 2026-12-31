use std::fs;

use ente_local_media_store_unstable::{
    AndroidIdentity, AndroidLiveIdentity, AssetAvailability, AssetLocator, CaptureTimeSource,
    DisplayTimeSource, Error, IosAlbumEvent, IosIncrementalBatch, LazyMetadataUpdate,
    LocalGalleryStore, MediaType, PlaybackStyle, SCHEMA_VERSION, ScanCompletionOutcome, ScanKind,
    ScannedAlbum, ScannedAsset, SourceKind, UnseenPolicy,
};
use tempfile::tempdir;

type TestResult = Result<(), Box<dyn std::error::Error>>;

fn photokit_id(locator: &AssetLocator) -> Option<&str> {
    match locator {
        AssetLocator::PhotoKit { local_id } => Some(local_id.as_str()),
        AssetLocator::MediaStore { .. } => None,
    }
}

fn ios_asset(id: &str, capture_us: i64, rev: &str) -> ScannedAsset {
    ScannedAsset {
        locator: AssetLocator::PhotoKit {
            local_id: id.to_owned(),
        },
        media_type: MediaType::Image,
        subtypes_mask: 0,
        playback_style: PlaybackStyle::Image,
        source_type: 1,
        is_icloud_shared: false,
        is_hidden: false,
        is_favorite: false,
        is_drm: false,
        capture_time_us: Some(capture_us),
        modified_at_us: Some(capture_us),
        added_at_us: None,
        pixel_w: Some(4032),
        pixel_h: Some(3024),
        orientation: None,
        duration_ms: None,
        capture_fps_milli: None,
        relative_path: None,
        mime_type: None,
        document_id: None,
        original_document_id: None,
        instance_id: None,
        revision_stamp: Some(rev.to_owned()),
        generation_modified: None,
        burst_id: None,
        represents_burst: false,
        has_adjustments: false,
        display_name: None,
        size_bytes: None,
        cloud_id: None,
        availability: AssetAvailability::Available,
    }
}

fn android_asset(
    identity: AndroidIdentity,
    rel_path: &str,
    name: &str,
    size: i64,
    date_taken_us: Option<i64>,
    date_added_us: i64,
) -> ScannedAsset {
    let gen_mod = identity.generation_added;
    ScannedAsset {
        locator: AssetLocator::MediaStore { identity },
        media_type: MediaType::Image,
        subtypes_mask: 0,
        playback_style: PlaybackStyle::Unknown,
        source_type: 0,
        is_icloud_shared: false,
        is_hidden: false,
        is_favorite: false,
        is_drm: false,
        capture_time_us: date_taken_us,
        modified_at_us: Some(date_added_us),
        added_at_us: Some(date_added_us),
        pixel_w: Some(4000),
        pixel_h: Some(3000),
        orientation: Some(0),
        duration_ms: None,
        capture_fps_milli: None,
        relative_path: Some(rel_path.to_owned()),
        mime_type: Some("image/jpeg".to_owned()),
        document_id: None,
        original_document_id: None,
        instance_id: None,
        revision_stamp: None,
        generation_modified: Some(gen_mod),
        burst_id: None,
        represents_burst: false,
        has_adjustments: false,
        display_name: Some(name.to_owned()),
        size_bytes: Some(size),
        cloud_id: None,
        availability: AssetAvailability::Available,
    }
}

fn album_snapshot(name: &str, members: &[&str]) -> [IosAlbumEvent; 3] {
    [
        IosAlbumEvent::AlbumBegin {
            album: ScannedAlbum {
                album_key: name.to_owned(),
                source_kind: SourceKind::PhotoKit,
                title: name.to_owned(),
                album_kind: "user".to_owned(),
                relative_path: None,
                bucket_id: None,
                is_cloud_shared: false,
            },
        },
        IosAlbumEvent::AlbumMembersChunk {
            album_key: name.to_owned(),
            ios_local_ids: members.iter().map(|id| (*id).to_owned()).collect(),
        },
        IosAlbumEvent::AlbumEnd {
            album_key: name.to_owned(),
        },
    ]
}

fn completed(version: Option<&str>) -> ScanCompletionOutcome {
    ScanCompletionOutcome::FullCompleted {
        checkpoint_blob: vec![1],
        unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
        media_store_version: version.map(str::to_owned),
        android_albums: vec![],
        completed_at_us: 1000,
    }
}

#[test]
fn ios_full_scan_mid_crash_and_recorded_json_fixture() -> TestResult {
    let dir = tempdir()?;
    let db_path = dir.path().join("local_gallery.db");
    let store = LocalGalleryStore::open(&db_path)?;

    let fixture_json = serde_json::to_string(&vec![
        ios_asset("IOS-A", 1_700_000_000_000_000, "100:0:4032x3024:image:0"),
        ios_asset("IOS-B", 1_700_000_100_000_000, "200:0:4032x3024:image:0"),
    ])?;
    let batch1: Vec<ScannedAsset> = serde_json::from_str(&fixture_json)?;

    let t1 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "scan-1",
        ScanKind::Full,
        None,
        1000,
    )?;
    store.apply_asset_batch(&t1, &batch1)?;
    for event in album_snapshot("Recents", &["IOS-A", "IOS-B"]) {
        store.apply_ios_album_event(&t1, &event)?;
    }
    let r1 = store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"tok-1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 2000,
        },
    )?;
    assert!(r1.checkpoint_advanced);
    assert_eq!(r1.unseen_marked, 0);

    let t2 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "scan-2",
        ScanKind::Full,
        None,
        3000,
    )?;
    store.apply_asset_batch(&t2, &batch1[..1])?;
    drop(store);

    let reopened = LocalGalleryStore::open(&db_path)?;
    let state = reopened
        .scope_state("ios:main")?
        .ok_or("missing scope state")?;
    assert_eq!(state.source_kind, SourceKind::PhotoKit);
    assert_eq!(state.checkpoint_blob.as_deref(), Some(b"tok-1".as_slice()));
    let visible = reopened.query_visible_page(Some("ios:main"), None, 10)?;
    assert_eq!(visible.items.len(), 2);
    let albums = reopened.list_albums(Some("ios:main"))?;
    assert_eq!(albums.len(), 1);
    assert_eq!(albums[0].visible_count, 2);

    let restart = reopened.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "scan-2",
        ScanKind::Full,
        None,
        3000,
    )?;
    assert!(restart.scan_seq > t2.scan_seq);
    let mut wrong_kind = restart.clone();
    wrong_kind.kind = ScanKind::Incremental;
    for stale in [t2, wrong_kind] {
        assert!(matches!(
            reopened.apply_asset_batch(&stale, &batch1),
            Err(Error::StaleScan { .. })
        ));
        assert!(matches!(
            reopened.complete_scan(&stale, &completed(None)),
            Err(Error::StaleScan { .. })
        ));
    }
    reopened.apply_asset_batch(&restart, &batch1[1..])?;
    let report = reopened.complete_scan(&restart, &completed(None))?;
    assert_eq!(report.unseen_marked, 1);
    let page = reopened.query_visible_page(None, None, 5)?;
    assert_eq!(photokit_id(&page.items[0].locator), Some("IOS-B"));
    Ok(())
}

#[test]
fn ios_restated_album_replaces_its_snapshot_and_covers_follow_display_time() -> TestResult {
    let store = LocalGalleryStore::from_connection(rusqlite::Connection::open_in_memory()?)?;
    let begin = |kind| store.begin_scan("ios:main", SourceKind::PhotoKit, "scan", kind, None, 10);
    let full = begin(ScanKind::Full)?;
    store.apply_asset_batch(&full, &[ios_asset("a", 10, "r1"), ios_asset("b", 20, "r1")])?;
    store.complete_scan(&full, &completed(None))?;
    let ticket = begin(ScanKind::Incremental)?;
    for (album, members) in [("A", &["a", "b"][..]), ("B", &["a", "b"]), ("A", &["a"])] {
        for event in album_snapshot(album, members) {
            store.apply_ios_album_event(&ticket, &event)?;
        }
    }
    let initial = store.list_albums(None)?;
    assert_eq!(initial[0].visible_count, 1);
    assert_eq!(initial[1].visible_count, 2);
    assert_ne!(initial[0].cover_source_id, initial[1].cover_source_id);
    let store_id = store.identity().store_id;
    let before = store.changes_since(&store_id, 0, 100)?.next_change_seq;
    store.apply_asset_batch(&ticket, &[ios_asset("a", 30, "r2")])?;
    let reorder = store.changes_since(&store_id, before, 100)?;
    assert_eq!(reorder.albums.len(), 2);
    let updated = store.list_albums(Some("ios:main"))?;
    assert_eq!(updated[1].cover_source_id, initial[0].cover_source_id);
    let complete = store.query_visible_page(None, None, u32::MAX)?;
    assert_eq!(complete.items.len(), 2);
    assert_eq!(
        Some(complete.items[0].source_id),
        updated[1].cover_source_id
    );

    let mut cursor = reorder.next_change_seq;
    for (members, changed) in [
        (&["a"][..], true),
        (&["a"], false),
        (&["b"], true),
        (&["a", "b"], true),
    ] {
        for event in album_snapshot("B", members) {
            store.apply_ios_album_event(&ticket, &event)?;
        }
        let delta = store.changes_since(&store_id, cursor, 100)?;
        assert!(delta.sources.is_empty());
        assert_eq!(delta.albums.len(), usize::from(changed));
        if changed {
            assert_eq!(delta.albums[0].album_key, "B");
        }
        cursor = delta.next_change_seq;
    }
    Ok(())
}

#[test]
fn permission_narrowed_quarantines_assets_and_albums_immediately() -> TestResult {
    let dir = tempdir()?;
    let store = LocalGalleryStore::open(dir.path().join("local_gallery.db"))?;

    let t1 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "scan-1",
        ScanKind::Full,
        None,
        1000,
    )?;
    store.apply_asset_batch(
        &t1,
        &[
            ios_asset("IOS-A", 1_700_000_000_000_000, "r1"),
            ios_asset("IOS-B", 1_700_000_100_000_000, "r1"),
        ],
    )?;
    for event in album_snapshot("Private Trip", &["IOS-A", "IOS-B"]) {
        store.apply_ios_album_event(&t1, &event)?;
    }
    store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"tok-1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 2000,
        },
    )?;

    let initial = store.query_visible_page(Some("ios:main"), None, 10)?;
    assert_eq!(initial.items.len(), 2);
    assert_eq!(store.list_albums(Some("ios:main"))?.len(), 1);
    let item_b = initial
        .items
        .iter()
        .find(|i| photokit_id(&i.locator) == Some("IOS-B"))
        .ok_or("missing IOS-B")?
        .clone();
    assert!(store.check_asset_visible(item_b.source_id, item_b.visibility_epoch)?);

    let store_id = store.identity().store_id;
    let drained_cursor = store.changes_since(&store_id, 0, 100)?.max_change_seq;

    let t2 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "scan-2",
        ScanKind::Full,
        None,
        3000,
    )?;
    store.apply_asset_batch(
        &t2,
        &[
            ios_asset("IOS-A", 1_700_000_000_000_000, "r1"),
            ios_asset("IOS-B", 1_700_000_100_000_000, "r1"),
        ],
    )?;
    let inv = store.complete_scan(
        &t2,
        &ScanCompletionOutcome::InvalidatedPermissionOrVisibility {
            completed_at_us: 4000,
        },
    )?;
    assert!(inv.evict_previews);
    assert!(!inv.checkpoint_advanced);
    assert_eq!(inv.visibility_epoch, item_b.visibility_epoch + 1);

    let inv_delta = store.changes_since(&store_id, drained_cursor, 100)?;
    assert!(inv_delta.max_change_seq > drained_cursor);
    assert!(inv_delta.sources.is_empty());
    assert!(inv_delta.albums.is_empty());
    assert_eq!(inv_delta.scopes.len(), 1);
    assert_eq!(inv_delta.scopes[0].scope_key, "ios:main");
    assert_eq!(inv_delta.scopes[0].visibility_epoch, inv.visibility_epoch);
    assert!(!inv_delta.scopes[0].is_visible);

    assert!(
        store
            .query_visible_page(Some("ios:main"), None, 10)?
            .items
            .is_empty()
    );
    assert!(store.list_albums(Some("ios:main"))?.is_empty());
    assert!(store.list_albums(None)?.is_empty());
    assert!(!store.check_asset_visible(item_b.source_id, item_b.visibility_epoch)?);
    assert!(!store.check_asset_visible(item_b.source_id, inv.visibility_epoch)?);
    let st = store.scope_state("ios:main")?.ok_or("missing scope")?;
    assert!(st.checkpoint_blob.is_none());
    assert!(matches!(
        store.begin_scan(
            "ios:main",
            SourceKind::PhotoKit,
            "inc",
            ScanKind::Incremental,
            None,
            4100
        ),
        Err(Error::StaleScan { .. })
    ));
    let changes = store.changes_since(&store_id, 0, 100)?;
    let b_row = changes
        .sources
        .iter()
        .find(|s| s.source_id == item_b.source_id)
        .ok_or("missing B source")?;
    assert_ne!(b_row.availability, AssetAvailability::DeletedOrHidden);
    assert!(matches!(
        store.apply_asset_batch(&t2, &[ios_asset("IOS-B", 1_700_000_100_000_000, "r1")]),
        Err(Error::StaleScan { .. })
    ));

    let t3 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "scan-3",
        ScanKind::Full,
        None,
        5000,
    )?;
    assert_eq!(t3.visibility_epoch, inv.visibility_epoch);
    store.apply_asset_batch(&t3, &[ios_asset("IOS-A", 1_700_000_000_000_000, "r1")])?;
    assert!(store.query_visible_page(None, None, 5)?.items.is_empty());
    let mid_scan = store.changes_since(&store_id, inv_delta.next_change_seq, 100)?;
    assert!(mid_scan.scopes.is_empty());
    assert_eq!(mid_scan.sources.len(), 1);
    let r3 = store.complete_scan(
        &t3,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"tok-limited".to_vec(),
            unseen_policy: UnseenPolicy::MarkAccessLost,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 6000,
        },
    )?;
    assert_eq!(r3.unseen_marked, 1);

    let reactivated = store.changes_since(&store_id, mid_scan.next_change_seq, 100)?;
    assert_eq!(reactivated.scopes.len(), 1);
    assert_eq!(reactivated.scopes[0].visibility_epoch, inv.visibility_epoch);
    assert!(reactivated.scopes[0].is_visible);

    let after = store.query_visible_page(Some("ios:main"), None, 10)?;
    assert_eq!(after.items.len(), 1);
    assert_eq!(photokit_id(&after.items[0].locator), Some("IOS-A"));
    let changes2 = store.changes_since(&store_id, 0, 100)?;
    let b_after = changes2
        .sources
        .iter()
        .find(|s| s.source_id == item_b.source_id)
        .ok_or("missing B after")?;
    assert_eq!(b_after.availability, AssetAvailability::LimitedUnseen);

    let t4 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "scan-4",
        ScanKind::Full,
        None,
        7000,
    )?;
    let rep = store.apply_asset_batch(
        &t4,
        &[
            ios_asset("IOS-A", 1_700_000_000_000_000, "r1"),
            ios_asset("IOS-B", 1_700_000_100_000_000, "r1"),
        ],
    )?;
    assert_eq!(rep.revived, 1);
    store.complete_scan(
        &t4,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"tok-full-2".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 8000,
        },
    )?;
    let revived_page = store.query_visible_page(Some("ios:main"), None, 10)?;
    let revived_b = revived_page
        .items
        .iter()
        .find(|i| photokit_id(&i.locator) == Some("IOS-B"))
        .ok_or("missing revived B")?;
    assert_eq!(revived_b.source_id, item_b.source_id);

    let t5 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "scan-5",
        ScanKind::Incremental,
        None,
        8500,
    )?;
    let narrowed_epoch =
        store.notify_permission_narrowed("ios:main", SourceKind::PhotoKit, 8600)?;
    assert_eq!(narrowed_epoch, inv.visibility_epoch + 1);
    assert!(matches!(
        store.apply_asset_batch(&t5, &[ios_asset("IOS-A", 1_700_000_000_000_000, "r1")]),
        Err(Error::StaleScan { .. })
    ));
    Ok(())
}

#[test]
fn ios_incremental_lazy_metadata_and_capture_time_update_same_stamp() -> TestResult {
    let dir = tempdir()?;
    let store = LocalGalleryStore::open(dir.path().join("local_gallery.db"))?;

    let t1 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "s1",
        ScanKind::Full,
        None,
        100,
    )?;
    store.apply_asset_batch(&t1, &[ios_asset("IOS-1", 10_000, "same-stamp")])?;
    store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"c1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 200,
        },
    )?;

    let page = store.query_visible_page(Some("ios:main"), None, 10)?;
    let sid = page.items[0].source_id;

    assert!(matches!(
        store.update_lazy_metadata(
            sid,
            None,
            &LazyMetadataUpdate {
                content_hash: Some("hash64".to_owned()),
                ..LazyMetadataUpdate::default()
            }
        ),
        Err(Error::InvalidArgument(_))
    ));

    assert!(store.update_lazy_metadata(
        sid,
        Some(1),
        &LazyMetadataUpdate {
            display_name: Some("IMG_0001.HEIC".to_owned()),
            size_bytes: Some(2_500_000),
            cloud_id: Some("CLOUD-XYZ".to_owned()),
            content_hash: Some("hash64".to_owned()),
            ..LazyMetadataUpdate::default()
        },
    )?);

    let t2 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "s2",
        ScanKind::Incremental,
        None,
        300,
    )?;
    let mut updated_capture = ios_asset("IOS-1", 10_000, "same-stamp");
    updated_capture.capture_time_us = Some(99_000);
    let inc = IosIncrementalBatch {
        upserted_assets: vec![updated_capture],
        deleted_asset_ids: vec![],
        unavailable_asset_ids: vec![],
        album_events: vec![],
        deleted_album_keys: vec![],
    };
    store.apply_ios_incremental_batch(&t2, &inc)?;
    assert_eq!(
        store
            .scope_state("ios:main")?
            .ok_or("missing scope")?
            .checkpoint_blob
            .as_deref(),
        Some(b"c1".as_slice())
    );
    store.complete_scan(
        &t2,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: b"c2".to_vec(),
            media_store_version: None,
            completed_at_us: 400,
        },
    )?;

    let after = store.query_visible_page(Some("ios:main"), None, 10)?;
    assert_eq!(after.items[0].capture_time_us, Some(99_000));
    assert_eq!(
        after.items[0].display_name.as_deref(),
        Some("IMG_0001.HEIC")
    );
    let ch = store.changes_since(&store.identity().store_id, 0, 10)?;
    assert_eq!(ch.sources[0].cloud_id.as_deref(), Some("CLOUD-XYZ"));
    assert_eq!(ch.sources[0].content_hash.as_deref(), Some("hash64"));
    assert_eq!(ch.sources[0].hash_obs_gen, Some(1));
    Ok(())
}

#[test]
fn android_offline_version_reset_and_identity_sweep() -> TestResult {
    let dir = tempdir()?;
    let store = LocalGalleryStore::open(dir.path().join("local_gallery.db"))?;

    let t1 = store.begin_scan(
        "external_primary",
        SourceKind::MediaStore,
        "and-1",
        ScanKind::Full,
        Some("ms-v1"),
        1000,
    )?;
    store.apply_asset_batch(
        &t1,
        &[
            android_asset(
                AndroidIdentity {
                    volume_name: "external_primary".to_owned(),
                    media_store_id: 10,
                    generation_added: 100,
                },
                "DCIM/Camera/",
                "PXL_10.jpg",
                1_234_567,
                Some(1_700_000_000_000_000),
                1_700_000_000_000_000,
            ),
            android_asset(
                AndroidIdentity {
                    volume_name: "external_primary".to_owned(),
                    media_store_id: 20,
                    generation_added: 101,
                },
                "Pictures/Imports/",
                "OLD_2019.jpg",
                987_654,
                None,
                1_766_000_000_000_000,
            ),
        ],
    )?;
    store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"and-cp-1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: Some("ms-v1".to_owned()),
            android_albums: vec![ScannedAlbum {
                album_key: "external_primary:DCIM/Camera/".to_owned(),
                source_kind: SourceKind::MediaStore,
                title: "Camera".to_owned(),
                album_kind: "folder".to_owned(),
                relative_path: Some("DCIM/Camera/".to_owned()),
                bucket_id: Some("123".to_owned()),
                is_cloud_shared: false,
            }],
            completed_at_us: 2000,
        },
    )?;

    let scopes = store.list_scopes()?;
    assert_eq!(scopes.len(), 1);
    assert_eq!(scopes[0].scope_key, "external_primary");
    assert_eq!(scopes[0].source_kind, SourceKind::MediaStore);

    let albums = store.list_albums(Some("external_primary"))?;
    assert_eq!(albums.len(), 2);
    assert!(
        albums
            .iter()
            .any(|a| a.title == "Camera" && a.visible_count == 1)
    );
    assert!(
        albums
            .iter()
            .any(|a| a.title == "Imports" && a.visible_count == 1)
    );

    let page = store.query_visible_page(Some("external_primary"), None, 10)?;
    let old_2019 = page
        .items
        .iter()
        .find(|i| i.display_name.as_deref() == Some("OLD_2019.jpg"))
        .ok_or("missing OLD_2019")?
        .clone();
    let pxl_10 = page
        .items
        .iter()
        .find(|i| i.display_name.as_deref() == Some("PXL_10.jpg"))
        .ok_or("missing PXL_10")?
        .clone();
    assert_eq!(old_2019.capture_time_us, None);
    assert_eq!(old_2019.capture_time_source, CaptureTimeSource::None);

    let real_2019_us = 1_550_000_000_000_000;
    let store_id = store.identity().store_id;
    let before = store.changes_since(&store_id, 0, 50)?.next_change_seq;
    assert!(store.update_exif_capture_time(old_2019.source_id, real_2019_us)?);
    let hydrated = store.changes_since(&store_id, before, 50)?;
    assert_eq!(hydrated.albums.len(), 1);
    assert_eq!(
        hydrated.albums[0].album_key,
        "external_primary:Pictures/Imports/"
    );

    assert!(!store.update_exif_capture_time(pxl_10.source_id, real_2019_us)?);
    assert!(store.update_lazy_metadata(
        old_2019.source_id,
        Some(1),
        &LazyMetadataUpdate {
            content_hash: Some("old-proof".into()),
            ..Default::default()
        }
    )?);
    let t_off = store.begin_scan(
        "external_primary",
        SourceKind::MediaStore,
        "and-off",
        ScanKind::Incremental,
        Some("ms-v1"),
        2500,
    )?;
    let offline = store.complete_scan(
        &t_off,
        &ScanCompletionOutcome::InvalidatedTransient {
            volume_offline: true,
            completed_at_us: 2600,
        },
    )?;
    assert!(offline.evict_previews);
    assert!(store.list_albums(None)?.is_empty());
    assert!(
        store
            .scope_state("external_primary")?
            .ok_or("missing volume")?
            .checkpoint_blob
            .is_none()
    );
    let ch_off = store.changes_since(&store.identity().store_id, 0, 50)?;
    assert!(
        ch_off
            .sources
            .iter()
            .all(|s| s.availability == AssetAvailability::VolumeOffline)
    );
    assert_eq!(ch_off.scopes.len(), 1);
    assert!(!ch_off.scopes[0].is_visible);

    let t_v2 = store.begin_scan(
        "external_primary",
        SourceKind::MediaStore,
        "and-v2",
        ScanKind::Full,
        Some("ms-v2"),
        3000,
    )?;
    assert!(t_v2.media_store_version_changed);
    let ch_v2_start = store.changes_since(&store.identity().store_id, ch_off.max_change_seq, 50)?;
    assert_eq!(ch_v2_start.scopes.len(), 1);
    assert_eq!(ch_v2_start.scopes[0].library_epoch, t_v2.library_epoch);
    assert_eq!(
        ch_v2_start.scopes[0].visibility_epoch,
        t_v2.visibility_epoch
    );
    assert!(!ch_v2_start.scopes[0].is_visible);
    let rep_v2 = store.apply_asset_batch(
        &t_v2,
        &[
            android_asset(
                AndroidIdentity {
                    volume_name: "external_primary".to_owned(),
                    media_store_id: 110,
                    generation_added: 500,
                },
                "DCIM/Camera/",
                "PXL_10.jpg",
                1_234_567,
                Some(1_700_000_000_000_000),
                1_700_000_000_000_000,
            ),
            android_asset(
                AndroidIdentity {
                    volume_name: "external_primary".to_owned(),
                    media_store_id: 20,
                    generation_added: 101,
                },
                "Pictures/Imports/",
                "OLD_2019.jpg",
                987_654,
                None,
                1_766_000_000_000_000,
            ),
        ],
    )?;
    assert_eq!(rep_v2.revived, 0);
    assert_eq!(t_v2.library_epoch, t1.library_epoch + 1);
    assert!(!store.update_exif_capture_time(old_2019.source_id, real_2019_us)?);
    assert!(store.query_visible_page(None, None, 2)?.items.is_empty());
    store.complete_scan(
        &t_v2,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"and-cp-v2".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: Some("ms-v2".to_owned()),
            android_albums: vec![],
            completed_at_us: 3500,
        },
    )?;

    let page_v2 = store.query_visible_page(Some("external_primary"), None, 10)?;
    assert_eq!(page_v2.items.len(), 2);
    let new_10 = page_v2
        .items
        .iter()
        .find(|i| i.display_name.as_deref() == Some("PXL_10.jpg"))
        .ok_or("missing PXL_10")?;
    assert_ne!(new_10.source_id, pxl_10.source_id);
    let new_2019 = page_v2
        .items
        .iter()
        .find(|i| i.display_name.as_deref() == Some("OLD_2019.jpg"))
        .ok_or("missing OLD_2019")?;
    assert_ne!(new_2019.source_id, old_2019.source_id);
    assert_eq!(new_2019.capture_time_us, None);
    assert_eq!(new_2019.capture_time_source, CaptureTimeSource::None);
    assert_eq!(new_2019.revision_stamp.as_deref(), Some("101"));
    let reset = store.changes_since(&store.identity().store_id, 0, 50)?;
    assert!(reset.sources.iter().all(|s| s.content_hash.is_none()));
    assert!(
        reset
            .sources
            .iter()
            .filter(|s| s.library_epoch == t1.library_epoch)
            .all(|s| s.availability == AssetAvailability::DeletedOrHidden)
    );

    let seq_before_sweep = store
        .changes_since(&store.identity().store_id, 0, 100)?
        .max_change_seq;
    let t_sweep = store.begin_scan(
        "external_primary",
        SourceKind::MediaStore,
        "and-sweep",
        ScanKind::IdentitySweep,
        Some("ms-v2"),
        4000,
    )?;
    let deleted = store.apply_android_identity_sweep_page(
        &t_sweep,
        0,
        None,
        &[AndroidLiveIdentity {
            media_store_id: 110,
            generation_added: 500,
        }],
    )?;
    assert_eq!(deleted, 1);
    assert_eq!(store.query_visible_page(None, None, 10)?.items.len(), 2);
    assert_eq!(store.list_albums(None)?.len(), 2);
    let sweep = store.complete_scan(
        &t_sweep,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: b"and-cp-v2".to_vec(),
            media_store_version: Some("ms-v2".to_owned()),
            completed_at_us: 4100,
        },
    )?;

    let page_after_sweep = store.query_visible_page(Some("external_primary"), None, 10)?;
    assert_eq!(page_after_sweep.items.len(), 1);
    assert_eq!(sweep.unseen_marked, 1);
    assert_eq!(page_after_sweep.items[0].source_id, new_10.source_id);
    let albums_after = store.list_albums(Some("external_primary"))?;
    assert_eq!(albums_after.len(), 1);
    assert_eq!(albums_after[0].title, "Camera");

    let sweep_delta = store.changes_since(&store.identity().store_id, seq_before_sweep, 50)?;
    assert_eq!(sweep_delta.albums.len(), 1);
    assert_eq!(
        sweep_delta.albums[0].album_key,
        "external_primary:Pictures/Imports/"
    );
    assert!(sweep_delta.albums[0].is_deleted);
    Ok(())
}

#[test]
fn android_sweep_only_commits_eligible_removals_for_a_valid_checkpoint() -> TestResult {
    let store = LocalGalleryStore::from_connection(rusqlite::Connection::open_in_memory()?)?;
    let begin = |kind| store.begin_scan("sd", SourceKind::MediaStore, "scan", kind, Some("v1"), 10);
    let full = begin(ScanKind::Full)?;
    let states = [
        AssetAvailability::Available,
        AssetAvailability::PendingOnDevice,
        AssetAvailability::TrashedOnDevice,
        AssetAvailability::VolumeOffline,
        AssetAvailability::LimitedUnseen,
        AssetAvailability::DeletedOrHidden,
        AssetAvailability::Available,
    ];
    for (index, availability) in states.into_iter().enumerate() {
        let mut asset = android_asset(
            AndroidIdentity {
                volume_name: "sd".into(),
                media_store_id: index as i64 + 1,
                generation_added: 1,
            },
            "DCIM/",
            "IMG.jpg",
            123,
            Some(10),
            10,
        );
        asset.availability = availability;
        store.apply_asset_batch(&full, &[asset])?;
    }
    store.complete_scan(&full, &completed(Some("v1")))?;
    let store_id = store.identity().store_id;
    let cursor = store.changes_since(&store_id, 0, 50)?.next_change_seq;
    let sweep = begin(ScanKind::IdentitySweep)?;
    let checkpoint = |version: &str| ScanCompletionOutcome::IncrementalApplied {
        checkpoint_blob: vec![2],
        media_store_version: Some(version.into()),
        completed_at_us: 20,
    };
    assert_eq!(
        store.apply_android_identity_sweep_page(&sweep, 0, Some(2), &[])?,
        2
    );
    assert_eq!(
        store.apply_android_identity_sweep_page(&sweep, 2, None, &[])?,
        2
    );
    assert!(matches!(
        store.complete_scan(&sweep, &checkpoint("v2")),
        Err(Error::StaleScan { .. })
    ));
    assert_eq!(
        store
            .scope_state("sd")?
            .ok_or("missing sd")?
            .checkpoint_blob,
        Some(vec![1])
    );
    assert_eq!(store.list_albums(None)?[0].visible_count, 2);
    store.complete_scan(
        &sweep,
        &ScanCompletionOutcome::InvalidatedTransient {
            volume_offline: false,
            completed_at_us: 20,
        },
    )?;
    let next = begin(ScanKind::IdentitySweep)?;
    assert_eq!(
        store.apply_android_identity_sweep_page(&next, 1, None, &[])?,
        3
    );
    let report = store.complete_scan(&next, &checkpoint("v1"))?;
    assert_eq!(report.unseen_marked, 3);
    assert_eq!(store.list_albums(None)?[0].visible_count, 1);
    let delta = store.changes_since(&store_id, cursor, 50)?;
    assert_eq!(delta.albums.len(), 1);
    assert_eq!(delta.albums[0].album_key, "sd:DCIM/");
    assert!(!delta.albums[0].is_deleted);
    Ok(())
}

#[test]
fn access_loss_requires_full_restore_with_stable_first_seen() -> TestResult {
    let store = LocalGalleryStore::from_connection(rusqlite::Connection::open_in_memory()?)?;
    let begin = |kind, now_us| {
        store.begin_scan("ios:main", SourceKind::PhotoKit, "scan", kind, None, now_us)
    };
    let mut undated = ios_asset("undated", 500, "r1");
    undated.capture_time_us = None;
    undated.modified_at_us = None;
    let mut modified_only = ios_asset("modified", 500, "r1");
    modified_only.capture_time_us = None;
    modified_only.modified_at_us = Some(400);
    modified_only.added_at_us = Some(300);
    let mut added_only = ios_asset("added", 500, "r1");
    added_only.capture_time_us = None;
    added_only.modified_at_us = None;
    added_only.added_at_us = Some(250);
    let mut pre_epoch = ios_asset("pre_epoch", -1_000_000, "r1");
    pre_epoch.modified_at_us = Some(400);

    let full = begin(ScanKind::Full, 500)?;
    store.apply_asset_batch(
        &full,
        &[
            undated.clone(),
            modified_only,
            added_only.clone(),
            pre_epoch.clone(),
        ],
    )?;
    store.complete_scan(&full, &completed(None))?;

    let items = store.query_visible_page(None, None, 10)?.items;
    let find = |id: &str| {
        items
            .iter()
            .find(|item| photokit_id(&item.locator) == Some(id))
            .ok_or("missing asset")
    };
    let first = find("undated")?.clone();
    assert_eq!(first.display_time_us, 500);
    assert_eq!(first.display_time_source, DisplayTimeSource::FirstSeen);
    assert_eq!(first.capture_time_source, CaptureTimeSource::None);
    assert_eq!(find("modified")?.display_time_us, 400);
    assert_eq!(
        find("modified")?.display_time_source,
        DisplayTimeSource::Modified
    );
    let added_item = find("added")?.clone();
    assert_eq!(added_item.display_time_us, 250);
    assert_eq!(added_item.display_time_source, DisplayTimeSource::Added);
    assert_eq!(find("pre_epoch")?.display_time_us, -1_000_000);
    assert_eq!(
        find("pre_epoch")?.display_time_source,
        DisplayTimeSource::Capture
    );
    assert_eq!(
        find("pre_epoch")?.capture_time_source,
        CaptureTimeSource::OsCapture
    );

    assert!(store.update_exif_capture_time(added_item.source_id, 123)?);
    let update = begin(ScanKind::Incremental, 600)?;
    undated.is_favorite = true;
    added_only.is_favorite = true;
    pre_epoch.capture_time_us = None;
    store.apply_asset_batch(&update, &[undated.clone(), added_only.clone(), pre_epoch])?;
    let after_update = store.query_visible_page(None, None, 10)?.items;
    let dropped = after_update
        .iter()
        .find(|item| photokit_id(&item.locator) == Some("pre_epoch"))
        .ok_or("missing pre_epoch")?;
    assert_eq!(dropped.capture_time_us, None);
    assert_eq!(dropped.capture_time_source, CaptureTimeSource::None);
    assert_eq!(dropped.display_time_us, 400);
    assert_eq!(dropped.display_time_source, DisplayTimeSource::Modified);
    assert!(store.update_exif_capture_time(dropped.source_id, 150)?);

    let updated_undated = after_update
        .iter()
        .find(|item| item.source_id == first.source_id)
        .ok_or("missing undated")?;
    assert_eq!(updated_undated.display_time_us, 500);
    let updated_added = after_update
        .iter()
        .find(|item| item.source_id == added_item.source_id)
        .ok_or("missing added")?;
    assert_eq!(updated_added.capture_time_us, Some(123));
    assert_eq!(
        updated_added.capture_time_source,
        CaptureTimeSource::ExifDto
    );
    assert_eq!(updated_added.display_time_us, 123);
    assert_eq!(
        updated_added.display_time_source,
        DisplayTimeSource::Capture
    );

    added_only.revision_stamp = Some("r2".into());
    store.apply_asset_batch(&update, &[added_only])?;
    let edited = store.query_visible_page(None, None, 10)?;
    let item = edited
        .items
        .iter()
        .find(|a| a.source_id == added_item.source_id)
        .ok_or("missing edited photo")?;
    assert_eq!(item.capture_time_us, None);
    assert_eq!(item.display_time_us, 250);
    assert_eq!(item.display_time_source, DisplayTimeSource::Added);

    store.complete_scan(
        &update,
        &ScanCompletionOutcome::AccessLost {
            completed_at_us: 650,
        },
    )?;
    assert!(matches!(
        begin(ScanKind::Incremental, 660),
        Err(Error::StaleScan { .. })
    ));
    let restore = begin(ScanKind::Full, 700)?;
    assert_eq!(store.apply_asset_batch(&restore, &[undated])?.revived, 1);
    assert!(!store.check_asset_visible(first.source_id, restore.visibility_epoch)?);
    store.complete_scan(&restore, &completed(None))?;
    let revived = store.query_visible_page(None, None, 1)?.items.remove(0);
    assert_eq!(revived.source_id, first.source_id);
    assert_eq!(revived.display_time_us, first.display_time_us);
    assert!(!store.check_asset_visible(first.source_id, first.visibility_epoch)?);
    Ok(())
}

#[test]
fn store_id_reset_rollback_detection_and_keyset_pagination() -> TestResult {
    let dir = tempdir()?;
    let db_path = dir.path().join("local_gallery.db");
    let backup_path = dir.path().join("local_gallery.backup.db");

    let store = LocalGalleryStore::open(&db_path)?;
    let id1 = store.identity();
    assert_eq!(id1.schema_version, SCHEMA_VERSION);

    let t1 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "s1",
        ScanKind::Full,
        None,
        100,
    )?;
    store.apply_asset_batch(
        &t1,
        &[
            ios_asset("A", 5000, "r1"),
            ios_asset("B", 5000, "r1"),
            ios_asset("C", 5000, "r1"),
        ],
    )?;
    store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"c1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 200,
        },
    )?;

    let p1 = store.query_visible_page(Some("ios:main"), None, 2)?;
    assert_eq!(p1.items.len(), 2);
    assert!(p1.next_cursor.is_some());
    let p2 = store.query_visible_page(Some("ios:main"), p1.next_cursor, 2)?;
    assert_eq!(p2.items.len(), 1);
    assert!(p2.next_cursor.is_none());
    let mut seen_ids: Vec<i64> = p1
        .items
        .iter()
        .chain(p2.items.iter())
        .map(|i| i.source_id)
        .collect();
    seen_ids.sort_unstable();
    seen_ids.dedup();
    assert_eq!(seen_ids.len(), 3);

    drop(store);
    fs::copy(&db_path, &backup_path)?;

    let store2 = LocalGalleryStore::open(&db_path)?;
    let t2 = store2.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "s2",
        ScanKind::Incremental,
        None,
        300,
    )?;
    store2.apply_asset_batch(&t2, &[ios_asset("D", 6000, "r1")])?;
    store2.complete_scan(
        &t2,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: b"c2".to_vec(),
            media_store_version: None,
            completed_at_us: 400,
        },
    )?;
    let advanced = store2.changes_since(&id1.store_id, 0, 100)?;
    let high_cursor = advanced.max_change_seq;
    drop(store2);

    let rolled_back = LocalGalleryStore::open(&backup_path)?;
    assert!(matches!(
        rolled_back.changes_since(&id1.store_id, high_cursor, 100),
        Err(Error::CursorAheadOfStore { .. })
    ));

    fs::remove_file(&db_path)?;
    let recreated = LocalGalleryStore::open_or_reset(&db_path)?;
    assert_ne!(recreated.identity().store_id, id1.store_id);
    assert!(matches!(
        recreated.changes_since(&id1.store_id, 0, 100),
        Err(Error::StoreIdMismatch { .. })
    ));
    Ok(())
}

#[test]
fn ios_incremental_changes_preserve_hashes_only_for_the_same_revision() -> TestResult {
    let dir = tempdir()?;
    let store = LocalGalleryStore::open(dir.path().join("local_gallery.db"))?;
    let store_id = store.identity().store_id;

    let asset = ios_asset(
        "IOS-EDIT",
        1_700_000_000_000_000,
        "1700000000000:0:4032x3024",
    );

    let t1 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "s1",
        ScanKind::Full,
        None,
        1000,
    )?;
    store.apply_asset_batch(&t1, std::slice::from_ref(&asset))?;
    store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"c1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 1100,
        },
    )?;

    let initial = store.changes_since(&store_id, 0, 50)?;
    assert_eq!(initial.sources.len(), 1);
    let source_id = initial.sources[0].source_id;
    let seq1 = initial.max_change_seq;
    assert_eq!(initial.sources[0].observation_gen, 1);

    let apply_change = |item: &ScannedAsset, scan_id: &str, now: i64| -> TestResult {
        let ticket = store.begin_scan(
            "ios:main",
            SourceKind::PhotoKit,
            scan_id,
            ScanKind::Incremental,
            None,
            now,
        )?;
        store.apply_ios_incremental_batch(
            &ticket,
            &IosIncrementalBatch {
                upserted_assets: vec![item.clone()],
                deleted_asset_ids: vec![],
                unavailable_asset_ids: vec![],
                album_events: vec![],
                deleted_album_keys: vec![],
            },
        )?;
        store.complete_scan(
            &ticket,
            &ScanCompletionOutcome::IncrementalApplied {
                checkpoint_blob: scan_id.as_bytes().to_vec(),
                media_store_version: None,
                completed_at_us: now + 50,
            },
        )?;
        Ok(())
    };

    apply_change(&asset, "s-noop", 1200)?;
    let after_noop = store.changes_since(&store_id, seq1, 50)?;
    assert!(after_noop.sources.is_empty());
    assert_eq!(after_noop.max_change_seq, seq1);

    assert!(store.update_lazy_metadata(
        source_id,
        Some(1),
        &LazyMetadataUpdate {
            content_hash: Some("gen1-hash".to_owned()),
            image_hash: Some("old-image".to_owned()),
            video_hash: Some("old-video".to_owned()),
            ..LazyMetadataUpdate::default()
        }
    )?);

    let mut cropped = asset.clone();
    cropped.has_adjustments = true;
    cropped.pixel_w = Some(3024);
    cropped.pixel_h = Some(3024);
    cropped.modified_at_us = Some(1_700_000_050_000_000);
    cropped.revision_stamp = Some("1700000050000:1:3024x3024".to_owned());

    apply_change(&cropped, "s-crop", 1300)?;
    let after_crop = store.changes_since(&store_id, seq1, 50)?;
    assert_eq!(after_crop.sources.len(), 1);
    assert_eq!(after_crop.sources[0].observation_gen, 2);
    assert!(after_crop.sources[0].has_adjustments);
    assert_eq!(after_crop.sources[0].content_hash, None);
    assert_eq!(after_crop.sources[0].hash_obs_gen, None);

    assert!(!store.update_lazy_metadata(
        source_id,
        Some(1),
        &LazyMetadataUpdate {
            content_hash: Some("late-stale-gen1".to_owned()),
            ..LazyMetadataUpdate::default()
        }
    )?);

    assert!(store.update_lazy_metadata(
        source_id,
        Some(2),
        &LazyMetadataUpdate {
            adjustment_hash: Some("b647c691".to_owned()),
            content_hash: Some("gen2-hash".to_owned()),
            ..LazyMetadataUpdate::default()
        }
    )?);
    let with_gen2_hash = store.changes_since(&store_id, seq1, 50)?;
    assert_eq!(
        with_gen2_hash.sources[0].content_hash.as_deref(),
        Some("gen2-hash")
    );
    assert_eq!(with_gen2_hash.sources[0].hash_obs_gen, Some(2));
    assert_eq!(with_gen2_hash.sources[0].image_hash, None);
    assert_eq!(with_gen2_hash.sources[0].video_hash, None);

    cropped.is_favorite = true;
    apply_change(&cropped, "s-fav", 1400)?;
    let after_fav = store.changes_since(&store_id, with_gen2_hash.max_change_seq, 50)?;
    assert!(after_fav.sources[0].is_favorite);
    assert_eq!(after_fav.sources[0].observation_gen, 2);
    assert_eq!(
        after_fav.sources[0].adjustment_hash.as_deref(),
        Some("b647c691")
    );

    cropped.modified_at_us = Some(1_700_000_200_000_000);
    cropped.revision_stamp = Some("1700000200000:1:3024x3024".to_owned());
    apply_change(&cropped, "s-reedit", 1500)?;
    let after_edit = store.changes_since(&store_id, after_fav.max_change_seq, 50)?;
    assert!(after_edit.sources[0].has_adjustments);
    assert_eq!(after_edit.sources[0].observation_gen, 3);
    assert_eq!(after_edit.sources[0].adjustment_hash, None);
    let adjustment = LazyMetadataUpdate {
        adjustment_hash: Some("3ddf62bc".to_owned()),
        ..LazyMetadataUpdate::default()
    };
    assert!(!store.update_lazy_metadata(source_id, Some(2), &adjustment)?);
    assert!(store.update_lazy_metadata(source_id, Some(3), &adjustment)?);

    let rehydrated = store.changes_since(&store_id, after_edit.max_change_seq, 50)?;
    assert_eq!(
        rehydrated.sources[0].adjustment_hash,
        adjustment.adjustment_hash
    );

    let mut reverted = asset;
    reverted.is_favorite = true;
    reverted.modified_at_us = Some(1_700_000_300_000_000);
    reverted.revision_stamp = Some("1700000300000:0:4032x3024".to_owned());
    apply_change(&reverted, "s-rev", 1600)?;
    let after_rev = store.changes_since(&store_id, rehydrated.max_change_seq, 50)?;
    assert!(!after_rev.sources[0].has_adjustments);
    assert_eq!(after_rev.sources[0].adjustment_hash, None);
    Ok(())
}

fn sd_photo() -> ScannedAsset {
    android_asset(
        AndroidIdentity {
            volume_name: "sd".into(),
            media_store_id: 1,
            generation_added: 1,
        },
        "DCIM/",
        "IMG.jpg",
        123,
        Some(10),
        10,
    )
}

#[test]
fn android_visible_dimensions_follow_display_rotation() -> TestResult {
    let store = LocalGalleryStore::from_connection(rusqlite::Connection::open_in_memory()?)?;
    for (orientation, width, height) in [
        (90, 3000, 4000),
        (180, 4000, 3000),
        (270, 3000, 4000),
        (0, 4000, 3000),
    ] {
        let mut asset = sd_photo();
        asset.orientation = Some(orientation);
        let ticket = store.begin_scan(
            "sd",
            SourceKind::MediaStore,
            "scan",
            ScanKind::Full,
            Some("v1"),
            10,
        )?;
        store.apply_asset_batch(&ticket, &[asset])?;
        store.complete_scan(&ticket, &completed(Some("v1")))?;
        let page = store.query_visible_page(None, None, 1)?;
        let photo = &page.items[0];
        assert_eq!((photo.pixel_w, photo.pixel_h), (Some(width), Some(height)));
    }
    Ok(())
}

#[test]
fn android_exif_survives_favorites_but_not_file_changes() -> TestResult {
    let store = LocalGalleryStore::from_connection(rusqlite::Connection::open_in_memory()?)?;
    let scan = |asset: &ScannedAsset| {
        let full = store.begin_scan(
            "sd",
            SourceKind::MediaStore,
            "scan",
            ScanKind::Full,
            Some("v1"),
            10,
        )?;
        store.apply_asset_batch(&full, std::slice::from_ref(asset))?;
        store.complete_scan(&full, &completed(Some("v1")))?;
        store.changes_since(&store.identity().store_id, 0, 10)
    };
    let mut asset = sd_photo();
    asset.capture_time_us = None;
    asset.instance_id = Some("original".into());
    asset.size_bytes = None;
    let source = scan(&asset)?.sources[0].source_id;
    assert!(store.update_exif_capture_time(source, 5)?);

    asset.is_favorite = true;
    asset.generation_modified = Some(2);
    asset.size_bytes = Some(123);
    let favorite = scan(&asset)?;
    assert_eq!(favorite.sources[0].observation_gen, 2);
    assert_eq!(favorite.sources[0].capture_time_us, Some(5));

    asset.instance_id = Some("edited".into());
    let changes = scan(&asset)?;
    assert_eq!(changes.sources.len(), 1);
    assert_eq!(changes.sources[0].instance_id.as_deref(), Some("edited"));
    assert_eq!(changes.sources[0].observation_gen, 3);
    assert_eq!(changes.sources[0].capture_time_us, None);

    assert!(store.update_exif_capture_time(source, 5)?);
    asset.size_bytes = Some(456);
    let resized = scan(&asset)?;
    assert_eq!(resized.sources[0].capture_time_us, None);
    assert_eq!(resized.sources[0].display_time_us, 10);
    Ok(())
}

#[test]
fn android_missing_path_detaches_the_photo_without_hiding_it() -> TestResult {
    let store = LocalGalleryStore::from_connection(rusqlite::Connection::open_in_memory()?)?;
    let begin = |kind| store.begin_scan("sd", SourceKind::MediaStore, "scan", kind, Some("v1"), 10);
    let mut photo = sd_photo();
    let full = begin(ScanKind::Full)?;
    store.apply_asset_batch(&full, std::slice::from_ref(&photo))?;
    store.complete_scan(&full, &completed(Some("v1")))?;
    assert_eq!(store.list_albums(None)?.len(), 1);

    photo.relative_path = None;
    let update = begin(ScanKind::Incremental)?;
    store.apply_asset_batch(&update, std::slice::from_ref(&photo))?;
    store.complete_scan(
        &update,
        &ScanCompletionOutcome::IncrementalApplied {
            checkpoint_blob: vec![2],
            media_store_version: Some("v1".into()),
            completed_at_us: 20,
        },
    )?;
    let page = store.query_visible_page(None, None, 1)?;
    assert_eq!(page.items[0].relative_path, None);
    assert!(store.list_albums(None)?.is_empty());

    let full = begin(ScanKind::Full)?;
    store.apply_asset_batch(&full, &[photo])?;
    store.complete_scan(&full, &completed(Some("v1")))?;
    assert!(store.list_albums(None)?.is_empty());
    assert_eq!(store.query_visible_page(None, None, 1)?, page);
    Ok(())
}

#[test]
fn changes_since_unified_pagination_never_skips_rows() -> TestResult {
    let dir = tempdir()?;
    let store = LocalGalleryStore::open(dir.path().join("local_gallery.db"))?;
    let store_id = store.identity().store_id;

    let t1 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "s1",
        ScanKind::Full,
        None,
        1000,
    )?;
    store.apply_asset_batch(
        &t1,
        &[ios_asset("A", 1000, "r1"), ios_asset("B", 2000, "r1")],
    )?;
    store.apply_ios_album_event(
        &t1,
        &IosAlbumEvent::AlbumBegin {
            album: ScannedAlbum {
                album_key: "ALB-1".to_owned(),
                source_kind: SourceKind::PhotoKit,
                title: "Album 1".to_owned(),
                album_kind: "user".to_owned(),
                relative_path: None,
                bucket_id: None,
                is_cloud_shared: false,
            },
        },
    )?;
    store.complete_scan(
        &t1,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"c1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 1100,
        },
    )?;

    let drain = |mut cursor, end| -> TestResult {
        while cursor < end {
            let page = store.changes_since(&store_id, cursor, 1)?;
            let seqs = page
                .sources
                .iter()
                .map(|s| s.change_seq)
                .chain(page.albums.iter().map(|a| a.change_seq))
                .chain(page.scopes.iter().map(|s| s.change_seq));
            assert!(seqs.eq([cursor + 1]));
            assert_eq!(page.next_change_seq, cursor + 1);
            assert_eq!(page.max_change_seq, end);
            assert_eq!(page.has_more, page.next_change_seq < end);
            cursor = page.next_change_seq;
        }
        Ok(())
    };
    let initial = store.changes_since(&store_id, 0, 10)?;
    assert_eq!((initial.sources.len(), initial.albums.len()), (2, 1));
    assert!(initial.scopes.is_empty());
    drain(0, 3)?;

    let new_epoch = store.notify_permission_narrowed("ios:main", SourceKind::PhotoKit, 1200)?;
    let quarantined = store.changes_since(&store_id, initial.next_change_seq, 1)?;
    assert!(!quarantined.has_more);
    assert_eq!(quarantined.scopes.len(), 1);
    assert_eq!(quarantined.scopes[0].visibility_epoch, new_epoch);
    assert!(!quarantined.scopes[0].is_visible);

    let t2 = store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "s2",
        ScanKind::Full,
        None,
        1300,
    )?;
    store.apply_asset_batch(&t2, &[ios_asset("A", 1000, "r1")])?;
    store.complete_scan(&t2, &completed(None))?;

    drain(quarantined.next_change_seq, 8)?;
    let reactivated = store.changes_since(&store_id, 7, 1)?;
    assert_eq!(reactivated.scopes.len(), 1);
    assert_eq!(reactivated.scopes[0].visibility_epoch, new_epoch);
    assert!(reactivated.scopes[0].is_visible);
    Ok(())
}

#[test]
fn locator_validation_and_strict_reset_preserve_non_corrupt_files() -> TestResult {
    let dir = tempdir()?;
    let db_path = dir.path().join("local_gallery.db");

    let store = LocalGalleryStore::open(&db_path)?;
    let original_id = store.identity();
    assert_eq!(original_id.schema_version, 1);

    let t_and = store.begin_scan(
        "external_primary",
        SourceKind::MediaStore,
        "and-1",
        ScanKind::Full,
        Some("v1"),
        1000,
    )?;
    assert!(matches!(
        store.apply_asset_batch(&t_and, &[ios_asset("IOS-WRONG", 1000, "r1")]),
        Err(Error::InvalidLocator(_))
    ));
    assert!(matches!(
        store.apply_asset_batch(
            &t_and,
            &[android_asset(
                AndroidIdentity {
                    volume_name: "sd_card_1".to_owned(),
                    media_store_id: 1,
                    generation_added: 1,
                },
                "DCIM/Camera/",
                "WRONG.jpg",
                100,
                Some(1000),
                1000,
            )]
        ),
        Err(Error::InvalidLocator(_))
    ));
    drop(store);

    let conn = rusqlite::Connection::open(&db_path)?;
    conn.execute(
        "UPDATE local_library_meta SET ddl_hash = '0000000000000000' WHERE singleton = 1",
        [],
    )?;
    drop(conn);
    assert!(matches!(
        LocalGalleryStore::open(&db_path),
        Err(Error::SchemaResetRequired { .. })
    ));
    let reset = LocalGalleryStore::open_or_reset(&db_path)?;
    assert_ne!(reset.identity().store_id, original_id.store_id);
    drop(reset);

    let legacy_path = dir.path().join("legacy_local_gallery.db");
    let legacy = rusqlite::Connection::open(&legacy_path)?;
    legacy.execute_batch(
        "CREATE TABLE local_library_meta (
             singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
             store_id TEXT NOT NULL,
             schema_version INTEGER NOT NULL,
             next_change_seq INTEGER NOT NULL DEFAULT 1
         );
         INSERT INTO local_library_meta VALUES (1, 'old-store', 2, 1);",
    )?;
    drop(legacy);
    assert!(matches!(
        LocalGalleryStore::open(&legacy_path),
        Err(Error::SchemaResetRequired { .. })
    ));
    let rebuilt = LocalGalleryStore::open_or_reset(&legacy_path)?;
    assert_ne!(rebuilt.identity().store_id, "old-store");
    drop(rebuilt);

    let corrupt_path = dir.path().join("corrupt.db");
    fs::write(&corrupt_path, b"this is not a sqlite database at all")?;
    let from_corrupt = LocalGalleryStore::open_or_reset(&corrupt_path)?;
    assert_eq!(from_corrupt.identity().schema_version, 1);
    drop(from_corrupt);

    let dir_as_db = dir.path().join("not_a_file.db");
    fs::create_dir(&dir_as_db)?;
    assert!(matches!(
        LocalGalleryStore::open_or_reset(&dir_as_db),
        Err(Error::Sqlite(_))
    ));
    assert!(dir_as_db.is_dir());

    let bad_enum_path = dir.path().join("bad_enum.db");
    let bad_store = LocalGalleryStore::open(&bad_enum_path)?;
    let t_ok = bad_store.begin_scan(
        "ios:main",
        SourceKind::PhotoKit,
        "s1",
        ScanKind::Full,
        None,
        1000,
    )?;
    bad_store.apply_asset_batch(&t_ok, &[ios_asset("A", 1000, "r1")])?;
    bad_store.complete_scan(
        &t_ok,
        &ScanCompletionOutcome::FullCompleted {
            checkpoint_blob: b"c1".to_vec(),
            unseen_policy: UnseenPolicy::MarkDeletedOrHidden,
            media_store_version: None,
            android_albums: vec![],
            completed_at_us: 1100,
        },
    )?;
    drop(bad_store);
    let raw = rusqlite::Connection::open(&bad_enum_path)?;
    raw.execute("UPDATE local_sources SET availability = 99", [])?;
    drop(raw);
    let reopened = LocalGalleryStore::open(&bad_enum_path)?;
    assert!(
        reopened
            .changes_since(&reopened.identity().store_id, 0, 10)
            .is_err()
    );
    Ok(())
}
