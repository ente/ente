use std::collections::{HashMap, HashSet};

use anyhow::{Context, Result, ensure};
use chrono::{DateTime, Datelike, Local, NaiveDate, Offset, TimeZone};
use ente_core::Session;
use ente_photos::{
    collections::Collection,
    memories::{
        self, Birthday, CityLookup, ClipMemoryType, LocalDate, MemoriesRequest, Memory,
        MemoryAlbums, MemoryFile, MemoryKind, PeopleActivity, PeopleMemory, PeopleMemoryType,
        Period, SpecialFormat, TimeMemory, TripName, memory_people,
    },
    people::person_links,
};

use crate::{
    args::{ListArgs, Options},
    output::{self, MemoryFileView, MemoryView},
};

use super::{
    local_offset_seconds, ml,
    people::{self, Record},
    photo_time, places,
    replica::Replica,
    sync_files,
};

const MONTHS: [&str; 12] = [
    "January",
    "February",
    "March",
    "April",
    "May",
    "June",
    "July",
    "August",
    "September",
    "October",
    "November",
    "December",
];

pub async fn list(
    args: &ListArgs,
    email: &str,
    people_refresh_failed: bool,
    cache: Option<&mut ml::Cache>,
    session: &Session,
    replica: &mut Replica<'_>,
    options: &Options,
) -> Result<()> {
    let (_, mut incomplete) = sync_files(None, session, replica, options).await?;
    incomplete |= people_refresh_failed;
    let now = Local::now();
    let today = now.date_naive();
    let albums = MemoryAlbums::new(session.user_id, &albums(replica)?);
    let files = files(replica, &albums, &mut incomplete)?;
    let records = if cache.is_some() {
        people::records(replica.db, &mut incomplete)?
    } else {
        Vec::new()
    };
    let people = memory_people(
        records
            .iter()
            .map(|record| (record.id.as_str(), &record.person)),
        email,
    );
    let request = MemoriesRequest {
        files,
        excluded_collection_ids: albums.excluded_collection_ids(),
        people: people.people,
        people_hidden_from_memories: people.hidden_from_memories,
        me_person_id: people.me_person_id,
        seed: seed(today),
        ..MemoriesRequest::default()
    };
    let period = noon_period(now);
    let index = match places::open(options.offline).await {
        Ok(index) => Some(index),
        Err(error) => {
            eprintln!("trips are approximate and named by year: {error:#}");
            incomplete = true;
            None
        }
    };
    let cities = index.as_ref().map(|index| index as &dyn CityLookup);
    let computed = match cache {
        Some(cache) => {
            let scope = request.files.iter().map(|file| file.id).collect();
            cache.download(replica, &scope, session, options).await?;
            let missing = cache.pending()?.intersection(&scope).count();
            incomplete |= ml::report_missing(missing, options);
            let links = person_links(records.iter().map(Record::entry));
            match cache.memories(&request, period, &links, cities)? {
                Some(computed) => computed,
                None => {
                    incomplete = true;
                    memories::compute_smart_memories(&request, &[period], None, cities)?
                }
            }
        }
        None => memories::compute_smart_memories(&request, &[period], None, cities)?,
    };
    let shown: Vec<Memory> = computed
        .periods
        .into_iter()
        .flatten()
        .filter(|memory| memory.is_shown_at(period))
        .collect();
    let names: HashMap<&str, &str> = records
        .iter()
        .filter(|record| record.person.is_named())
        .map(|record| (record.id.as_str(), record.person.name.as_str()))
        .collect();
    let titles = Titles {
        names,
        me: request.me_person_id.as_deref(),
        today,
    };
    let views = views(&shown, &titles, replica, &mut incomplete)?;
    output::memories(&views, args, options.json)?;
    ensure!(!incomplete, "memories are incomplete");
    Ok(())
}

fn noon_period(now: DateTime<Local>) -> Period {
    let noon = now
        .date_naive()
        .and_hms_opt(12, 0, 0)
        .and_then(|noon| Local.from_local_datetime(&noon).earliest())
        .unwrap_or(now);
    Period {
        now: noon.timestamp_micros(),
        utc_offset_seconds: noon.offset().fix().local_minus_utc(),
    }
}

fn seed(today: NaiveDate) -> u64 {
    u64::from(today.num_days_from_ce().cast_unsigned())
}

