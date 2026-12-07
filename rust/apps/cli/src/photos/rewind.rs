use std::collections::HashMap;

use anyhow::{Context, Result, ensure};
use chrono::{Datelike, Local, NaiveDate, Offset};
use ente_core::Session;
use ente_photos::{
    collections::Collection,
    memories::CityLookup,
    people::person_links,
    rewind::{
        self, NewFaces, PeopleRace, Places, RewindAlbums, RewindBadge, RewindColour, RewindFile,
        RewindReport, RewindRequest, RewindState, RewindStatus, Tour, WeeklyHabit, rewind_people,
    },
};
use serde::Serialize;

use crate::{
    args::{Options, RewindArgs},
    output::{self, escape_controls},
};

use super::{
    local_offset_seconds, ml,
    people::{self, Record},
    places,
    replica::Replica,
    sync_files,
};

const WEEKDAYS: [&str; 7] = [
    "monday",
    "tuesday",
    "wednesday",
    "thursday",
    "friday",
    "saturday",
    "sunday",
];
const LAST_DAY_OF_PREVIOUS_SEASON: u32 = 17;

pub async fn report(
    args: &RewindArgs,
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
    let year = args.year.unwrap_or_else(|| default_year(now.date_naive()));
    let album_roles = RewindAlbums::new(session.user_id, &albums(replica)?);
    let files = files(replica, &album_roles, &mut incomplete)?;
    let records = if cache.is_some() {
        people::records(replica.db, &mut incomplete)?
    } else {
        Vec::new()
    };
    let (persons, me_person_id) = rewind_people(
        records
            .iter()
            .map(|record| (record.id.as_str(), &record.person)),
        email,
    );
    let request = RewindRequest {
        year,
        now: now.timestamp_micros(),
        utc_offset_seconds: now.offset().fix().local_minus_utc(),
        local_gallery_mode: false,
        files,
        people: persons,
        me_person_id,
        just_clustered: true,
    };
    let index = match places::open(options.offline).await {
        Ok(index) => Some(index),
        Err(error) => {
            eprintln!("places and tour are left out: {error:#}");
            incomplete = true;
            None
        }
    };
    let cities = index.as_ref().map(|index| index as &dyn CityLookup);
    let state = match cache {
        Some(cache) => {
            let scope = request.files.iter().map(|file| file.id).collect();
            cache.download(replica, &scope, session, options).await?;
            let missing = cache.pending()?.intersection(&scope).count();
            incomplete |= ml::report_missing(missing, options);
            let links = person_links(records.iter().map(Record::entry));
            cache.rewind(&request, &links, cities)?
        }
        None => rewind::compute_rewind(&request, None, cities, None)?,
    };
    let names: HashMap<&str, &str> = records
        .iter()
        .map(|record| (record.id.as_str(), record.person.name.as_str()))
        .collect();
    let view = RewindView::new(&state, &names);
    if options.json {
        output::json(&view)?;
    } else {
        view.write()?;
    }
    ensure!(!incomplete, "Rewind report is incomplete");
    Ok(())
}

fn default_year(today: NaiveDate) -> i32 {
    if today.month() == 1 && today.day() <= LAST_DAY_OF_PREVIOUS_SEASON {
        today.year() - 1
    } else {
        today.year()
    }
}

fn albums(replica: &Replica<'_>) -> Result<Vec<Collection>> {
    replica.collections(None, None, |rows| {
        rows.map(|row| {
            let entry = row?;
            entry.value.with_context(|| {
                format!(
                    "cannot compute Rewind: album {} is unavailable, so its hidden files cannot be left out",
                    entry.id
                )
            })
        })
        .collect()
    })
}

