use std::{fmt::Display, io::Write};

use anyhow::{Context, Result, bail};
use chrono::{DateTime, SecondsFormat};
use dialoguer::console::{Alignment, measure_text_width, pad_str};
use ente_accounts::{
    admin::{Subscription, User, UserDetails},
    details::{AccountDetails, LockerUsage, remaining_storage},
    family::{Family, Member, MemberStatus},
    sessions::ActiveSession,
};
use ente_collections::client::DecryptedPendingShare;
use ente_location::{CityMatch, CountryGroup};
use ente_photos::{
    collections::{Collection, Visibility},
    files::File,
    metadata::megapixels,
    people::Person,
    similar_images::Group,
};
use serde::Serialize;
use serde_json::json as json_value;
use uuid::Uuid;

use crate::{
    args::{App, DEFAULT_LIST_LIMIT, ListArgs},
    vault::Account,
};

pub const MAX_CANDIDATES: usize = 10;

#[derive(Serialize)]
pub struct AccountView<'a> {
    id: String,
    name: &'a str,
    email: &'a str,
    host: &'a str,
    apps: Vec<App>,
    selected: bool,
}

impl<'a> AccountView<'a> {
    pub fn new(account: &'a Account, selected: Option<Uuid>) -> Self {
        Self {
            id: account.user_id.to_string(),
            name: &account.name,
            email: &account.email,
            host: &account.origin,
            apps: account.sessions.keys().copied().collect(),
            selected: selected == Some(account.storage_id),
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AlbumView {
    id: String,
    name: String,
    #[serde(rename = "type")]
    kind: &'static str,
    visibility: &'static str,
    owner_id: String,
    updated_at: String,
}

impl TryFrom<Collection> for AlbumView {
    type Error = anyhow::Error;

    fn try_from(album: Collection) -> Result<Self> {
        let updated_at = timestamp(album.updated_at_micros)?;
        Ok(Self {
            id: album.id.to_string(),
            name: album.name,
            kind: album.kind.name(),
            visibility: album.visibility.name(),
            owner_id: album.owner_id.to_string(),
            updated_at,
        })
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FileView {
    id: String,
    name: String,
    #[serde(rename = "type")]
    kind: &'static str,
    owner_id: String,
    album_ids: Vec<String>,
    created_at: String,
    #[serde(skip)]
    photo_time: String,
    modified_at: Option<String>,
    updated_at: String,
    location: Option<LocationView>,
    caption: Option<String>,
    hash: Option<String>,
    date_time: Option<String>,
    offset_time: Option<String>,
    duration_seconds: Option<u64>,
    width: Option<u32>,
    height: Option<u32>,
    size_bytes: Option<u64>,
    visibility: Option<&'static str>,
}

#[derive(Serialize)]
struct LocationView {
    latitude: f64,
    longitude: f64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DuplicateGroupView {
    pub id: String,
    pub size_bytes: u64,
    pub reclaimable_bytes: u64,
    pub retained_id: String,
    pub files: Vec<DuplicateFileView>,
}

#[derive(Serialize)]
pub struct DuplicateFileView {
    pub id: String,
    pub name: String,
    pub albums: Vec<DuplicateAlbumView>,
}

#[derive(Serialize)]
pub struct DuplicateAlbumView {
    pub id: String,
    pub name: String,
}

impl FileView {
    pub fn new(file: File, album_ids: &[i64], photo_time: i64) -> Result<Self> {
        Ok(Self {
            id: file.id.to_string(),
            name: file.name,
            kind: file.kind.name(),
            owner_id: file.owner_id.to_string(),
            album_ids: album_ids.iter().map(i64::to_string).collect(),
            created_at: timestamp(file.created_at_micros)?,
            photo_time: photo_date(photo_time)?,
            modified_at: file.modified_at_micros.map(timestamp).transpose()?,
            updated_at: timestamp(file.updated_at_micros)?,
            location: file.location.as_ref().map(|location| LocationView {
                latitude: location.latitude,
                longitude: location.longitude,
            }),
            caption: file.caption,
            hash: file.hash,
            date_time: file.date_time,
            offset_time: file.offset_time,
            duration_seconds: file.duration_seconds,
            width: file.width,
            height: file.height,
            size_bytes: file.size,
            visibility: file.visibility.map(Visibility::name),
        })
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PendingView {
    #[serde(flatten)]
    file: FileView,
    uploaded_at: Option<String>,
}

impl PendingView {
    pub fn new(file: FileView, uploaded_at_micros: Option<i64>) -> Result<Self> {
        Ok(Self {
            file,
            uploaded_at: uploaded_at_micros.map(timestamp).transpose()?,
        })
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PersonView {
    pub id: String,
    pub name: String,
    hidden: bool,
    pub file_count: usize,
}

impl PersonView {
    pub fn new(id: String, person: Person, file_count: usize) -> Self {
        Self {
            id,
            name: person.name,
            hidden: person.hidden,
            file_count,
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CategoryView {
    name: &'static str,
    pub file_count: usize,
}

impl CategoryView {
    pub fn new(name: &'static str, file_count: usize) -> Self {
        Self { name, file_count }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SimilarGroupView {
    tier: &'static str,
    distance: f64,
    pub size_bytes: u64,
    pub files: Vec<SimilarFileView>,
}

impl SimilarGroupView {
    pub fn new(group: &Group, files: Vec<SimilarFileView>) -> Self {
        Self {
            tier: group.tier().name(),
            distance: group.furthest_distance,
            size_bytes: files.iter().filter_map(|file| file.size_bytes).sum(),
            files,
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SimilarFileView {
    id: String,
    name: String,
    created_at: String,
    date_time: Option<String>,
    #[serde(skip)]
    photo_time: String,
    size_bytes: Option<u64>,
    favorite: bool,
}

impl SimilarFileView {
    pub fn new(file: &File, photo_time: i64, favorite: bool) -> Result<Self> {
        Ok(Self {
            id: file.id.to_string(),
            name: file.name.clone(),
            created_at: timestamp(file.created_at_micros)?,
            date_time: file.date_time.clone(),
            photo_time: photo_date(photo_time)?,
            size_bytes: file.size,
            favorite,
        })
    }
}

#[derive(Serialize)]
pub struct MemoryView {
    title: String,
    #[serde(rename = "type")]
    kind: &'static str,
    files: Vec<MemoryFileView>,
}

impl MemoryView {
    pub fn new(title: String, kind: &'static str, files: Vec<MemoryFileView>) -> Self {
        Self { title, kind, files }
    }
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MemoryFileView {
    id: String,
    name: String,
    created_at: String,
    date_time: Option<String>,
    #[serde(skip)]
    photo_time: String,
}

impl MemoryFileView {
    pub fn new(file: &File, photo_time: i64) -> Result<Self> {
        Ok(Self {
            id: file.id.to_string(),
            name: file.name.clone(),
            created_at: timestamp(file.created_at_micros)?,
            date_time: file.date_time.clone(),
            photo_time: photo_date(photo_time)?,
        })
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CityView {
    name: String,
    country: String,
    country_code: String,
    latitude: f32,
    longitude: f32,
    file_count: usize,
}

impl From<CityMatch> for CityView {
    fn from(group: CityMatch) -> Self {
        Self {
            name: group.city.name,
            country: group.city.country_name,
            country_code: group.city.country_code.to_string(),
            latitude: group.city.latitude as f32,
            longitude: group.city.longitude as f32,
            file_count: group.coordinate_indices.len(),
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CountryView {
    name: String,
    code: String,
    file_count: usize,
}

impl CountryView {
    pub fn new(name: &str, group: &CountryGroup) -> Self {
        Self {
            name: name.to_owned(),
            code: group.country.to_string(),
            file_count: group.coordinate_indices.len(),
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AdminUserView {
    id: String,
    email: String,
    created_at: String,
}

impl AdminUserView {
    pub fn new(user: &User) -> Result<Self> {
        Ok(Self {
            id: user.id.to_string(),
            email: user.email.clone(),
            created_at: timestamp(user.created_at)?,
        })
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SubscriptionView {
    product_id: String,
    pub storage: i64,
    pub expires_at: String,
}

impl SubscriptionView {
    pub fn new(subscription: &Subscription) -> Result<Self> {
        Ok(Self {
            product_id: subscription.product_id.clone(),
            storage: subscription.storage,
            expires_at: timestamp(subscription.expiry_time)?,
        })
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionView {
    id: String,
    current: bool,
    device: String,
    user_agent: String,
    ip: String,
    created_at: String,
    last_used_at: String,
}

impl SessionView {
    pub fn new(session: &ActiveSession) -> Result<Self> {
        Ok(Self {
            id: session.id.clone(),
            current: session.is_current,
            device: session.pretty_user_agent.clone(),
            user_agent: session.user_agent.clone(),
            ip: session.ip.clone(),
            created_at: timestamp(session.created_at)?,
            last_used_at: timestamp(session.last_used_at)?,
        })
    }

    pub fn description(&self) -> String {
        format!(
            "{} ({}), last used {}",
            escape_controls(&self.device),
            escape_controls(&self.ip),
            self.last_used_at
        )
    }
}

pub fn json(value: &impl Serialize) -> Result<()> {
    let mut stdout = std::io::stdout().lock();
    serde_json::to_writer(&mut stdout, value)?;
    writeln!(stdout)?;
    Ok(())
}

pub fn action(as_json: bool, value: &impl Serialize, message: &str) -> Result<()> {
    if as_json {
        json(value)
    } else {
        writeln!(std::io::stdout(), "{message}").map_err(Into::into)
    }
}

pub fn accounts(accounts: &[AccountView<'_>]) -> Result<()> {
    let mut stdout = std::io::stdout().lock();
    if accounts.is_empty() {
        return writeln!(stdout, "No accounts on this device.").map_err(Into::into);
    }
    let rows = accounts
        .iter()
        .map(|account| {
            [
                if account.selected { "*" } else { "" }.to_owned(),
                escape_controls(account.name),
                escape_controls(account.email),
                escape_controls(account.host),
                apps(account),
                account.id.clone(),
            ]
        })
        .collect::<Vec<_>>();
    write_table(
        &mut stdout,
        ["SELECTED", "NAME", "EMAIL", "HOST", "LOGGED IN", "ID"],
        &rows,
    )?;
    Ok(())
}

pub fn sessions(sessions: &[ActiveSession], args: &ListArgs, as_json: bool) -> Result<()> {
    list(
        sessions.iter().map(SessionView::new),
        args,
        as_json,
        ["CURRENT", "DEVICE", "IP", "LAST USED", "CREATED", "ID"],
        "No sessions.",
        |session| {
            [
                if session.current { "*" } else { "" }.to_owned(),
                escape_controls(&session.device),
                escape_controls(&session.ip),
                session.last_used_at,
                session.created_at,
                escape_controls(&session.id),
            ]
        },
    )
}

pub fn account(account: &AccountView<'_>) -> Result<()> {
    write_fields(&[
        ("Name", escape_controls(account.name)),
        ("Email", escape_controls(account.email)),
        ("Host", escape_controls(account.host)),
        ("Logged in", apps(account)),
        (
            "Selected",
            if account.selected { "yes" } else { "no" }.to_owned(),
        ),
        ("ID", account.id.clone()),
    ])
}

pub fn albums(
    albums: impl Iterator<Item = Result<AlbumView>>,
    args: &ListArgs,
    as_json: bool,
) -> Result<()> {
    list(
        albums,
        args,
        as_json,
        ["ID", "NAME", "TYPE", "VISIBILITY", "OWNER", "UPDATED"],
        "No albums.",
        |album| {
            [
                album.id,
                escape_controls(&album.name),
                type_label(album.kind).to_owned(),
                album.visibility.to_owned(),
                album.owner_id,
                album.updated_at,
            ]
        },
    )
}

pub fn album(album: &AlbumView) -> Result<()> {
    write_fields(&[
        ("Name", escape_controls(&album.name)),
        ("Type", type_label(album.kind).to_owned()),
        ("Visibility", album.visibility.to_owned()),
        ("Owner", album.owner_id.clone()),
        ("Updated", album.updated_at.clone()),
        ("ID", album.id.clone()),
    ])
}

pub fn files(
    files: impl Iterator<Item = Result<FileView>>,
    args: &ListArgs,
    as_json: bool,
) -> Result<()> {
    list(
        files,
        args,
        as_json,
        ["ID", "NAME", "TYPE", "DATE", "SIZE", "ALBUMS"],
        "No files.",
        |file| {
            [
                file.id,
                escape_controls(&file.name),
                type_label(file.kind).to_owned(),
                file.photo_time,
                file.size_bytes
                    .map(|bytes| bytes.to_string())
                    .unwrap_or_default(),
                file.album_ids.join(","),
            ]
        },
    )
}

pub fn invitations(
    invitations: Vec<DecryptedPendingShare>,
    args: &ListArgs,
    as_json: bool,
) -> Result<()> {
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct InvitationView {
        album_id: String,
        album_name: String,
        inviter_id: String,
        inviter_email: String,
    }

    let views = invitations.into_iter().map(|share| {
        Ok(InvitationView {
            album_id: share.collection_id.to_string(),
            album_name: share.album_name,
            inviter_id: share.inviter_id.to_string(),
            inviter_email: share.inviter_email,
        })
    });
    list(
        views,
        args,
        as_json,
        ["ALBUM ID", "ALBUM", "INVITED BY"],
        "No pending album invitations.",
        |invitation| {
            [
                invitation.album_id,
                escape_controls(&invitation.album_name),
                escape_controls(&invitation.inviter_email),
            ]
        },
    )
}

pub fn pending(
    uploads: impl Iterator<Item = Result<PendingView>>,
    album: &str,
    args: &ListArgs,
    as_json: bool,
) -> Result<()> {
    list(
        uploads,
        args,
        as_json,
        ["ID", "NAME", "TYPE", "UPLOADED", "SIZE", "ALBUMS"],
        &format!("No uploads waiting for approval in {album:?}."),
        |upload| {
            [
                upload.file.id,
                escape_controls(&upload.file.name),
                type_label(upload.file.kind).to_owned(),
                upload.uploaded_at.unwrap_or_default(),
                upload
                    .file
                    .size_bytes
                    .map(|bytes| bytes.to_string())
                    .unwrap_or_default(),
                upload.file.album_ids.join(","),
            ]
        },
    )
}

pub fn duplicates(groups: &[&DuplicateGroupView], args: &ListArgs, as_json: bool) -> Result<()> {
    let limit = args.limit().map_or(usize::MAX, |n| n as usize);
    let shown = &groups[..groups.len().min(limit)];
    if as_json {
        json(&shown)?;
    } else {
        let mut stdout = std::io::stdout().lock();
        if shown.is_empty() {
            writeln!(stdout, "No duplicates found.")?;
        } else {
            duplicate_groups(&mut stdout, shown)?;
        }
        stdout.flush()?;
    }
    if groups.len() > limit {
        eprintln!("Showing first {limit} results; use --limit N or --all to see more.");
    }
    Ok(())
}

pub fn duplicate_label(group: &DuplicateGroupView) -> String {
    format!(
        "{}: {} copies, {} bytes reclaimable — {}",
        group.id,
        group.files.len(),
        group.reclaimable_bytes,
        group
            .files
            .iter()
            .map(|f| escape_controls(&f.name))
            .collect::<Vec<_>>()
            .join(", ")
    )
}

pub fn duplicate_groups(out: &mut impl Write, groups: &[&DuplicateGroupView]) -> Result<()> {
    if groups.is_empty() {
        writeln!(out, "No duplicate groups selected.")?;
    }
    for (index, group) in groups.iter().enumerate() {
        if index > 0 {
            writeln!(out)?;
        }
        writeln!(
            out,
            "Group {}: {} copies, {} bytes reclaimable",
            group.id,
            group.files.len(),
            group.reclaimable_bytes
        )?;
        let rows = group
            .files
            .iter()
            .map(|file| {
                [
                    if file.id == group.retained_id {
                        "keep"
                    } else {
                        "trash"
                    }
                    .to_owned(),
                    file.id.clone(),
                    escape_controls(&file.name),
                    file.albums
                        .iter()
                        .map(|a| format!("{} ({})", escape_controls(&a.name), a.id))
                        .collect::<Vec<_>>()
                        .join(", "),
                ]
            })
            .collect::<Vec<_>>();
        write_table(out, ["ACTION", "ID", "NAME", "ALBUMS"], &rows)?;
    }
    Ok(())
}

pub fn similar(groups: &[SimilarGroupView], args: &ListArgs, as_json: bool) -> Result<()> {
    let limit = args.limit().map_or(usize::MAX, |n| n as usize);
    let shown = &groups[..groups.len().min(limit)];
    if as_json {
        json(&shown)?;
    } else {
        let mut stdout = std::io::stdout().lock();
        if shown.is_empty() {
            writeln!(stdout, "No similar photos found.")?;
        }
        for (index, group) in shown.iter().enumerate() {
            if index > 0 {
                writeln!(stdout)?;
            }
            writeln!(
                stdout,
                "Group {}: {} photos, {} (distance {:.4}), {} bytes",
                index + 1,
                group.files.len(),
                group.tier,
                group.distance,
                group.size_bytes
            )?;
            let rows = group
                .files
                .iter()
                .map(|file| {
                    [
                        file.id.clone(),
                        escape_controls(&file.name),
                        file.photo_time.clone(),
                        file.size_bytes
                            .map(|bytes| bytes.to_string())
                            .unwrap_or_default(),
                        if file.favorite { "yes" } else { "no" }.to_owned(),
                    ]
                })
                .collect::<Vec<_>>();
            write_table(
                &mut stdout,
                ["ID", "NAME", "DATE", "SIZE", "FAVORITE"],
                &rows,
            )?;
        }
        stdout.flush()?;
    }
    if groups.len() > limit {
        eprintln!("Showing first {limit} results; use --limit N or --all to see more.");
    }
    Ok(())
}

pub fn memories(memories: &[MemoryView], args: &ListArgs, as_json: bool) -> Result<()> {
    let limit = args.limit().map_or(usize::MAX, |n| n as usize);
    let shown = &memories[..memories.len().min(limit)];
    if as_json {
        json(&shown)?;
    } else {
        let mut stdout = std::io::stdout().lock();
        if shown.is_empty() {
            writeln!(stdout, "No memories to show today.")?;
        }
        for (index, memory) in shown.iter().enumerate() {
            if index > 0 {
                writeln!(stdout)?;
            }
            let count = memory.files.len();
            writeln!(
                stdout,
                "{} ({count} {})",
                escape_controls(&memory.title),
                if count == 1 { "file" } else { "files" }
            )?;
            let rows = memory
                .files
                .iter()
                .map(|file| {
                    [
                        file.id.clone(),
                        escape_controls(&file.name),
                        file.photo_time.clone(),
                    ]
                })
                .collect::<Vec<_>>();
            write_table(&mut stdout, ["ID", "NAME", "DATE"], &rows)?;
        }
        stdout.flush()?;
    }
    if memories.len() > limit {
        eprintln!("Showing first {limit} results; use --limit N or --all to see more.");
    }
    Ok(())
}

pub fn people(
    people: impl Iterator<Item = PersonView>,
    args: &ListArgs,
    as_json: bool,
) -> Result<()> {
    list(
        people.map(Ok),
        args,
        as_json,
        ["ID", "NAME", "FILES", "HIDDEN"],
        "No people.",
        |person| {
            [
                escape_controls(&person.id),
                escape_controls(&person.name),
                person.file_count.to_string(),
                if person.hidden { "yes" } else { "no" }.to_owned(),
            ]
        },
    )
}

pub fn categories(
    categories: impl Iterator<Item = CategoryView>,
    args: &ListArgs,
    as_json: bool,
) -> Result<()> {
    list(
        categories.map(Ok),
        args,
        as_json,
        ["CATEGORY", "FILES"],
        "No Discover categories.",
        |category| [category.name.to_owned(), category.file_count.to_string()],
    )
}

pub fn cities(
    cities: impl Iterator<Item = CityView>,
    args: &ListArgs,
    as_json: bool,
) -> Result<()> {
    list(
        cities.map(Ok),
        args,
        as_json,
        ["CITY", "COUNTRY", "FILES"],
        "No places.",
        |city| {
            [
                escape_controls(&city.name),
                escape_controls(&city.country),
                city.file_count.to_string(),
            ]
        },
    )
}

pub fn countries(
    countries: impl Iterator<Item = CountryView>,
    args: &ListArgs,
    as_json: bool,
) -> Result<()> {
    list(
        countries.map(Ok),
        args,
        as_json,
        ["COUNTRY", "CODE", "FILES"],
        "No places.",
        |country| {
            [
                escape_controls(&country.name),
                country.code,
                country.file_count.to_string(),
            ]
        },
    )
}

pub fn file(file: &FileView) -> Result<()> {
    let mut fields = vec![
        ("Name", escape_controls(&file.name)),
        ("Type", type_label(file.kind).to_owned()),
        (
            "Visibility",
            file.visibility.unwrap_or("unavailable").to_owned(),
        ),
        ("Date", file.photo_time.clone()),
    ];
    if let Some(offset) = &file.offset_time {
        fields.push(("UTC offset", escape_controls(offset)));
    }
    fields.extend([
        ("Created", file.created_at.clone()),
        ("Modified", file.modified_at.clone().unwrap_or_default()),
        ("Updated", file.updated_at.clone()),
        ("Owner", file.owner_id.clone()),
        ("Albums", file.album_ids.join(", ")),
        ("ID", file.id.clone()),
    ]);
    for (label, value) in [
        ("Caption", file.caption.as_deref().map(escape_controls)),
        (
            "Location",
            file.location
                .as_ref()
                .map(|l| format!("{}, {}", l.latitude, l.longitude)),
        ),
        ("Duration", file.duration_seconds.map(|s| format!("{s} s"))),
        match (file.width.unwrap_or(0), file.height.unwrap_or(0)) {
            (0, 0) => ("Dimensions", None),
            (w, 0) => ("Width", Some(w.to_string())),
            (0, h) => ("Height", Some(h.to_string())),
            (w, h) => (
                "Dimensions",
                megapixels(Some(i64::from(w)), Some(i64::from(h)))
                    .map(|mp| format!("{w} x {h} ({mp:.1} MP)")),
            ),
        },
        (
            "Size",
            file.size_bytes
                .and_then(|bytes| i64::try_from(bytes).ok())
                .map(file_size),
        ),
        ("Hash", file.hash.as_deref().map(escape_controls)),
    ] {
        if let Some(value) = value {
            fields.push((label, value));
        }
    }
    write_fields(&fields)
}

pub fn admin_users(users: Vec<User>, args: &ListArgs, as_json: bool) -> Result<()> {
    list(
        users.iter().map(AdminUserView::new),
        args,
        as_json,
        ["ID", "EMAIL", "CREATED"],
        "No users.",
        |user| [user.id, escape_controls(&user.email), user.created_at],
    )
}

pub fn admin_user(details: &UserDetails, as_json: bool) -> Result<()> {
    let user = AdminUserView::new(&details.user)?;
    let subscription = details
        .subscription
        .as_ref()
        .map(SubscriptionView::new)
        .transpose()?;
    if as_json {
        return json(&json_value!({"id": user.id, "email": user.email,
            "createdAt": user.created_at, "subscription": subscription}));
    }
    let mut fields = vec![
        ("Email", escape_controls(&user.email)),
        ("ID", user.id),
        ("Created", user.created_at),
    ];
    if let Some(subscription) = subscription {
        fields.extend([
            ("Plan", escape_controls(&subscription.product_id)),
            ("Storage", storage_size(subscription.storage)),
            ("Expires", subscription.expires_at),
        ]);
    } else {
        fields.push(("Subscription", "unavailable".into()));
    }
    write_fields(&fields)
}

pub fn locker_usage(usage: &LockerUsage, as_json: bool) -> Result<()> {
    if as_json {
        return json(usage);
    }
    let files = format!("{} / {}", usage.used_file_count, usage.file_limit);
    let storage = format!(
        "{} / {}",
        size(usage.used_storage),
        size(usage.storage_limit)
    );
    if usage.is_family {
        write_fields(&[
            ("Your files", usage.user_file_count.to_string()),
            ("Your storage", size(usage.user_storage)),
            ("Family files", files),
            ("Family storage", storage),
        ])
    } else {
        write_fields(&[("Files", files), ("Storage", storage)])
    }
}

pub fn usage(details: &AccountDetails, as_json: bool) -> Result<()> {
    let active = details.plan_active();
    if as_json {
        let limit = details.total_storage();
        let used = details.used_storage();
        let family = details.family().map(|family| {
            json_value!({
                "members": family.members.iter().map(family_member).collect::<Vec<_>>(),
            })
        });
        return json(&json_value!({
            "email": details.email,
            "usedStorage": used,
            "storageLimit": limit,
            "remainingStorage": remaining_storage(limit, used),
            "userStorage": details.usage,
            "userStorageLimit": details.user_storage_limit(),
            "userAvailableStorage": details.free_storage(),
            "userFileCount": details.file_count,
            "planStorage": details.plan_storage(),
            "bonusStorage": details.storage_bonus,
            "planActive": active,
            "planExpiresAt": timestamp(details.plan_expiry_time())?,
            "family": family,
        }));
    }
    let mut fields = vec![
        ("Email", escape_controls(&details.email)),
        ("Total", size(details.total_storage())),
        ("Used", size(details.usage)),
        ("Free", size(details.free_storage())),
        ("Plan", size(details.plan_storage())),
        (
            "Status",
            if active { "active" } else { "expired" }.to_owned(),
        ),
        ("Bonus", size(details.storage_bonus)),
        (
            "Files",
            details
                .file_count
                .map_or("unknown".to_owned(), |count| count.to_string()),
        ),
    ];
    match details.family() {
        Some(family) => {
            let members = family
                .members
                .iter()
                .map(|member| {
                    let mut label = escape_controls(&member.email);
                    if member.is_admin {
                        label.push_str(" (admin)");
                    } else if member.status == MemberStatus::Invited {
                        label.push_str(" (invited)");
                    }
                    label
                })
                .collect::<Vec<_>>();
            fields.extend([
                ("Family", members.join(", ")),
                ("Family used", size(family.usage())),
                ("Family storage", size(details.total_storage())),
            ]);
            if let Some(limit) = details.user_storage_limit() {
                fields.push(("Your limit", size(limit)));
            }
        }
        None => fields.push(("Family", "none".to_owned())),
    }
    write_fields(&fields)
}

fn member_status(status: MemberStatus) -> &'static str {
    match status {
        MemberStatus::Admin => "admin",
        MemberStatus::Accepted => "member",
        MemberStatus::Invited => "invited",
    }
}

fn family_member(member: &Member) -> serde_json::Value {
    json_value!({
        "id": member.id,
        "email": member.email,
        "status": member_status(member.status),
        "admin": member.is_admin,
        "usedStorage": member.usage,
        "storageLimit": member.storage_limit,
    })
}

pub fn family(family: Option<&Family>, as_json: bool) -> Result<()> {
    let Some(family) = family else {
        return if as_json {
            json(&serde_json::Value::Null)
        } else {
            writeln!(std::io::stdout(), "Not in a family.").map_err(Into::into)
        };
    };
    if as_json {
        let limit = family.total_storage();
        let used = family.usage();
        return json(&json_value!({
            "usedStorage": used,
            "storageLimit": limit,
            "remainingStorage": remaining_storage(limit, used),
            "expiresAt": timestamp(family.expiry_time)?,
            "members": family.members.iter().map(family_member).collect::<Vec<_>>(),
        }));
    }
    write_fields(&[
        ("Storage", size(family.total_storage())),
        ("Used", size(family.usage())),
        ("Expires", timestamp(family.expiry_time)?),
    ])?;
    let rows = family
        .members
        .iter()
        .map(|member| {
            [
                escape_controls(&member.email),
                member_status(member.status).to_owned(),
                size(member.usage),
                member.storage_limit.map_or("none".to_owned(), size),
                member.id.to_string(),
            ]
        })
        .collect::<Vec<_>>();
    let mut stdout = std::io::stdout().lock();
    writeln!(stdout)?;
    write_table(
        &mut stdout,
        ["EMAIL", "STATUS", "USED", "LIMIT", "ID"],
        &rows,
    )?;
    Ok(())
}

pub fn storage_size(bytes: i64) -> String {
    scaled_size(
        bytes,
        &[
            ("TB", 1024_i64.pow(4)),
            ("GB", 1024_i64.pow(3)),
            ("MB", 1024_i64.pow(2)),
        ],
    )
}

fn file_size(bytes: i64) -> String {
    scaled_size(
        bytes,
        &[
            ("GB", 1024_i64.pow(3)),
            ("MB", 1024_i64.pow(2)),
            ("KB", 1024_i64),
        ],
    )
}

fn scaled_size(bytes: i64, units: &[(&str, i64)]) -> String {
    for &(unit, divisor) in units {
        if bytes >= divisor {
            let size = format!("{:.2}", bytes as f64 / divisor as f64);
            return format!(
                "{} {unit} ({bytes} bytes)",
                size.trim_end_matches('0').trim_end_matches('.')
            );
        }
    }
    format!("{bytes} bytes")
}

fn size(bytes: i64) -> String {
    for (unit, divisor) in [
        ("TB", 1024_i64.pow(4)),
        ("GB", 1024_i64.pow(3)),
        ("MB", 1024_i64.pow(2)),
    ] {
        if bytes >= divisor {
            let size = format!("{:.2}", bytes as f64 / divisor as f64);
            return format!(
                "{} {unit}",
                size.trim_end_matches('0').trim_end_matches('.')
            );
        }
    }
    format!("{bytes} bytes")
}

fn type_label(kind: &str) -> &str {
    match kind {
        "defaultHidden" => "hidden album",
        "quicklink" => "quick link",
        "livephoto" => "live photo",
        _ => kind,
    }
}

fn photo_date(micros: i64) -> Result<String> {
    Ok(DateTime::from_timestamp_micros(micros)
        .context("timestamp is outside the supported range")?
        .format("%Y-%m-%dT%H:%M:%S")
        .to_string())
}

fn timestamp(micros: i64) -> Result<String> {
    Ok(DateTime::from_timestamp_micros(micros)
        .context("timestamp is outside the supported range")?
        .to_rfc3339_opts(SecondsFormat::Micros, true))
}

fn apps(account: &AccountView<'_>) -> String {
    let apps = account
        .apps
        .iter()
        .map(|app| app.name())
        .collect::<Vec<_>>()
        .join(",");
    if apps.is_empty() {
        "none".to_owned()
    } else {
        apps
    }
}

pub fn write_fields(fields: &[(&str, String)]) -> Result<()> {
    let width = fields
        .iter()
        .map(|(name, _)| measure_text_width(name))
        .max()
        .unwrap_or(0);
    let mut stdout = std::io::stdout().lock();
    for (name, value) in fields {
        writeln!(
            stdout,
            "{}  {value}",
            pad_str(name, width, Alignment::Left, None)
        )?;
    }
    Ok(())
}

pub fn select<T, I: Display>(
    mut matches: Vec<T>,
    selector: &str,
    kind: &str,
    hint: &str,
    identity: impl Fn(&T) -> (I, String),
) -> Result<T> {
    if matches.len() > 1 {
        let candidates = matches
            .iter()
            .take(MAX_CANDIDATES)
            .map(|item| {
                let (id, name) = identity(item);
                format!("  {id}  {name:?}")
            })
            .collect::<Vec<_>>()
            .join("\n");
        let more = if matches.len() > MAX_CANDIDATES {
            "\nMore matches omitted."
        } else {
            ""
        };
        bail!("{kind} {selector:?} is ambiguous:\n{candidates}{more}\n{hint}");
    }
    matches
        .pop()
        .with_context(|| format!("no {kind} matches {selector:?}"))
}

pub(crate) fn list<T: Serialize, const N: usize>(
    mut items: impl Iterator<Item = Result<T>>,
    args: &ListArgs,
    as_json: bool,
    header: [&str; N],
    empty: &str,
    row: impl Fn(T) -> [String; N],
) -> Result<()> {
    let mut stdout = std::io::stdout().lock();
    let limit = args.limit().map(|limit| limit as usize);
    let values = items.by_ref().take(limit.unwrap_or(usize::MAX));
    if as_json {
        write!(stdout, "[")?;
        for (index, value) in values.enumerate() {
            let value = value?;
            if index > 0 {
                write!(stdout, ",")?;
            }
            serde_json::to_writer(&mut stdout, &value)?;
        }
        writeln!(stdout, "]")?;
    } else {
        let mut rows = values.map(|value| value.map(&row));
        let first = rows
            .by_ref()
            .take(DEFAULT_LIST_LIMIT as usize)
            .collect::<Result<Vec<_>>>()?;
        if first.is_empty() {
            writeln!(stdout, "{empty}")?;
        } else {
            let widths = write_table(&mut stdout, header, &first)?;
            for row in rows {
                write_row(&mut stdout, &row?, &widths)?;
            }
        }
    }
    stdout.flush()?;
    if let Some(limit) = limit
        && items.next().transpose()?.is_some()
    {
        eprintln!("Showing first {limit} results; use --limit N or --all to see more.");
    }
    Ok(())
}

fn write_table<const N: usize>(
    out: &mut impl Write,
    header: [&str; N],
    rows: &[[String; N]],
) -> Result<[usize; N]> {
    let header = header.map(str::to_owned);
    let widths: [usize; N] = std::array::from_fn(|column| {
        std::iter::once(&header)
            .chain(rows)
            .map(|row| measure_text_width(&row[column]))
            .max()
            .unwrap_or(0)
    });
    for row in std::iter::once(&header).chain(rows) {
        write_row(out, row, &widths)?;
    }
    Ok(widths)
}

fn write_row<const N: usize>(
    out: &mut impl Write,
    row: &[String; N],
    widths: &[usize; N],
) -> Result<()> {
    for (column, cell) in row.iter().enumerate() {
        if column > 0 {
            write!(out, "  ")?;
        }
        if column + 1 == N {
            write!(out, "{cell}")?;
        } else {
            write!(
                out,
                "{}",
                pad_str(cell, widths[column], Alignment::Left, None)
            )?;
        }
    }
    writeln!(out)?;
    Ok(())
}

pub(crate) fn escape_controls(value: &str) -> String {
    let mut escaped = String::with_capacity(value.len());
    for c in value.chars() {
        if c.is_control() {
            escaped.extend(c.escape_debug());
        } else {
            escaped.push(c);
        }
    }
    escaped
}

#[cfg(test)]
mod tests {
    use ente_photos::similar_images::{CLOSE_DISTANCE, Group};

    use super::{SimilarGroupView, escape_controls, write_table};

    #[test]
    fn similar_json_distance_agrees_with_its_tier() {
        let group = Group {
            file_ids: vec![1, 2],
            furthest_distance: f64::from(0.001f32),
        };
        let text = serde_json::to_string(&SimilarGroupView::new(&group, Vec::new())).unwrap();
        let json: serde_json::Value = serde_json::from_str(&text).unwrap();
        assert_eq!(json["tier"], "similar");
        assert!(
            json["distance"].as_f64().unwrap() > CLOSE_DISTANCE,
            "{text}"
        );
    }

    #[test]
    fn human_output_preserves_printable_names() {
        assert_eq!(
            escape_controls("Bob's \"album\"\t\n"),
            "Bob's \"album\"\\t\\n"
        );
    }

    #[test]
    fn human_tables_align_unicode_cells() {
        let mut output = Vec::new();
        write_table(
            &mut output,
            ["NAME", "LOGGED IN"],
            &[
                ["猫".to_owned(), "photos".to_owned()],
                ["longer".to_owned(), "auth".to_owned()],
            ],
        )
        .unwrap();
        assert_eq!(
            String::from_utf8(output).unwrap(),
            "NAME    LOGGED IN\n猫      photos\nlonger  auth\n"
        );
    }
}