fn albums(replica: &Replica<'_>) -> Result<Vec<Collection>> {
    replica.collections(None, None, |rows| {
        rows.map(|row| {
            let entry = row?;
            entry.value.with_context(|| {
                format!(
                    "cannot list memories: album {} is unavailable, so its hidden files cannot be left out",
                    entry.id
                )
            })
        })
        .collect()
    })
}

fn files(
    replica: &Replica<'_>,
    albums: &MemoryAlbums,
    incomplete: &mut bool,
) -> Result<Vec<MemoryFile>> {
    replica.files(None, None, None, |rows| {
        let mut files = Vec::new();
        for row in rows {
            let entry = row?;
            match entry.file {
                Ok(file) => files.extend(albums.memory_file(
                    &file,
                    &entry.album_ids,
                    local_offset_seconds(file.created_at_micros),
                )),
                Err(error) => {
                    eprintln!("file {}: {error:#}", entry.id);
                    *incomplete = true;
                }
            }
        }
        Ok(files)
    })
}

fn views(
    shown: &[Memory],
    titles: &Titles<'_>,
    replica: &Replica<'_>,
    incomplete: &mut bool,
) -> Result<Vec<MemoryView>> {
    let ids: HashSet<i64> = shown
        .iter()
        .flat_map(|memory| memory.file_ids.iter().copied())
        .collect();
    let files: HashMap<i64, MemoryFileView> = replica.files_with_ids(None, &ids, |rows| {
        let mut files = HashMap::new();
        for row in rows {
            let entry = row?;
            let view = entry.file.and_then(|file| {
                let photo_time = photo_time(&file);
                MemoryFileView::new(&file, photo_time)
            });
            match view {
                Ok(view) => {
                    files.insert(entry.id, view);
                }
                Err(error) => {
                    eprintln!("file {}: {error:#}", entry.id);
                    *incomplete = true;
                }
            }
        }
        Ok(files)
    })?;
    Ok(shown
        .iter()
        .map(|memory| {
            let files = memory
                .file_ids
                .iter()
                .filter_map(|id| files.get(id).cloned())
                .collect();
            MemoryView::new(titles.title(memory), kind(&memory.kind), files)
        })
        .collect())
}

fn kind(kind: &MemoryKind) -> &'static str {
    match kind {
        MemoryKind::OnThisDay => "onThisDay",
        MemoryKind::People(_) => "people",
        MemoryKind::Trip(_) | MemoryKind::Base(_) => "trip",
        MemoryKind::Clip(_) => "theme",
        MemoryKind::Time(_) => "time",
        MemoryKind::Filler { .. } => "yearsAgo",
        MemoryKind::Special(_) => "special",
    }
}

struct Titles<'a> {
    names: HashMap<&'a str, &'a str>,
    me: Option<&'a str>,
    today: NaiveDate,
}

