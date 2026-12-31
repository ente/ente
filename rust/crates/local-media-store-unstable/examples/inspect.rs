use std::env;
use std::error::Error;

use ente_local_media_store_unstable::LocalGalleryStore;

fn main() -> Result<(), Box<dyn Error>> {
    let mut args = env::args().skip(1);
    let Some(path) = args.next() else {
        return Err("usage: inspect <local_gallery.db> [stats|page|albums|changes]".into());
    };
    let cmd = args.next().unwrap_or_else(|| "stats".to_owned());
    let store = LocalGalleryStore::open(&path)?;

    match cmd.as_str() {
        "stats" => {
            let id = store.identity();
            let scopes = store.list_scopes()?;
            let page = store.query_visible_page(None, None, 100)?;
            let albums = store.list_albums(None)?;
            println!(
                "store_id={} schema_version={} scopes={} sample_visible={} albums={}",
                id.store_id,
                id.schema_version,
                scopes.len(),
                page.items.len(),
                albums.len()
            );
        }
        "page" => {
            let page = store.query_visible_page(None, None, 25)?;
            for item in page.items {
                println!(
                    "source_id={} scope={} display_time_us={} capture_time_us={:?} name={:?}",
                    item.source_id,
                    item.scope_key,
                    item.display_time_us,
                    item.capture_time_us,
                    item.display_name
                );
            }
        }
        "albums" => {
            for album in store.list_albums(None)? {
                println!(
                    "album_key={} title={} visible_count={} cover={:?}",
                    album.album_key, album.title, album.visible_count, album.cover_source_id
                );
            }
        }
        "changes" => {
            let id = store.identity();
            let changes = store.changes_since(&id.store_id, 0, 100)?;
            println!(
                "store_id={} max_change_seq={} next_change_seq={} has_more={} sources={} albums={} scopes={}",
                changes.store_id,
                changes.max_change_seq,
                changes.next_change_seq,
                changes.has_more,
                changes.sources.len(),
                changes.albums.len(),
                changes.scopes.len()
            );
        }
        other => {
            return Err(format!("unknown subcommand: {other}").into());
        }
    }

    Ok(())
}