fn files(
    replica: &Replica<'_>,
    albums: &RewindAlbums,
    incomplete: &mut bool,
) -> Result<Vec<RewindFile>> {
    replica.files(None, None, None, |rows| {
        let mut files = Vec::new();
        for row in rows {
            let entry = row?;
            match entry.file {
                Ok(file) => files.extend(albums.rewind_file(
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

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct RewindView {
    year: i32,
    ml_coverage_percent: Option<u32>,
    chapters: Chapters,
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct Chapters {
    totals: Option<TotalsView>,
    color: Option<ColorView>,
    places: Option<PlacesView>,
    spots: Option<SpotsView>,
    busiest_day: Option<DayView>,
    favorites: Option<FavoritesView>,
    weekly_habit: Option<WeeklyHabitView>,
    badge: Option<BadgeView>,
    scrapbook: Option<PicksView>,
    finale: Option<PicksView>,
    tour: Option<TourView>,
    people_race: Option<PeopleRaceView>,
    new_faces: Option<NewFacesView>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct TotalsView {
    files: u32,
    top_percent: Option<u32>,
    file_ids: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ColorView {
    color: String,
    percent: u32,
    file_ids: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PlacesView {
    distance_km: u32,
    cities: Vec<CityView>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CityView {
    name: String,
    country: String,
    file_count: u32,
    file_ids: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SpotsView {
    spot_count: u32,
    file_count: u32,
    file_ids: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DayView {
    date: String,
    file_count: u32,
    file_ids: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct FavoritesView {
    file_count: u32,
    file_ids: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct WeeklyHabitView {
    weekday: &'static str,
    hour: u32,
    percent: u32,
    hour_file_ids: Vec<String>,
    file_ids: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct BadgeView {
    id: String,
    value: Option<u32>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PicksView {
    file_ids: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct TourView {
    city_count: u32,
    country_count: u32,
    stops: Vec<StopView>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct StopView {
    city: String,
    country_code: String,
    date: String,
    file_count: u32,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct PeopleRaceView {
    people: Vec<RacerView>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct RacerView {
    person_id: String,
    name: String,
    file_count: u32,
    monthly_counts: Vec<u32>,
    face_ids: Vec<String>,
    file_ids: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct NewFacesView {
    count: u32,
    faces: Vec<NewFaceView>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct NewFaceView {
    person_id: String,
    name: String,
    face_ids: Vec<String>,
    file_ids: Vec<String>,
}

impl RewindView {
    fn new(state: &RewindState, names: &HashMap<&str, &str>) -> Self {
        let chapters = match &state.status {
            RewindStatus::Ready { report } => Chapters::new(report, state.year, names),
            RewindStatus::NothingToShow => Chapters::default(),
        };
        Self {
            year: state.year,
            ml_coverage_percent: state
                .ml_coverage
                .map(|coverage| (coverage * 100.0).round() as u32),
            chapters,
        }
    }

    fn write(&self) -> Result<()> {
        let chapters = self.chapters.fields();
        if chapters.is_empty() {
            println!("Nothing to show for {}.", self.year);
            return Ok(());
        }
        let mut fields = vec![("Year", self.year.to_string())];
        fields.extend(chapters);
        fields.extend(
            self.ml_coverage_percent
                .map(|percent| ("ML coverage", format!("{percent}%"))),
        );
        output::write_fields(&fields)
    }
}

impl Chapters {
    fn fields(&self) -> Vec<(&'static str, String)> {
        let Chapters {
            totals,
            color,
            places,
            spots,
            busiest_day,
            favorites,
            weekly_habit,
            badge,
            scrapbook,
            finale,
            tour,
            people_race,
            new_faces,
        } = self;
        let files = |count: u32| format!("{count} files");
        [
            (
                "Files",
                totals.as_ref().map(|totals| match totals.top_percent {
                    Some(top) => format!("{} (top {top}% of Ente users)", totals.files),
                    None => totals.files.to_string(),
                }),
            ),
            (
                "Color",
                color.as_ref().map(|color| {
                    format!("{} ({}% of classified photos)", color.color, color.percent)
                }),
            ),
            (
                "Places",
                places.as_ref().map(|places| {
                    let cities: Vec<String> = places
                        .cities
                        .iter()
                        .map(|city| escape_controls(&city.name))
                        .collect();
                    format!("{} ({} km)", cities.join(", "), places.distance_km)
                }),
            ),
            (
                "Spots",
                spots.as_ref().map(|spots| {
                    format!("{} spots, {}", spots.spot_count, files(spots.file_count))
                }),
            ),
            (
                "Busiest day",
                busiest_day
                    .as_ref()
                    .map(|day| format!("{} ({})", day.date, files(day.file_count))),
            ),
            (
                "Favorites",
                favorites
                    .as_ref()
                    .map(|favorites| files(favorites.file_count)),
            ),
            (
                "Weekly habit",
                weekly_habit.as_ref().map(|habit| {
                    let mut weekday = habit.weekday.to_owned();
                    if let Some(initial) = weekday.get_mut(..1) {
                        initial.make_ascii_uppercase();
                    }
                    format!(
                        "{weekday} ({}% of photos and videos), mostly at {:02}:00",
                        habit.percent, habit.hour
                    )
                }),
            ),
            (
                "Badge",
                badge.as_ref().map(|badge| match badge.value {
                    Some(value) => format!("{} ({value})", badge.id),
                    None => badge.id.clone(),
                }),
            ),
            (
                "Scrapbook",
                scrapbook
                    .as_ref()
                    .map(|picks| format!("{} picks", picks.file_ids.len())),
            ),
            (
                "Finale",
                finale
                    .as_ref()
                    .map(|picks| format!("{} picks", picks.file_ids.len())),
            ),
            (
                "Tour",
                tour.as_ref().map(|tour| {
                    format!(
                        "{} stops in {} cities and {} countries",
                        tour.stops.len(),
                        tour.city_count,
                        tour.country_count
                    )
                }),
            ),
            (
                "People race",
                people_race.as_ref().map(|race| {
                    let people: Vec<String> = race
                        .people
                        .iter()
                        .map(|person| {
                            format!("{} ({})", escape_controls(&person.name), person.file_count)
                        })
                        .collect();
                    people.join(", ")
                }),
            ),
            (
                "New faces",
                new_faces.as_ref().map(|new_faces| {
                    let names: Vec<String> = new_faces
                        .faces
                        .iter()
                        .map(|face| escape_controls(&face.name))
                        .collect();
                    format!("{} ({})", new_faces.count, names.join(", "))
                }),
            ),
        ]
        .into_iter()
        .filter_map(|(name, value)| value.map(|value| (name, value)))
        .collect()
    }

    fn new(report: &RewindReport, year: i32, names: &HashMap<&str, &str>) -> Self {
        let date = |month: u32, day: u32| format!("{year:04}-{month:02}-{day:02}");
        let name = |person_id: &str| names.get(person_id).copied().unwrap_or_default().to_owned();
        Self {
            totals: report.totals.as_ref().map(|totals| TotalsView {
                files: totals.files,
                top_percent: totals.top_percent,
                file_ids: ids(&totals.file_ids),
            }),
            color: report.colour.as_ref().map(|colour| ColorView {
                color: color_name(colour.colour).to_owned(),
                percent: colour.percent,
                file_ids: ids(&colour.file_ids),
            }),
            places: report.places.as_ref().map(places_view),
            spots: report.spots.as_ref().map(|spots| SpotsView {
                spot_count: spots.spot_count,
                file_count: spots.photo_count,
                file_ids: ids(&spots.file_ids),
            }),
            busiest_day: report.busiest_day.as_ref().map(|day| DayView {
                date: date(day.month, day.day),
                file_count: day.photo_count,
                file_ids: ids(&day.file_ids),
            }),
            favorites: report.favourites.as_ref().map(|favourites| FavoritesView {
                file_count: favourites.photo_count,
                file_ids: ids(&favourites.file_ids),
            }),
            weekly_habit: report.weekly_habit.as_ref().map(weekly_habit_view),
            badge: report.badge.map(|badge| BadgeView {
                id: badge_name(badge.id).to_owned(),
                value: badge.value,
            }),
            scrapbook: report.scrapbook.as_ref().map(|scrapbook| PicksView {
                file_ids: ids(&scrapbook.file_ids),
            }),
            finale: report.finale.as_ref().map(|finale| PicksView {
                file_ids: ids(&finale.file_ids),
            }),
            tour: report.tour.as_ref().map(|tour| tour_view(tour, date)),
            people_race: report
                .people_race
                .as_ref()
                .map(|race| people_race_view(race, name)),
            new_faces: report
                .new_faces
                .as_ref()
                .map(|new_faces| new_faces_view(new_faces, name)),
        }
    }
}

fn places_view(places: &Places) -> PlacesView {
    PlacesView {
        distance_km: places.distance_km,
        cities: places
            .cities
            .iter()
            .map(|city| CityView {
                name: city.name.clone(),
                country: city.country.clone(),
                file_count: city.photo_count,
                file_ids: ids(&city.file_ids),
            })
            .collect(),
    }
}

fn weekly_habit_view(habit: &WeeklyHabit) -> WeeklyHabitView {
    WeeklyHabitView {
        weekday: habit
            .weekday
            .checked_sub(1)
            .and_then(|index| WEEKDAYS.get(index as usize))
            .copied()
            .unwrap_or_default(),
        hour: habit.hour,
        percent: habit.percent,
        hour_file_ids: ids(&habit.hour_file_ids),
        file_ids: ids(&habit.file_ids),
    }
}

fn tour_view(tour: &Tour, date: impl Fn(u32, u32) -> String) -> TourView {
    TourView {
        city_count: tour.city_count,
        country_count: tour.country_count,
        stops: tour
            .stops
            .iter()
            .map(|stop| StopView {
                city: stop.city.clone(),
                country_code: stop.country_code.clone(),
                date: date(stop.month, stop.day),
                file_count: stop.photo_count,
            })
            .collect(),
    }
}

fn people_race_view(race: &PeopleRace, name: impl Fn(&str) -> String) -> PeopleRaceView {
    PeopleRaceView {
        people: race
            .people
            .iter()
            .map(|person| RacerView {
                person_id: person.person_id.clone(),
                name: name(&person.person_id),
                file_count: person.photo_count,
                monthly_counts: person.monthly_counts.clone(),
                face_ids: person.face_ids.clone(),
                file_ids: ids(&person.file_ids),
            })
            .collect(),
    }
}

fn new_faces_view(new_faces: &NewFaces, name: impl Fn(&str) -> String) -> NewFacesView {
    NewFacesView {
        count: new_faces.count,
        faces: new_faces
            .faces
            .iter()
            .filter_map(|face| {
                let person_id = face.person_id.clone()?;
                Some(NewFaceView {
                    name: name(&person_id),
                    person_id,
                    face_ids: face.face_ids.clone(),
                    file_ids: ids(&face.file_ids),
                })
            })
            .collect(),
    }
}

fn ids(ids: &[i64]) -> Vec<String> {
    ids.iter().map(i64::to_string).collect()
}

fn color_name(colour: RewindColour) -> &'static str {
    match colour {
        RewindColour::CherryBomb => "cherryBomb",
        RewindColour::TangerinePop => "tangerinePop",
        RewindColour::LemonDrop => "lemonDrop",
        RewindColour::Pistachio => "pistachio",
        RewindColour::BerryBlue => "berryBlue",
        RewindColour::LavenderFizz => "lavenderFizz",
        RewindColour::Bubblegum => "bubblegum",
        RewindColour::HotCocoa => "hotCocoa",
        RewindColour::Marshmallow => "marshmallow",
        RewindColour::MidnightCola => "midnightCola",
    }
}

fn badge_name(badge: RewindBadge) -> &'static str {
    match badge {
        RewindBadge::SunChaser => "sunChaser",
        RewindBadge::ConsistencyChamp => "consistencyChamp",
        RewindBadge::UnpaidPhotographer => "unpaidPhotographer",
        RewindBadge::MainCharacter => "mainCharacter",
        RewindBadge::EarlyBird => "earlyBird",
        RewindBadge::NightOwl => "nightOwl",
        RewindBadge::WeekendStar => "weekendStar",
        RewindBadge::Pawparazzi => "pawparazzi",
        RewindBadge::Foodie => "foodie",
        RewindBadge::PlantParent => "plantParent",
        RewindBadge::BuildingBuff => "buildingBuff",
        RewindBadge::ScreenshotCollector => "screenshotCollector",
        RewindBadge::HobbyHopper => "hobbyHopper",
        RewindBadge::IndoorKid => "indoorKid",
        RewindBadge::OutOfOffice => "outOfOffice",
        RewindBadge::FullThrottle => "fullThrottle",
        RewindBadge::EventHopper => "eventHopper",
        RewindBadge::AlwaysRolling => "alwaysRolling",
        RewindBadge::FitCheck => "fitCheck",
        RewindBadge::ArtLover => "artLover",
        RewindBadge::LimitedEdition => "limitedEdition",
        RewindBadge::HappySnapper => "happySnapper",
        RewindBadge::OpeningCredits => "openingCredits",
        RewindBadge::GuestStar => "guestStar",
        RewindBadge::MixedBag => "mixedBag",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_default_year_stays_on_last_year_until_its_season_ends() {
        let day = |year, month, day| NaiveDate::from_ymd_opt(year, month, day).unwrap();
        assert_eq!(default_year(day(2027, 1, 1)), 2026);
        assert_eq!(default_year(day(2027, 1, 17)), 2026);
        assert_eq!(default_year(day(2027, 1, 18)), 2027);
        assert_eq!(default_year(day(2026, 12, 31)), 2026);
    }

    #[test]
    fn text_lines_name_the_weekday_share_and_the_new_face_count() {
        let chapters = Chapters {
            weekly_habit: Some(WeeklyHabitView {
                weekday: "saturday",
                hour: 11,
                percent: 24,
                hour_file_ids: Vec::new(),
                file_ids: Vec::new(),
            }),
            new_faces: Some(NewFacesView {
                count: 14,
                faces: ["Ada", "Grace"]
                    .map(|name| NewFaceView {
                        person_id: name.to_lowercase(),
                        name: name.to_owned(),
                        face_ids: Vec::new(),
                        file_ids: Vec::new(),
                    })
                    .into(),
            }),
            ..Chapters::default()
        };
        assert_eq!(
            chapters.fields(),
            [
                (
                    "Weekly habit",
                    "Saturday (24% of photos and videos), mostly at 11:00".to_owned()
                ),
                ("New faces", "14 (Ada, Grace)".to_owned()),
            ]
        );
        assert!(Chapters::default().fields().is_empty());
    }

    #[test]
    fn json_projects_every_chapter_with_string_ids_and_dates() {
        use ente_photos::rewind::{
            Badge, BusiestDay, ColourOfTheYear, Favourites, Finale, NewFace, REWIND_VERSION,
            RacePerson, RewindCity, Scrapbook, Spots, Totals, TourStop,
        };
        use serde_json::json;

        let report = RewindReport {
            totals: Some(Totals {
                files: 120,
                top_percent: Some(10),
                file_ids: vec![1, 2],
            }),
            colour: Some(ColourOfTheYear {
                colour: RewindColour::HotCocoa,
                percent: 31,
                file_ids: vec![3],
            }),
            places: Some(Places {
                cities: vec![RewindCity {
                    name: "Lisbon".to_owned(),
                    country: "Portugal".to_owned(),
                    photo_count: 4,
                    file_ids: vec![4],
                }],
                distance_km: 270,
            }),
            spots: Some(Spots {
                spot_count: 3,
                photo_count: 15,
                file_ids: vec![5],
            }),
            busiest_day: Some(BusiestDay {
                month: 6,
                day: 4,
                photo_count: 12,
                file_ids: vec![6],
            }),
            favourites: Some(Favourites {
                photo_count: 7,
                file_ids: vec![7],
            }),
            weekly_habit: Some(WeeklyHabit {
                weekday: 1,
                hour: 9,
                percent: 22,
                hour_file_ids: vec![8],
                file_ids: vec![9],
            }),
            badge: Some(Badge {
                id: RewindBadge::EarlyBird,
                value: Some(40),
            }),
            scrapbook: Some(Scrapbook { file_ids: vec![10] }),
            finale: Some(Finale { file_ids: vec![11] }),
            tour: Some(Tour {
                stops: vec![TourStop {
                    city: "Porto".to_owned(),
                    country_code: "PT".to_owned(),
                    month: 11,
                    day: 30,
                    photo_count: 5,
                }],
                city_count: 2,
                country_count: 1,
            }),
            people_race: Some(PeopleRace {
                people: vec![RacePerson {
                    person_id: "ada".to_owned(),
                    photo_count: 30,
                    monthly_counts: vec![1, 2],
                    face_ids: vec!["12_0".to_owned()],
                    file_ids: vec![12],
                }],
            }),
            new_faces: Some(NewFaces {
                count: 1,
                faces: vec![NewFace {
                    person_id: Some("grace".to_owned()),
                    cluster_id: None,
                    face_ids: vec!["13_0".to_owned()],
                    file_ids: vec![13],
                }],
            }),
            ..RewindReport::default()
        };
        let state = RewindState {
            year: 2025,
            version: REWIND_VERSION,
            computed_at: 0,
            local_gallery_mode: false,
            ml_coverage: Some(0.5),
            ml_chapters_pending: false,
            is_final: false,
            status: RewindStatus::Ready {
                report: Box::new(report),
            },
        };
        let names = HashMap::from([("ada", "Ada"), ("grace", "Grace")]);

        assert_eq!(
            serde_json::to_value(RewindView::new(&state, &names)).unwrap(),
            json!({
                "year": 2025,
                "mlCoveragePercent": 50,
                "chapters": {
                    "totals": {"files": 120, "topPercent": 10, "fileIds": ["1", "2"]},
                    "color": {"color": "hotCocoa", "percent": 31, "fileIds": ["3"]},
                    "places": {
                        "distanceKm": 270,
                        "cities": [{"name": "Lisbon", "country": "Portugal", "fileCount": 4, "fileIds": ["4"]}],
                    },
                    "spots": {"spotCount": 3, "fileCount": 15, "fileIds": ["5"]},
                    "busiestDay": {"date": "2025-06-04", "fileCount": 12, "fileIds": ["6"]},
                    "favorites": {"fileCount": 7, "fileIds": ["7"]},
                    "weeklyHabit": {
                        "weekday": "monday",
                        "hour": 9,
                        "percent": 22,
                        "hourFileIds": ["8"],
                        "fileIds": ["9"],
                    },
                    "badge": {"id": "earlyBird", "value": 40},
                    "scrapbook": {"fileIds": ["10"]},
                    "finale": {"fileIds": ["11"]},
                    "tour": {
                        "cityCount": 2,
                        "countryCount": 1,
                        "stops": [{"city": "Porto", "countryCode": "PT", "date": "2025-11-30", "fileCount": 5}],
                    },
                    "peopleRace": {
                        "people": [{
                            "personId": "ada",
                            "name": "Ada",
                            "fileCount": 30,
                            "monthlyCounts": [1, 2],
                            "faceIds": ["12_0"],
                            "fileIds": ["12"],
                        }],
                    },
                    "newFaces": {
                        "count": 1,
                        "faces": [{"personId": "grace", "name": "Grace", "faceIds": ["13_0"], "fileIds": ["13"]}],
                    },
                },
            })
        );
        let sunday = WeeklyHabit {
            weekday: 7,
            hour: 0,
            percent: 0,
            hour_file_ids: Vec::new(),
            file_ids: Vec::new(),
        };
        assert_eq!(weekly_habit_view(&sunday).weekday, "sunday");
    }

    #[test]
    fn color_and_badge_names_are_camel_case() {
        assert_eq!(color_name(RewindColour::BerryBlue), "berryBlue");
        assert_eq!(color_name(RewindColour::MidnightCola), "midnightCola");
        assert_eq!(badge_name(RewindBadge::OutOfOffice), "outOfOffice");
        assert_eq!(badge_name(RewindBadge::MixedBag), "mixedBag");
    }
}