impl Titles<'_> {
    fn title(&self, memory: &Memory) -> String {
        match &memory.kind {
            MemoryKind::OnThisDay => "On this day".to_owned(),
            MemoryKind::People(people) => self.people(people),
            MemoryKind::Trip(trip) => match &trip.name {
                Some(TripName::Place(place)) => format!("Trip to {place}"),
                Some(TripName::Pair { first, second }) => format!("Trip to {first} & {second}"),
                None if trip.year == self.today.year() - 1 => "Last year's trip".to_owned(),
                None => format!("Trip in {}", trip.year),
            },
            MemoryKind::Base(base) => {
                let status = if base.is_current { "current" } else { "old" };
                match &base.location_name {
                    Some(place) => format!("{place} (Base, {status})"),
                    None => format!("Base ({status})"),
                }
            }
            MemoryKind::Clip(theme) => theme_title(*theme).to_owned(),
            MemoryKind::Time(time) => time_title(*time),
            MemoryKind::Filler { years_ago } => years_ago_title(*years_ago),
            MemoryKind::Special(special) => match &special.format {
                SpecialFormat::ThenAndNow(pair) => match &pair.location_name {
                    Some(place) => format!("{place}, then & now"),
                    None => "Then & now".to_owned(),
                },
                SpecialFormat::YearInAFlash { year } => format!("{year} in a flash"),
                SpecialFormat::OneDay(day) => match &day.location_name {
                    Some(place) => format!("One day in {place}"),
                    None => format!(
                        "One day in {} {}",
                        month_name(day.date.month),
                        day.date.year
                    ),
                },
            },
        }
    }

    fn people(&self, people: &PeopleMemory) -> String {
        let is_me = self.me == Some(people.person_id.as_str());
        let name = self
            .names
            .get(people.person_id.as_str())
            .copied()
            .filter(|_| !people.is_unnamed_cluster);
        match (people.memory_type, name) {
            (PeopleMemoryType::Spotlight, _) if is_me => "Spotlight on yourself".to_owned(),
            (PeopleMemoryType::YouAndThem, Some(name)) => format!("You and {name}"),
            (PeopleMemoryType::DoingSomethingTogether, Some(name)) => people.activity.map_or_else(
                || format!("You and {name}"),
                |activity| activity_title(activity, name),
            ),
            (PeopleMemoryType::Spotlight, Some(name)) => match people.birthday {
                None => format!("Spotlight on {name}"),
                Some(Birthday {
                    is_upcoming: false,
                    new_age,
                }) => format!("{name} is {new_age}!"),
                Some(Birthday {
                    is_upcoming: true,
                    new_age,
                }) => format!("{name} turning {new_age} soon"),
            },
            (PeopleMemoryType::LastTimeYouSawThem, Some(name)) => format!("Throwback with {name}"),
            (PeopleMemoryType::YouAndThem, None) => "You two".to_owned(),
            (PeopleMemoryType::DoingSomethingTogether, None) => "Doing it together".to_owned(),
            (PeopleMemoryType::Spotlight, None) => "A familiar face".to_owned(),
            (PeopleMemoryType::LastTimeYouSawThem, None) => "Throwback together".to_owned(),
        }
    }
}

fn activity_title(activity: PeopleActivity, name: &str) -> String {
    match activity {
        PeopleActivity::Admiring => format!("Admiring {name}"),
        PeopleActivity::Embracing => format!("Embracing {name}"),
        PeopleActivity::Party => format!("Party with {name}"),
        PeopleActivity::Hiking => format!("Hiking with {name}"),
        PeopleActivity::Feast => format!("Feasting with {name}"),
        PeopleActivity::Selfies => format!("Selfies with {name}"),
        PeopleActivity::Posing => format!("Posing with {name}"),
        PeopleActivity::Background => format!("Beautiful views with {name}"),
        PeopleActivity::Sports => format!("Sports with {name}"),
        PeopleActivity::Roadtrip => format!("Road trip with {name}"),
    }
}

fn time_title(time: TimeMemory) -> String {
    let in_years = |label: String, years_ago: Option<i32>| match years_ago {
        Some(years_ago) => format!("{label}, {}", years_ago_title(years_ago)),
        None => format!("{label} through the years"),
    };
    match time {
        TimeMemory::Day { date, years_ago } => in_years(short_date(date), years_ago),
        TimeMemory::Month {
            month, years_ago, ..
        } => in_years(month_name(month).to_owned(), years_ago),
        TimeMemory::Week { years_ago: None } => "This week through the years".to_owned(),
        TimeMemory::Week {
            years_ago: Some(years_ago),
        } => format!("This week, {}", years_ago_title(years_ago)),
        TimeMemory::LastWeek => "Last week".to_owned(),
        TimeMemory::LastMonth => "Last month".to_owned(),
    }
}

fn years_ago_title(years_ago: i32) -> String {
    if years_ago == 1 {
        "1 year ago".to_owned()
    } else {
        format!("{years_ago} years ago")
    }
}

fn month_name(month: i32) -> &'static str {
    usize::try_from(month - 1)
        .ok()
        .and_then(|index| MONTHS.get(index))
        .copied()
        .unwrap_or("Unknown month")
}

fn short_date(date: LocalDate) -> String {
    let month = month_name(date.month);
    format!("{} {}", month.get(..3).unwrap_or(month), date.day)
}

fn theme_title(theme: ClipMemoryType) -> &'static str {
    match theme {
        ClipMemoryType::Sunrise => "On the horizon",
        ClipMemoryType::Mountains => "Over the hills",
        ClipMemoryType::Greenery => "The green life",
        ClipMemoryType::Beach => "Sand and sea",
        ClipMemoryType::City => "In the city",
        ClipMemoryType::Moon => "In the moonlight",
        ClipMemoryType::OnTheRoad => "On the road again",
        ClipMemoryType::Food => "Culinary delight",
        ClipMemoryType::Pets => "Furry companions",
        ClipMemoryType::Festivities => "Festive cheer",
        ClipMemoryType::SnowAdventures => "Winter adventures",
        ClipMemoryType::Waterfalls => "Chasing waterfalls",
        ClipMemoryType::Wildlife => "Into the wild",
        ClipMemoryType::Flowers => "Blooming beauties",
        ClipMemoryType::NightLights => "Neon nights",
        ClipMemoryType::Architecture => "Design icons",
        ClipMemoryType::AutumnColors => "Autumn splendor",
        ClipMemoryType::DesertDreams => "Desert dreams",
        ClipMemoryType::Stargazing => "Under the stars",
        ClipMemoryType::Lakeside => "Lakeside calm",
        ClipMemoryType::RainyDays => "Rainy day feels",
        ClipMemoryType::SportsAction => "Game on",
        ClipMemoryType::StreetArt => "Street art stories",
        ClipMemoryType::FamilyMoments => "Family time",
        ClipMemoryType::Fireworks => "Firework finale",
        ClipMemoryType::HistoricSites => "Echoes of history",
        ClipMemoryType::TropicalParadise => "Tropical escapes",
        ClipMemoryType::ForestTrails => "Forest strolls",
        ClipMemoryType::CitySunsets => "City sunset glow",
        ClipMemoryType::ColorfulMarkets => "Vibrant markets",
        ClipMemoryType::CozyCafes => "Cozy cafe corners",
        ClipMemoryType::VintageVibes => "Vintage vibes",
        ClipMemoryType::AerialViews => "Aerial perspectives",
        ClipMemoryType::ArtisticPortraits => "Artful portraits",
        ClipMemoryType::StreetFood => "Street food bites",
        ClipMemoryType::RiverCruises => "River cruise views",
        ClipMemoryType::PlayfulKids => "Playful kids",
        ClipMemoryType::CoastalCliffs => "Cliffs by the sea",
        ClipMemoryType::CandidLaughter => "Burst of laughter",
        ClipMemoryType::GroupSelfies => "All of us",
        ClipMemoryType::BirthdayJoy => "Birthday joy",
        ClipMemoryType::WeddingMoments => "Wedding day glow",
        ClipMemoryType::GoldenHourPortraits => "Golden hour faces",
        ClipMemoryType::ConcertNights => "Concert nights",
        ClipMemoryType::PoolDays => "Poolside days",
        ClipMemoryType::PicnicDays => "Picnic memories",
        ClipMemoryType::CampingMoments => "Campfire moments",
        ClipMemoryType::BabySmiles => "Baby smiles",
    }
}

#[cfg(test)]
mod tests {
    use ente_location::Coordinate;
    use ente_photos::memories::{MemoryBoundary, TripMemory};

    use super::*;

    fn title(kind: MemoryKind) -> String {
        let titles = Titles {
            names: HashMap::from([("ada", "Ada"), ("me", "Me")]),
            me: Some("me"),
            today: NaiveDate::from_ymd_opt(2026, 12, 9).unwrap(),
        };
        titles.title(&Memory {
            kind,
            file_ids: Vec::new(),
            first_date_to_show: MemoryBoundary::Timestamp(0),
            last_date_to_show: MemoryBoundary::Timestamp(0),
        })
    }

    fn people(
        person_id: &str,
        memory_type: PeopleMemoryType,
        activity: Option<PeopleActivity>,
        birthday: Option<Birthday>,
    ) -> MemoryKind {
        MemoryKind::People(PeopleMemory {
            person_id: person_id.to_owned(),
            is_unnamed_cluster: false,
            memory_type,
            activity,
            birthday,
        })
    }

    fn trip(name: Option<TripName>, year: i32) -> MemoryKind {
        MemoryKind::Trip(TripMemory {
            location: Coordinate::new(0.0, 0.0),
            name,
            year,
            key: String::new(),
        })
    }

    #[test]
    fn people_are_named_unless_the_memory_is_about_you() {
        let birthday = |is_upcoming| {
            Some(Birthday {
                is_upcoming,
                new_age: 30,
            })
        };
        for (kind, expected) in [
            (
                people("ada", PeopleMemoryType::Spotlight, None, None),
                "Spotlight on Ada",
            ),
            (
                people("ada", PeopleMemoryType::Spotlight, None, birthday(false)),
                "Ada is 30!",
            ),
            (
                people("ada", PeopleMemoryType::Spotlight, None, birthday(true)),
                "Ada turning 30 soon",
            ),
            (
                people("ada", PeopleMemoryType::YouAndThem, None, birthday(false)),
                "You and Ada",
            ),
            (
                people(
                    "ada",
                    PeopleMemoryType::DoingSomethingTogether,
                    Some(PeopleActivity::Background),
                    None,
                ),
                "Beautiful views with Ada",
            ),
            (
                people("ada", PeopleMemoryType::LastTimeYouSawThem, None, None),
                "Throwback with Ada",
            ),
            (
                people("me", PeopleMemoryType::Spotlight, None, None),
                "Spotlight on yourself",
            ),
            (
                people("me", PeopleMemoryType::YouAndThem, None, None),
                "You and Me",
            ),
            (
                people("unnamed", PeopleMemoryType::Spotlight, None, None),
                "A familiar face",
            ),
            (
                people("unnamed", PeopleMemoryType::YouAndThem, None, None),
                "You two",
            ),
        ] {
            assert_eq!(title(kind), expected);
        }
    }

    #[test]
    fn trips_are_named_by_place_or_year() {
        let place = |name: &str| Some(TripName::Place(name.to_owned()));
        let pair = Some(TripName::Pair {
            first: "Kyoto".to_owned(),
            second: "Osaka".to_owned(),
        });
        assert_eq!(title(trip(place("Lisbon"), 2020)), "Trip to Lisbon");
        assert_eq!(title(trip(pair, 2020)), "Trip to Kyoto & Osaka");
        assert_eq!(title(trip(None, 2025)), "Last year's trip");
        assert_eq!(title(trip(None, 2024)), "Trip in 2024");
    }

    #[test]
    fn dates_read_like_the_app_in_english() {
        let date = LocalDate {
            year: 2023,
            month: 3,
            day: 7,
        };
        for (kind, expected) in [
            (
                TimeMemory::Day {
                    date,
                    years_ago: Some(3),
                },
                "Mar 7, 3 years ago",
            ),
            (
                TimeMemory::Day {
                    date,
                    years_ago: None,
                },
                "Mar 7 through the years",
            ),
            (
                TimeMemory::Month {
                    year: 2023,
                    month: 9,
                    years_ago: Some(1),
                },
                "September, 1 year ago",
            ),
            (
                TimeMemory::Week { years_ago: Some(2) },
                "This week, 2 years ago",
            ),
            (
                TimeMemory::Week { years_ago: None },
                "This week through the years",
            ),
            (TimeMemory::LastMonth, "Last month"),
        ] {
            assert_eq!(title(MemoryKind::Time(kind)), expected);
        }
        assert_eq!(title(MemoryKind::Filler { years_ago: 1 }), "1 year ago");
        assert_eq!(title(MemoryKind::OnThisDay), "On this day");
        assert_eq!(
            title(MemoryKind::Clip(ClipMemoryType::Beach)),
            "Sand and sea"
        );
    }

    #[test]
    fn every_run_on_a_day_sees_that_day_at_noon() {
        let at = |day: u32, hour: u32| {
            let time = NaiveDate::from_ymd_opt(2026, 12, day)
                .unwrap()
                .and_hms_opt(hour, 0, 0)
                .unwrap();
            Local.from_local_datetime(&time).earliest().unwrap()
        };
        let noon = noon_period(at(9, 12));
        assert_eq!(noon.now, at(9, 12).timestamp_micros());
        assert_eq!(noon_period(at(9, 0)), noon);
        assert_eq!(noon_period(at(9, 23)), noon);
        assert_ne!(noon_period(at(10, 0)), noon);
    }

    #[test]
    fn the_seed_changes_every_day() {
        let day = NaiveDate::from_ymd_opt(2026, 12, 9).unwrap();
        assert_eq!(seed(day), seed(day));
        assert_ne!(seed(day), seed(day.succ_opt().unwrap()));
    }
}
