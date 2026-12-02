mod homes;
mod naming;

use std::collections::{HashMap, HashSet};
use std::mem;

use ente_location::{Coordinate, CountryCode};

use homes::Homes;

use super::{Base, Trip, TripAnalysis};
use crate::memories::calendar::MICROS_PER_DAY;
use crate::memories::geo::{Located, cluster_by_location, mean_location};
use crate::memories::input::{CityLookup, Period};
use crate::memories::photo::Photo;
use crate::memories::places::Places;

const AWAY_MIN_KM: f64 = 50.0;
const OVERNIGHT_TRIP_MIN_PHOTOS: usize = 10;
const DAY_TRIP_MIN_PHOTOS: usize = 15;
const MAX_PHOTO_GAP_DAYS: i64 = 3;
const MAX_PHOTO_GAP_ABROAD_DAYS: i64 = 7;
const LONG_TRIP_DAYS: i64 = 30;
const DESTINATION_RADIUS_KM: f64 = 25.0;
const FREQUENT_VISITS: usize = 4;
const FREQUENT_WINDOW_DAYS: i64 = 182;
const SHARED_PHOTO_MAX_KM: f64 = 50.0;
const MAIN_PLACE_SHARE: f64 = 0.05;

#[derive(Clone, Copy)]
struct Placed<'p> {
    member: Located<'p>,
    urban_center: Option<u32>,
    country: Option<CountryCode>,
    joined: bool,
}

pub(in crate::memories) fn analyze<'p>(
    photos: &[Photo],
    located: &[Located<'p>],
    period: Period,
    places: &Places,
    lookup: Option<&dyn CityLookup>,
) -> TripAnalysis<'p> {
    let (own, shared) = by_owner(
        placed(located, places, lookup),
        photos.iter().any(|photo| !photo.shared),
    );
    let homes = Homes::detect(&own, lookup);
    let today = period.today().days_since_epoch();
    let bases = homes
        .areas()
        .into_iter()
        .map(|area| Base {
            members: area
                .iter()
                .flat_map(|home| home.members.iter().copied())
                .collect(),
            location: area[0].center,
            is_current: area.iter().any(|home| home.covers(today)),
        })
        .collect();
    let trips = trips(&own, &shared, &homes)
        .into_iter()
        .map(|points| {
            let members: Vec<Located> = points.iter().map(|point| point.member).collect();
            let mut trip = Trip::new(
                members.clone(),
                members,
                center(&points),
                points[0].member.photo,
                points[points.len() - 1].member.photo,
            );
            let home_countries = homes.countries_on(points[0].member.photo.date.days_since_epoch());
            trip.location_name = naming::trip_name(&points, places, &home_countries, lookup);
            trip
        })
        .collect();
    TripAnalysis { bases, trips }
}

fn placed<'p>(
    located: &[Located<'p>],
    places: &Places,
    lookup: Option<&dyn CityLookup>,
) -> Vec<Placed<'p>> {
    let coordinates: Vec<Coordinate> = located.iter().map(|member| member.location).collect();
    let urban_centers = lookup.map(|lookup| lookup.urban_centers(&coordinates));
    let countries = lookup.map(|lookup| lookup.countries(&coordinates));
    located
        .iter()
        .enumerate()
        .map(|(index, &member)| {
            let polygon = countries
                .as_ref()
                .and_then(|countries| countries.get(index).copied().flatten());
            let city = places.country_code(member.photo.id);
            Placed {
                member,
                urban_center: urban_centers
                    .as_ref()
                    .and_then(|urban_centers| urban_centers.get(index).copied().flatten()),
                country: match (polygon, city) {
                    (Some(polygon), Some(city)) if polygon != city => None,
                    (polygon, city) => polygon.or(city),
                },
                joined: false,
            }
        })
        .collect()
}

fn by_owner(points: Vec<Placed>, has_own_photos: bool) -> (Vec<Placed>, Vec<Placed>) {
    if !has_own_photos {
        return (points, Vec::new());
    }
    let (shared, own): (Vec<Placed>, Vec<Placed>) = points
        .into_iter()
        .partition(|point| point.member.photo.shared);
    (own, shared)
}

fn trips<'p>(own: &[Placed<'p>], shared: &[Placed<'p>], homes: &Homes) -> Vec<Vec<Placed<'p>>> {
    let mut visits = away_visits(own, homes);
    join_shared(&mut visits, shared);
    visits.retain(|visit| visit.len() >= OVERNIGHT_TRIP_MIN_PHOTOS);
    let frequent = frequent_visits(&visits);
    visits
        .into_iter()
        .zip(frequent)
        .filter(|(_, frequent)| !frequent)
        .flat_map(|(visit, _)| country_legs(visit))
        .filter(|leg| is_trip(leg))
        .flat_map(|leg| without_home_ends(leg, homes))
        .filter_map(|(piece, qualifying)| without_stray_ends(piece, &qualifying))
        .collect()
}

fn away_visits<'p>(points: &[Placed<'p>], homes: &Homes) -> Vec<Vec<Placed<'p>>> {
    let mut visits = Vec::new();
    let mut visit: Vec<Placed> = Vec::new();
    let mut country = None;
    for &point in points {
        if homes.contains(&point) {
            if !visit.is_empty() {
                visits.push(mem::take(&mut visit));
            }
            continue;
        }
        if let Some(last) = visit.last() {
            let abroad = point.country.is_some_and(|point_country| {
                country == Some(point_country)
                    && !homes
                        .countries_on(point.member.photo.date.days_since_epoch())
                        .contains(&point_country)
            });
            let max_gap_days = if abroad {
                MAX_PHOTO_GAP_ABROAD_DAYS
            } else {
                MAX_PHOTO_GAP_DAYS
            };
            if point.member.photo.creation_time - last.member.photo.creation_time
                > max_gap_days * MICROS_PER_DAY
            {
                visits.push(mem::take(&mut visit));
            }
        }
        if visit.is_empty() {
            country = None;
        }
        country = point.country.or(country);
        visit.push(point);
    }
    if !visit.is_empty() {
        visits.push(visit);
    }
    visits
}

fn join_shared<'p>(visits: &mut [Vec<Placed<'p>>], shared: &[Placed<'p>]) {
    let mut joined: Vec<Vec<Placed<'p>>> = vec![Vec::new(); visits.len()];
    for &point in shared {
        let time = point.member.photo.creation_time;
        let Some(index) = visits
            .partition_point(|visit| visit[0].member.photo.creation_time <= time)
            .checked_sub(1)
        else {
            continue;
        };
        let visit = &visits[index];
        if time > visit[visit.len() - 1].member.photo.creation_time {
            continue;
        }
        let next = visit.partition_point(|own| own.member.photo.creation_time < time);
        if let Some(nearest) = visit[next.saturating_sub(1)..(next + 1).min(visit.len())]
            .iter()
            .min_by_key(|own| (own.member.photo.creation_time - time).abs())
            && nearest.member.location.distance_km(point.member.location) <= SHARED_PHOTO_MAX_KM
        {
            joined[index].push(Placed {
                joined: true,
                ..point
            });
        }
    }
    for (visit, joined) in visits.iter_mut().zip(joined) {
        if !joined.is_empty() {
            visit.extend(joined);
            visit.sort_by_key(|point| (point.member.photo.creation_time, point.member.photo.id));
        }
    }
}

fn frequent_visits(visits: &[Vec<Placed>]) -> Vec<bool> {
    let centers: Vec<Located> = visits
        .iter()
        .map(|visit| Located {
            photo: visit[0].member.photo,
            location: center(visit),
        })
        .collect();
    let mut destination_of: HashMap<i64, usize> = HashMap::new();
    for (destination, cluster) in
        cluster_by_location(centers.iter().copied(), DESTINATION_RADIUS_KM)
            .iter()
            .enumerate()
    {
        for member in &cluster.members {
            destination_of.insert(member.photo.id, destination);
        }
    }
    let mut starts: HashMap<usize, Vec<i64>> = HashMap::new();
    for visit in visits {
        starts
            .entry(destination_of[&visit[0].member.photo.id])
            .or_default()
            .push(visit[0].member.photo.creation_time);
    }
    let window = FREQUENT_WINDOW_DAYS * MICROS_PER_DAY;
    visits
        .iter()
        .map(|visit| {
            let start = visit[0].member.photo.creation_time;
            let others = &starts[&destination_of[&visit[0].member.photo.id]];
            let first = others.partition_point(|&other| other < start - window);
            let last = others.partition_point(|&other| other <= start + window);
            last - first >= FREQUENT_VISITS
        })
        .collect()
}

fn country_legs(visit: Vec<Placed>) -> Vec<Vec<Placed>> {
    let (Some(first), Some(last)) = (visit.first(), visit.last()) else {
        return Vec::new();
    };
    if last.member.photo.creation_time - first.member.photo.creation_time
        <= LONG_TRIP_DAYS * MICROS_PER_DAY
    {
        return vec![visit];
    }
    let mut country = visit
        .iter()
        .filter(|point| !point.joined)
        .find_map(|point| point.country);
    let mut legs: Vec<(Option<CountryCode>, Vec<Placed>)> = Vec::new();
    for point in visit {
        if !point.joined {
            country = point.country.or(country);
        }
        match legs.last_mut() {
            Some((leg_country, leg)) if *leg_country == country => leg.push(point),
            _ => legs.push((country, vec![point])),
        }
    }
    let too_short = |leg: &[Placed]| {
        leg.iter().filter(|point| !point.joined).count() < OVERNIGHT_TRIP_MIN_PHOTOS
    };
    let mut merged: Vec<(Option<CountryCode>, Vec<Placed>)> = Vec::new();
    for (country, leg) in legs {
        match merged.last_mut() {
            Some((merged_country, merged_leg)) if *merged_country == country || too_short(&leg) => {
                merged_leg.extend(leg);
            }
            _ => merged.push((country, leg)),
        }
    }
    if merged.len() > 1 && too_short(&merged[0].1) {
        let (_, first) = merged.remove(0);
        merged[0].1.splice(0..0, first);
    }
    merged.into_iter().map(|(_, leg)| leg).collect()
}

fn without_home_ends<'p>(
    leg: Vec<Placed<'p>>,
    homes: &Homes,
) -> Vec<(Vec<Placed<'p>>, Vec<Placed<'p>>)> {
    let in_home_country: Vec<Option<bool>> = leg
        .iter()
        .map(|point| {
            point.country.filter(|_| !point.joined).map(|country| {
                homes
                    .countries_on(point.member.photo.date.days_since_epoch())
                    .contains(&country)
            })
        })
        .collect();
    let abroad: Vec<usize> = (0..leg.len())
        .filter(|&index| in_home_country[index] == Some(false))
        .collect();
    let (Some(&first), Some(&last)) = (abroad.first(), abroad.last()) else {
        return vec![(leg.clone(), leg)];
    };
    if abroad.len() * 2 <= in_home_country.iter().flatten().count() {
        return vec![(leg.clone(), leg)];
    }
    let start = in_home_country[..first]
        .iter()
        .rposition(|&home| home == Some(true))
        .map_or(0, |index| index + 1);
    let end = in_home_country[last..]
        .iter()
        .position(|&home| home == Some(true))
        .map_or(leg.len(), |index| last + index);
    let whole = leg.clone();
    let mut before = leg;
    let after = before.split_off(end);
    let away = before.split_off(start);
    vec![
        (before.clone(), before),
        (away, whole),
        (after.clone(), after),
    ]
}

fn without_stray_ends<'p>(
    mut trip: Vec<Placed<'p>>,
    qualifying: &[Placed<'p>],
) -> Option<Vec<Placed<'p>>> {
    let own: Vec<Located> = trip
        .iter()
        .filter(|point| !point.joined)
        .map(|point| point.member)
        .collect();
    let few = |count: usize| (count as f64) < own.len() as f64 * MAIN_PLACE_SHARE;
    let stops = cluster_by_location(own.iter().copied(), DESTINATION_RADIUS_KM);
    let main_place_photos: HashSet<i64> = stops
        .iter()
        .filter(|stop| !few(stop.members.len()))
        .flat_map(|stop| &stop.members)
        .map(|member| member.photo.id)
        .collect();
    let at_main_place = |member: &Located| main_place_photos.contains(&member.photo.id);
    let start = own
        .iter()
        .position(at_main_place)
        .filter(|&first| few(first))
        .unwrap_or(0);
    let end = own
        .iter()
        .rposition(at_main_place)
        .map(|last| last + 1)
        .filter(|&end| few(own.len() - end))
        .unwrap_or(own.len());
    let kept = &own[start..end];
    let (Some(first), Some(last)) = (kept.first(), kept.last()) else {
        return None;
    };
    let order = |member: &Located| (member.photo.creation_time, member.photo.id);
    let during = order(first)..=order(last);
    let strictly_during = |member: &Located| {
        first.photo.creation_time < member.photo.creation_time
            && member.photo.creation_time < last.photo.creation_time
    };
    let mut left_out = HashSet::new();
    trip.retain(|point| {
        let stays = if point.joined {
            strictly_during(&point.member)
                || kept.iter().any(|member| {
                    member.location.distance_km(point.member.location) <= DESTINATION_RADIUS_KM
                })
        } else {
            during.contains(&order(&point.member))
        };
        if !stays {
            left_out.insert(point.member.photo.id);
        }
        stays
    });
    let retained: HashSet<i64> = trip.iter().map(|point| point.member.photo.id).collect();
    let still_qualifying: Vec<Placed> = qualifying
        .iter()
        .filter(|point| {
            let id = point.member.photo.id;
            if point.joined {
                retained.contains(&id)
            } else {
                !left_out.contains(&id)
            }
        })
        .copied()
        .collect();
    is_trip(&still_qualifying).then_some(trip)
}

fn is_trip(points: &[Placed]) -> bool {
    let (Some(first), Some(last)) = (points.first(), points.last()) else {
        return false;
    };
    let min_photos = if last.member.photo.date > first.member.photo.date {
        OVERNIGHT_TRIP_MIN_PHOTOS
    } else {
        DAY_TRIP_MIN_PHOTOS
    };
    points.len() >= min_photos
}

fn center(points: &[Placed]) -> Coordinate {
    let members: Vec<Located> = points.iter().map(|point| point.member).collect();
    mean_location(&members)
}

#[cfg(test)]
mod tests {
    use ente_location::{City, CityMatch, Coordinate, CountryCode};

    use crate::memories::calendar::MICROS_PER_DAY;
    use crate::memories::tests::{file, located_file, micros, period};
    use crate::memories::{
        CityLookup, MemoriesRequest, Memory, MemoryFile, MemoryKind, ShownTrip, TripDetection,
        compute_all_trip_memories, compute_smart_memories,
    };

    const AMSTERDAM: (f64, f64) = (52.37, 4.90);
    const BERLIN: (f64, f64) = (52.52, 13.405);
    const PASADENA: (f64, f64) = (34.1478, -118.1445);
    const DOWNTOWN_LOS_ANGELES: (f64, f64) = (34.0522, -118.2437);
    const RIVERSIDE: (f64, f64) = (33.9533, -117.3962);
    const GYM_TOWARDS_ROTTERDAM: (f64, f64) = (52.10, 4.65);
    const LAS_VEGAS: (f64, f64) = (36.1699, -115.1398);
    const PARIS: (f64, f64) = (48.8566, 2.3522);
    const ROTTERDAM: (f64, f64) = (51.9244, 4.4777);
    const UTRECHT: (f64, f64) = (52.0907, 5.1214);
    const HAARLEM: (f64, f64) = (52.381, 4.636);
    const BRUGES: (f64, f64) = (51.2093, 3.2247);
    const GRONINGEN: (f64, f64) = (53.2194, 6.5665);
    const ZERMATT: (f64, f64) = (46.0207, 7.7491);
    const ROME: (f64, f64) = (41.9028, 12.4964);
    const ZURICH: (f64, f64) = (47.3769, 8.5417);
    const BRUSSELS: (f64, f64) = (50.8503, 4.3517);
    const LUXEMBOURG: (f64, f64) = (49.6116, 6.1319);
    const LANDMANNALAUGAR: (f64, f64) = (63.983, -19.067);
    const NIJMEGEN: (f64, f64) = (51.842, 5.853);
    const FAMILY_HOME: (f64, f64) = (51.7317, 5.5394);
    const HO_CHI_MINH_CITY: (f64, f64) = (10.7769, 106.7009);
    const TAVEUNI_WEST: (f64, f64) = (-16.80, 179.99);
    const TAVEUNI_EAST: (f64, f64) = (-16.80, -179.99);
    const LOS_ANGELES: (f64, f64) = (33.9416, -118.4085);
    const SYDNEY: (f64, f64) = (-33.9399, 151.1772);
    const LONDON: (f64, f64) = (51.47, -0.4543);
    const MATTERHORN_BORDER: (f64, f64) = (45.976, 7.658);
    const ROMAN_COUNTRYSIDE: (f64, f64) = (42.25, 12.95);
    const ROME_NORTH: (f64, f64) = (42.2163, 12.4964);
    const ROME_SOUTH: (f64, f64) = (41.5893, 12.4964);
    const NEAR_ROME: (f64, f64) = (42.0198, 12.4964);
    const NORTH_EDGE_OF_ROME: (f64, f64) = (42.1186, 12.4964);
    const BOLOGNA: (f64, f64) = (44.4949, 11.3426);
    const DUTCH_COAST: (f64, f64) = (51.70, 4.15);
    const BELGIAN_COAST: (f64, f64) = (51.45, 3.60);
    const JUST_SOUTH_OF_ROME_NORTH: (f64, f64) = (42.16, 12.4964);
    const BEYOND_ROME_NORTH: (f64, f64) = (42.43, 12.4964);
    const ARDECHE: (f64, f64) = (44.6, 4.4);
    const TRIER: (f64, f64) = (49.7499, 6.6371);
    const FLORENCE: (f64, f64) = (43.7696, 11.2558);
    const TIVOLI: (f64, f64) = (41.9634, 12.7983);
    const COAST_TOWN: (f64, f64) = (11.9416, 76.8083);
    const COAST_TOWN_NORTH: (f64, f64) = (11.95, 76.8);
    const BEACH_VILLAGE: (f64, f64) = (11.87, 76.82);
    const BEACH_VILLAGE_SOUTH: (f64, f64) = (11.865, 76.82);
    const HILL_VILLAGE: (f64, f64) = (12.006, 76.81);
    const TEMPLE_VILLAGE: (f64, f64) = (15.335, 73.46);
    const RIVER_VILLAGE: (f64, f64) = (15.3485, 73.46);
    const MARKET_TOWN: (f64, f64) = (15.3, 73.475);
    const DISTRICT_TOWN: (f64, f64) = (15.2689, 73.3909);
    const HARBOUR_TOWN: (f64, f64) = (22.2783, 111.1747);
    const HARBOUR_TOWN_WEST: (f64, f64) = (22.29, 111.16);
    const SAN_MARCO_NORTH: (f64, f64) = (45.0, 10.0);
    const SAN_MARCO_SOUTH: (f64, f64) = (40.5, 16.0);
    const FRENCH_TOWNS: [(f64, f64); 6] = [
        (45.764, 4.8357),
        (45.1885, 5.7245),
        (43.9493, 4.8055),
        (43.2965, 5.3698),
        (43.7102, 7.262),
        (43.6047, 1.4442),
    ];
    const CITY_SPOTS: [(f64, f64); 6] = [
        (0.0, 0.0),
        (0.03, 0.04),
        (-0.03, 0.04),
        (0.03, -0.05),
        (-0.03, -0.05),
        (0.0, 0.08),
    ];
    const NOW: &str = "2026-10-29T09:00:00";
    const HOUR: i64 = MICROS_PER_DAY / 24;
    const LOS_ANGELES_AREA: u32 = 1;

    type HomeSeries<'a> = (&'a [(f64, f64)], &'a str, &'a str, i64);

    const AMSTERDAM_HOME: [HomeSeries; 1] = [(
        &[AMSTERDAM],
        "2023-01-01T12:00:00",
        "2026-10-25T12:00:00",
        3,
    )];

    struct Atlas;

    const CITIES: [(&str, [u8; 2], (f64, f64)); 39] = [
        ("Amsterdam", *b"NL", AMSTERDAM),
        ("Berlin", *b"DE", BERLIN),
        ("Los Angeles", *b"US", DOWNTOWN_LOS_ANGELES),
        ("Las Vegas", *b"US", LAS_VEGAS),
        ("Paris", *b"FR", PARIS),
        ("Rotterdam", *b"NL", ROTTERDAM),
        ("Utrecht", *b"NL", UTRECHT),
        ("Haarlem", *b"NL", HAARLEM),
        ("Bruges", *b"BE", BRUGES),
        ("Groningen", *b"NL", GRONINGEN),
        ("Zermatt", *b"CH", ZERMATT),
        ("Rome", *b"IT", ROME),
        ("Zurich", *b"CH", ZURICH),
        ("Brussels", *b"BE", BRUSSELS),
        ("Luxembourg", *b"LU", LUXEMBOURG),
        ("Reykjavik", *b"IS", (64.1466, -21.9426)),
        ("Lyon", *b"FR", FRENCH_TOWNS[0]),
        ("Grenoble", *b"FR", FRENCH_TOWNS[1]),
        ("Avignon", *b"FR", FRENCH_TOWNS[2]),
        ("Marseille", *b"FR", FRENCH_TOWNS[3]),
        ("Nice", *b"FR", FRENCH_TOWNS[4]),
        ("Toulouse", *b"FR", FRENCH_TOWNS[5]),
        ("Nijmegen", *b"NL", NIJMEGEN),
        ("Trier", *b"DE", TRIER),
        ("Florence", *b"IT", FLORENCE),
        ("Tivoli", *b"IT", TIVOLI),
        ("Coast Town", *b"IN", COAST_TOWN),
        ("Coast Town", *b"IN", COAST_TOWN_NORTH),
        ("Beach Village", *b"IN", BEACH_VILLAGE),
        ("Beach Village", *b"IN", BEACH_VILLAGE_SOUTH),
        ("Hill Village", *b"IN", HILL_VILLAGE),
        ("Temple Village", *b"IN", TEMPLE_VILLAGE),
        ("River Village", *b"IN", RIVER_VILLAGE),
        ("Market Town", *b"IN", MARKET_TOWN),
        ("District Town", *b"IN", DISTRICT_TOWN),
        ("Porto Belém", *b"IN", HARBOUR_TOWN),
        ("Porto Belem", *b"IN", HARBOUR_TOWN_WEST),
        ("San Marco", *b"IT", SAN_MARCO_NORTH),
        ("San Marco", *b"IT", SAN_MARCO_SOUTH),
    ];

    fn nearest_city(coordinate: Coordinate) -> usize {
        (0..CITIES.len())
            .min_by(|&left, &right| {
                let distance = |index: usize| {
                    let (latitude, longitude) = CITIES[index].2;
                    coordinate.distance_km(Coordinate::new(latitude, longitude))
                };
                distance(left).total_cmp(&distance(right))
            })
            .unwrap()
    }

    impl CityLookup for Atlas {
        fn group_cities(&self, coordinates: &[Coordinate]) -> Vec<CityMatch> {
            CITIES
                .iter()
                .enumerate()
                .map(
                    |(index, &(name, country, (latitude, longitude)))| CityMatch {
                        city: City {
                            point_index: index as u32,
                            source_id: index as u32,
                            name: name.to_owned(),
                            country_name: String::new(),
                            country_code: CountryCode::from_bytes(country).unwrap(),
                            latitude,
                            longitude,
                            rank: match name {
                                "Coast Town" => 4,
                                "District Town" => 3,
                                "Market Town" => 1,
                                _ => 0,
                            },
                        },
                        coordinate_indices: coordinates
                            .iter()
                            .enumerate()
                            .filter(|&(_, &coordinate)| {
                                nearest_city(coordinate) == index
                                    && coordinate.distance_km(Coordinate::new(latitude, longitude))
                                        < 20.0
                            })
                            .map(|(position, _)| position as u32)
                            .collect(),
                    },
                )
                .filter(|group| !group.coordinate_indices.is_empty())
                .collect()
        }

        fn urban_centers(&self, coordinates: &[Coordinate]) -> Vec<Option<u32>> {
            let (latitude, longitude) = DOWNTOWN_LOS_ANGELES;
            coordinates
                .iter()
                .map(|&coordinate| {
                    (coordinate.distance_km(Coordinate::new(latitude, longitude)) < 90.0)
                        .then_some(LOS_ANGELES_AREA)
                })
                .collect()
        }

        fn countries(&self, coordinates: &[Coordinate]) -> Vec<Option<CountryCode>> {
            let (latitude, longitude) = MATTERHORN_BORDER;
            coordinates
                .iter()
                .map(|&coordinate| {
                    let country =
                        if coordinate.distance_km(Coordinate::new(latitude, longitude)) < 3.0 {
                            *b"IT"
                        } else {
                            CITIES[nearest_city(coordinate)].1
                        };
                    CountryCode::from_bytes(country).ok()
                })
                .collect()
        }

        fn country_name(&self, country: CountryCode) -> Option<String> {
            let name = match country.as_str() {
                "FR" => "France",
                "IS" => "Iceland",
                "CH" => "Switzerland",
                "IT" => "Italy",
                _ => return None,
            };
            Some(name.to_owned())
        }
    }

    fn stay(
        first_id: i64,
        start: &str,
        count: i64,
        every_minutes: i64,
        place: (f64, f64),
    ) -> Vec<MemoryFile> {
        let start = micros(start);
        (0..count)
            .map(|index| {
                located_file(
                    first_id + index,
                    start + index * every_minutes * 60_000_000,
                    place,
                )
            })
            .collect()
    }

    fn shared(files: Vec<MemoryFile>) -> Vec<MemoryFile> {
        files
            .into_iter()
            .map(|file| MemoryFile {
                shared: true,
                ..file
            })
            .collect()
    }

    fn home(
        first_id: i64,
        places: &[(f64, f64)],
        first: &str,
        last: &str,
        every_days: i64,
        away: &[MemoryFile],
    ) -> Vec<MemoryFile> {
        let (first, last) = (micros(first), micros(last));
        (0..)
            .map(|index| first + index * every_days * MICROS_PER_DAY)
            .take_while(|&time| time <= last)
            .filter(|&time| {
                away.iter()
                    .all(|file| (file.creation_time - time).abs() > 2 * MICROS_PER_DAY)
            })
            .enumerate()
            .map(|(index, time)| {
                located_file(first_id + index as i64, time, places[index % places.len()])
            })
            .collect()
    }

    fn library(trips: Vec<Vec<MemoryFile>>, homes: &[HomeSeries]) -> Vec<MemoryFile> {
        let away: Vec<MemoryFile> = trips.into_iter().flatten().collect();
        let mut files = away.clone();
        for (index, &(places, first, last, every_days)) in homes.iter().enumerate() {
            let first_id = 100_000 * (index as i64 + 1);
            files.extend(home(first_id, places, first, last, every_days, &away));
        }
        files
    }

    fn memories(files: Vec<MemoryFile>) -> Vec<Memory> {
        let request = MemoriesRequest {
            files,
            ..MemoriesRequest::default()
        };
        compute_all_trip_memories(&request, period(NOW), Some(&Atlas), TripDetection::Improved)
    }

    fn trip_with(files: &[MemoryFile], id: i64) -> Vec<i64> {
        memories(files.to_vec())
            .into_iter()
            .find(|memory| memory.file_ids.contains(&id))
            .unwrap()
            .file_ids
    }

    fn trips(files: Vec<MemoryFile>) -> Vec<(i64, Option<String>)> {
        let mut trips: Vec<(i64, Option<String>)> = memories(files)
            .into_iter()
            .filter_map(|memory| match memory.kind {
                MemoryKind::Trip(trip) => {
                    let ids: Vec<i64> = memory.file_ids.iter().map(|id| id / 1000).collect();
                    assert!(ids.iter().all(|&id| id == ids[0]), "{ids:?}");
                    Some((ids[0], trip.location_name))
                }
                _ => None,
            })
            .collect();
        trips.sort();
        trips
    }

    fn named(trips: &[(i64, &str)]) -> Vec<(i64, Option<String>)> {
        trips
            .iter()
            .map(|&(id, name)| (id, Some(name.to_owned())))
            .collect()
    }

    fn trip_key(files: &[MemoryFile], name: &str) -> String {
        memories(files.to_vec())
            .into_iter()
            .find_map(|memory| match memory.kind {
                MemoryKind::Trip(trip) if trip.location_name.as_deref() == Some(name) => {
                    Some(trip.key)
                }
                _ => None,
            })
            .unwrap()
    }

    fn surfaced_after_showing(files: &[MemoryFile], key: String) -> Vec<String> {
        let request = MemoriesRequest {
            files: files.to_vec(),
            shown_trips: vec![ShownTrip {
                key: Some(key),
                location: Coordinate::new(0.0, 0.0),
                last_time_shown: micros(NOW) - 30 * MICROS_PER_DAY,
            }],
            ..MemoriesRequest::default()
        };
        compute_smart_memories(&request, &[period(NOW)], None, Some(&Atlas))
            .unwrap()
            .periods[0]
            .iter()
            .filter_map(|memory| match &memory.kind {
                MemoryKind::Trip(trip) => Some(trip.key.clone()),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn weekends_far_day_trips_and_light_trips_count_but_nearby_towns_do_not() {
        let files = library(
            vec![
                stay(1000, "2024-03-09T10:00:00", 12, 180, PARIS),
                stay(2000, "2024-04-13T09:00:00", 16, 30, ROTTERDAM),
                stay(3000, "2024-05-11T09:00:00", 20, 30, UTRECHT),
                stay(4000, "2024-06-08T10:00:00", 12, 180, HAARLEM),
                stay(5000, "2024-07-13T10:00:00", 12, 180, UTRECHT),
                stay(6000, "2024-08-10T10:00:00", 8, 240, BRUGES),
                stay(7000, "2024-09-14T10:00:00", 12, 180, ROTTERDAM),
            ],
            &[
                (
                    &[AMSTERDAM],
                    "2023-01-01T12:00:00",
                    "2026-10-25T12:00:00",
                    3,
                ),
                (
                    &[GYM_TOWARDS_ROTTERDAM],
                    "2023-01-02T19:00:00",
                    "2026-10-25T19:00:00",
                    21,
                ),
            ],
        );

        assert_eq!(
            trips(files),
            named(&[(1, "Paris"), (2, "Rotterdam"), (7, "Rotterdam")])
        );
    }

    #[test]
    fn trips_are_measured_from_where_you_lived_at_the_time() {
        let files = library(
            vec![
                stay(1000, "2023-09-08T10:00:00", 12, 180, BERLIN),
                stay(2000, "2025-05-09T10:00:00", 12, 180, AMSTERDAM),
            ],
            &[
                (
                    &[AMSTERDAM],
                    "2023-01-01T12:00:00",
                    "2024-06-30T12:00:00",
                    3,
                ),
                (&[BERLIN], "2024-07-01T12:00:00", "2026-10-25T12:00:00", 3),
            ],
        );

        assert_eq!(trips(files), named(&[(1, "Berlin"), (2, "Amsterdam")]));
    }

    #[test]
    fn places_visited_every_few_weeks_are_not_trips_but_yearly_ones_are() {
        let mut away: Vec<Vec<MemoryFile>> = (2023..=2025)
            .map(|year| {
                stay(
                    i64::from(year - 2022) * 1000,
                    &format!("{year}-02-11T09:00:00"),
                    20,
                    480,
                    ZERMATT,
                )
            })
            .collect();
        let first_visit = micros("2023-03-03T17:00:00");
        for visit in 0..24 {
            let start = first_visit + visit * 42 * MICROS_PER_DAY;
            let overlaps_skiing = away
                .iter()
                .any(|week| (week[0].creation_time - start).abs() < 10 * MICROS_PER_DAY);
            if overlaps_skiing {
                continue;
            }
            away.push(
                (0..12)
                    .map(|index| {
                        let (latitude, longitude) = GRONINGEN;
                        let (north, east) = CITY_SPOTS[visit as usize % CITY_SPOTS.len()];
                        located_file(
                            10_000 + visit * 100 + index,
                            start + index * 4 * HOUR,
                            (latitude + north, longitude + east),
                        )
                    })
                    .collect(),
            );
        }
        let files = library(
            away,
            &[(
                &[AMSTERDAM],
                "2023-01-01T12:00:00",
                "2026-10-25T12:00:00",
                3,
            )],
        );

        assert_eq!(
            trips(files),
            named(&[(1, "Zermatt"), (2, "Zermatt"), (3, "Zermatt")])
        );
    }

    #[test]
    fn staying_with_family_makes_neighbouring_towns_part_of_home_but_far_cities_are_trips() {
        let outings = vec![
            stay(1000, "2024-07-14T10:00:00", 20, 20, NIJMEGEN),
            stay(2000, "2024-12-27T10:00:00", 20, 20, ROTTERDAM),
            stay(3000, "2024-12-23T10:00:00", 30, 80, AMSTERDAM),
        ];
        let during_outing = |time: i64| {
            outings.iter().any(|outing| {
                (outing[0].creation_time..=outing[outing.len() - 1].creation_time).contains(&time)
            })
        };
        let mut away: Vec<Vec<MemoryFile>> = [
            "2024-07-10T08:00:00",
            "2024-12-20T08:00:00",
            "2025-07-05T08:00:00",
            "2025-12-19T08:00:00",
        ]
        .iter()
        .enumerate()
        .map(|(index, start)| {
            let first_id = 10_000 + index as i64 * 1000;
            let transit = |spot: usize| {
                let (north, east) = CITY_SPOTS[1 + spot % (CITY_SPOTS.len() - 1)];
                (AMSTERDAM.0 + north, AMSTERDAM.1 + east)
            };
            let mut visit = stay(first_id, start, 1, 0, transit(2 * index));
            visit.extend(
                stay(first_id + 1, start, 15, 24 * 60, FAMILY_HOME)
                    .into_iter()
                    .filter(|file| !during_outing(file.creation_time)),
            );
            let last = visit[visit.len() - 1].creation_time + 10 * HOUR;
            visit.push(located_file(first_id + 100, last, transit(2 * index + 1)));
            visit
        })
        .collect();
        away.extend(outings.clone());
        let files = library(
            away,
            &[(&[BERLIN], "2023-01-01T12:00:00", "2026-10-25T12:00:00", 1)],
        );

        assert_eq!(trips(files), named(&[(2, "Rotterdam"), (3, "Amsterdam")]));
    }

    #[test]
    fn shared_photos_join_your_trips_but_never_make_homes_or_trips_of_their_own() {
        let mut paris = stay(1000, "2024-05-10T10:00:00", 12, 360, PARIS);
        paris.extend(shared(stay(1500, "2024-05-10T11:00:00", 8, 480, PARIS)));
        let mut files = library(
            vec![
                paris,
                shared(stay(2000, "2024-09-05T10:00:00", 30, 240, ROME)),
                stay(3000, "2024-10-10T10:00:00", 12, 360, ZURICH),
            ],
            &[(
                &[AMSTERDAM],
                "2023-01-01T12:00:00",
                "2026-10-25T12:00:00",
                3,
            )],
        );
        let friend_start = micros("2023-06-01T05:00:00");
        files.extend(shared(
            (0..1800)
                .map(|index| {
                    located_file(
                        500_000 + index,
                        friend_start + index * 8 * HOUR,
                        HO_CHI_MINH_CITY,
                    )
                })
                .collect(),
        ));
        let files_in = |memories: &[Memory], first: i64| {
            memories
                .iter()
                .filter(|memory| matches!(memory.kind, MemoryKind::Trip(_)))
                .find(|memory| memory.file_ids.contains(&first))
                .map(|memory| memory.file_ids.len())
        };
        let all = memories(files.clone());

        assert_eq!(trips(files), named(&[(1, "Paris"), (3, "Zurich")]));
        assert_eq!(files_in(&all, 1000), Some(20));
        assert_eq!(
            all.iter()
                .filter(|memory| matches!(memory.kind, MemoryKind::Base(_)))
                .count(),
            1
        );
    }

    #[test]
    fn sparse_trips_abroad_stay_whole_across_photo_gaps_but_trips_at_home_do_not() {
        let mut america = stay(1000, "2024-04-01T10:00:00", 4, 120, DOWNTOWN_LOS_ANGELES);
        america.extend(stay(1100, "2024-04-06T10:00:00", 4, 120, LAS_VEGAS));
        america.extend(stay(
            1200,
            "2024-04-11T10:00:00",
            4,
            120,
            DOWNTOWN_LOS_ANGELES,
        ));
        let mut rotterdam = stay(2000, "2024-06-01T10:00:00", 6, 60, ROTTERDAM);
        rotterdam.extend(stay(2100, "2024-06-06T10:00:00", 6, 60, ROTTERDAM));
        let files = library(
            vec![america, rotterdam],
            &[(
                &[AMSTERDAM],
                "2023-01-01T12:00:00",
                "2026-10-25T12:00:00",
                3,
            )],
        );

        assert_eq!(trips(files), named(&[(1, "Los Angeles")]));
    }

    #[test]
    fn a_month_abroad_stays_one_trip_when_border_photos_disagree_on_the_country() {
        let mut switzerland = stay(1000, "2024-08-01T09:00:00", 45, 480, ZURICH);
        switzerland.extend(stay(
            1100,
            "2024-08-16T09:00:00",
            15,
            480,
            MATTERHORN_BORDER,
        ));
        switzerland.extend(stay(1200, "2024-08-21T09:00:00", 60, 480, ZURICH));
        let files = library(
            vec![switzerland],
            &[(
                &[AMSTERDAM],
                "2023-01-01T12:00:00",
                "2026-10-25T12:00:00",
                3,
            )],
        );

        assert_eq!(trips(files), named(&[(1, "Zurich")]));
    }

    #[test]
    fn trips_mostly_abroad_are_named_after_the_part_abroad() {
        let mut italy = stay(1000, "2024-02-10T15:00:00", 6, 480, ROMAN_COUNTRYSIDE);
        italy.extend(stay(1100, "2024-02-12T12:00:00", 9, 10, ROTTERDAM));
        italy.extend(stay(1200, "2024-02-13T09:00:00", 6, 480, ROMAN_COUNTRYSIDE));
        let mut france = stay(2000, "2024-06-01T10:00:00", 3, 60, FRENCH_TOWNS[0]);
        france.extend(stay(2100, "2024-06-02T10:00:00", 3, 60, FRENCH_TOWNS[1]));
        france.extend(stay(2200, "2024-06-03T10:00:00", 14, 240, ARDECHE));
        let files = library(
            vec![italy, france],
            &[(
                &[AMSTERDAM],
                "2023-01-01T12:00:00",
                "2026-10-25T12:00:00",
                3,
            )],
        );

        assert_eq!(trips(files), named(&[(1, "Italy"), (2, "France")]));
    }

    #[test]
    fn road_trips_and_multi_country_holidays_stay_whole_and_only_month_long_trips_split() {
        let road_trip: Vec<MemoryFile> = FRENCH_TOWNS
            .iter()
            .enumerate()
            .flat_map(|(stop, &town)| {
                stay(
                    1000 + stop as i64 * 10,
                    &format!("2024-05-{:02}T10:00:00", 4 + stop),
                    3,
                    120,
                    town,
                )
            })
            .collect();
        let mut holiday = stay(2000, "2024-09-01T09:00:00", 30, 480, ROME);
        holiday.extend(stay(2100, "2024-09-11T09:00:00", 30, 480, ZURICH));
        let mut long_trip = stay(6000, "2025-09-01T09:00:00", 60, 480, ROME);
        long_trip.extend(stay(7000, "2025-09-21T09:00:00", 60, 480, ZURICH));
        let mut benelux = stay(4000, "2025-03-01T09:00:00", 15, 240, BRUSSELS);
        benelux.extend(stay(4100, "2025-03-04T09:00:00", 15, 240, LUXEMBOURG));
        let files = library(
            vec![
                road_trip,
                holiday,
                long_trip,
                benelux,
                stay(5000, "2025-07-01T09:00:00", 15, 360, LANDMANNALAUGAR),
            ],
            &[(
                &[AMSTERDAM],
                "2023-01-01T12:00:00",
                "2026-10-25T12:00:00",
                3,
            )],
        );

        assert_eq!(
            trips(files),
            named(&[
                (1, "France"),
                (2, "Rome & Zurich"),
                (4, "Brussels & Luxembourg"),
                (5, "Iceland"),
                (6, "Rome"),
                (7, "Zurich"),
            ])
        );
    }

    #[test]
    fn sparse_home_photos_and_weekends_inside_the_home_urban_area_are_not_trips() {
        let files = library(
            vec![
                stay(1000, "2024-03-08T10:00:00", 15, 240, RIVERSIDE),
                stay(2000, "2024-04-12T10:00:00", 15, 240, LAS_VEGAS),
            ],
            &[(
                &[PASADENA, DOWNTOWN_LOS_ANGELES],
                "2023-01-01T12:00:00",
                "2026-10-25T12:00:00",
                20,
            )],
        );

        assert_eq!(trips(files), named(&[(2, "Las Vegas")]));
    }
    #[test]
    fn a_month_away_or_two_stays_at_one_spot_do_not_make_it_a_home() {
        let files = library(
            vec![
                stay(1000, "2024-07-30T09:00:00", 99, 480, ROME),
                stay(2000, "2025-01-30T09:00:00", 12, 360, PARIS),
                stay(3000, "2025-03-08T09:00:00", 12, 360, PARIS),
                stay(4000, "2024-11-15T09:00:00", 12, 360, ROME),
            ],
            &AMSTERDAM_HOME,
        );

        assert_eq!(
            trips(files),
            named(&[(1, "Rome"), (2, "Paris"), (3, "Paris"), (4, "Rome")])
        );
    }

    #[test]
    fn a_family_stay_replaces_the_guess_of_a_home_you_no_longer_photograph() {
        let mut away: Vec<Vec<MemoryFile>> = [
            "2024-06-01T08:00:00",
            "2024-10-05T08:00:00",
            "2024-12-20T08:00:00",
        ]
        .iter()
        .enumerate()
        .map(|(index, start)| stay(10_000 + index as i64 * 1000, start, 7, 24 * 60, FAMILY_HOME))
        .collect();
        away.push(stay(1000, "2024-10-08T10:00:00", 20, 20, HAARLEM));
        away.push(stay(2000, "2024-10-09T10:00:00", 20, 20, NIJMEGEN));
        let files = library(
            away,
            &[
                (
                    &[AMSTERDAM],
                    "2023-01-01T12:00:00",
                    "2024-08-01T12:00:00",
                    1,
                ),
                (&[BERLIN], "2025-03-01T12:00:00", "2026-10-25T12:00:00", 2),
            ],
        );

        assert_eq!(trips(files), named(&[(1, "Haarlem")]));
    }

    #[test]
    fn shared_photos_from_across_a_border_never_split_a_long_trip() {
        let start = micros("2024-08-01T09:00:00");
        let mut visit: Vec<MemoryFile> = (0..70)
            .filter(|index| !(28..32).contains(index))
            .map(|index| located_file(1000 + index, start + index * 12 * HOUR, LUXEMBOURG))
            .collect();
        let gap_start = start + 28 * 12 * HOUR;
        visit.extend(shared(
            (0..15)
                .map(|index| located_file(1500 + index, gap_start + index * 3 * HOUR, TRIER))
                .collect(),
        ));

        assert_eq!(
            trips(library(vec![visit], &AMSTERDAM_HOME)),
            named(&[(1, "Luxembourg")])
        );
    }

    #[test]
    fn shared_photos_join_only_near_the_own_photo_closest_in_time() {
        let mut visit = stay(1000, "2024-06-01T09:00:00", 12, 60, PARIS);
        visit.extend(stay(1100, "2024-06-03T10:00:00", 12, 60, ROME));
        visit.extend(shared(vec![
            located_file(1500, micros("2024-06-03T09:59:00"), PARIS),
            located_file(1501, micros("2024-06-01T21:00:00"), PARIS),
        ]));
        let all = memories(library(vec![visit], &AMSTERDAM_HOME));
        let trip = all
            .iter()
            .find(|memory| memory.file_ids.contains(&1000))
            .unwrap();

        assert!(trip.file_ids.contains(&1501));
        assert!(!trip.file_ids.contains(&1500));
    }

    #[test]
    fn a_library_of_only_shared_photos_is_treated_as_your_own() {
        let files = shared(library(
            vec![stay(1000, "2024-03-09T10:00:00", 12, 180, PARIS)],
            &AMSTERDAM_HOME,
        ));

        assert_eq!(trips(files), named(&[(1, "Paris")]));
    }

    #[test]
    fn a_shown_country_leg_holds_back_only_itself_but_a_shown_whole_trip_holds_back_every_leg() {
        let mut long_trip = stay(1000, "2024-09-01T09:00:00", 57, 480, ROME);
        long_trip.extend(stay(2000, "2024-09-20T21:00:00", 60, 480, ZURICH));
        let files = library(vec![long_trip], &AMSTERDAM_HOME);
        let (rome, zurich) = (trip_key(&files, "Rome"), trip_key(&files, "Zurich"));
        let rome_parts: Vec<&str> = rome.split('_').collect();
        let zurich_parts: Vec<&str> = zurich.split('_').collect();
        assert_eq!(rome_parts[4], zurich_parts[3]);
        let older_rome = format!(
            "trip_41.91_{}_{}_{}",
            rome_parts[2], rome_parts[3], rome_parts[4]
        );
        let whole_trip = format!("trip_44.60_10.50_{}_{}", rome_parts[3], zurich_parts[4]);

        assert_eq!(
            surfaced_after_showing(&files, rome.clone()),
            [zurich.as_str()]
        );
        assert_eq!(
            surfaced_after_showing(&files, older_rome),
            [zurich.as_str()]
        );
        assert!(surfaced_after_showing(&files, whole_trip).is_empty());
    }

    #[test]
    fn a_day_trip_on_the_day_you_come_back_from_another_trip_is_not_held_back_by_it() {
        let mut files = library(
            vec![
                stay(1000, "2024-10-20T09:00:00", 12, 240, PARIS),
                stay(2000, "2024-10-22T14:00:00", 16, 20, GRONINGEN),
            ],
            &AMSTERDAM_HOME,
        );
        files.push(located_file(
            900_000,
            micros("2024-10-22T10:00:00"),
            AMSTERDAM,
        ));
        let (paris, groningen) = (trip_key(&files, "Paris"), trip_key(&files, "Groningen"));

        assert_eq!(surfaced_after_showing(&files, paris), [groningen.as_str()]);
    }

    #[test]
    fn two_holidays_at_one_spot_months_apart_are_both_trips() {
        let files = library(
            vec![
                stay(1000, "2024-12-27T09:00:00", 24, 480, ZERMATT),
                stay(2000, "2025-03-29T09:00:00", 24, 480, ZERMATT),
                stay(3000, "2025-06-06T09:00:00", 12, 360, PARIS),
                stay(4000, "2025-09-12T09:00:00", 12, 360, PARIS),
            ],
            &AMSTERDAM_HOME,
        );

        assert_eq!(
            trips(files),
            named(&[(1, "Zermatt"), (2, "Zermatt"), (3, "Paris"), (4, "Paris")])
        );
    }

    #[test]
    fn day_visits_to_a_regular_place_never_make_its_area_home() {
        let mut files = library(
            vec![stay(1000, "2024-06-15T10:00:00", 12, 180, ROTTERDAM)],
            &[(
                &[AMSTERDAM],
                "2023-01-01T12:00:00",
                "2026-10-25T12:00:00",
                1,
            )],
        );
        let first_visit = micros("2024-03-06T11:00:00");
        files.extend((0..30).map(|week| {
            located_file(
                700_000 + week,
                first_visit + week * 7 * MICROS_PER_DAY,
                UTRECHT,
            )
        }));
        files.push(located_file(700_100, first_visit + MICROS_PER_DAY, UTRECHT));

        assert_eq!(trips(files), named(&[(1, "Rotterdam")]));
    }

    #[test]
    fn a_family_stay_holds_across_a_week_without_photos_there() {
        let visit = |first_id: i64, days: &[&str]| -> Vec<MemoryFile> {
            days.iter()
                .enumerate()
                .map(|(index, day)| {
                    located_file(
                        first_id + index as i64,
                        micros(&format!("{day}T09:00:00")),
                        FAMILY_HOME,
                    )
                })
                .collect()
        };
        let files = library(
            vec![
                visit(10_000, &["2024-07-10", "2024-07-11", "2024-07-12"]),
                visit(11_000, &["2024-12-20", "2024-12-21", "2024-12-22"]),
                visit(12_000, &["2025-07-05", "2025-07-06", "2025-07-07"]),
                visit(
                    13_000,
                    &[
                        "2025-12-19",
                        "2025-12-20",
                        "2025-12-21",
                        "2025-12-24",
                        "2025-12-31",
                        "2026-01-01",
                    ],
                ),
                stay(1000, "2025-12-28T10:00:00", 20, 20, NIJMEGEN),
            ],
            &[(&[BERLIN], "2023-01-01T12:00:00", "2026-10-25T12:00:00", 1)],
        );

        assert_eq!(trips(files), named(&[]));
    }

    #[test]
    fn shared_photos_stay_shared_when_your_own_photos_have_no_location() {
        let mut files = shared(library(
            vec![stay(1000, "2024-03-09T10:00:00", 12, 180, PARIS)],
            &AMSTERDAM_HOME,
        ));
        files.push(MemoryFile {
            location: None,
            ..file(9_000_000, "2024-01-01T10:00:00")
        });

        assert_eq!(trips(files), named(&[]));
    }

    #[test]
    fn a_sparse_holiday_in_a_country_you_move_to_later_stays_whole() {
        let mut holiday = stay(1000, "2023-06-10T09:00:00", 6, 60, LAS_VEGAS);
        holiday.extend(stay(1100, "2023-06-15T09:00:00", 6, 60, LAS_VEGAS));
        let files = library(
            vec![holiday],
            &[
                (
                    &[AMSTERDAM],
                    "2023-01-01T12:00:00",
                    "2024-12-31T12:00:00",
                    1,
                ),
                (&[PASADENA], "2025-01-01T12:00:00", "2026-10-25T12:00:00", 1),
            ],
        );

        assert_eq!(trips(files), named(&[(1, "Las Vegas")]));
    }

    #[test]
    fn a_road_trip_to_both_sides_of_home_is_a_trip() {
        let mut road_trip = stay(1000, "2024-06-10T09:00:00", 12, 120, GRONINGEN);
        road_trip.extend(stay(1100, "2024-06-12T09:00:00", 12, 120, BRUGES));
        let files = library(vec![road_trip], &AMSTERDAM_HOME);

        assert_eq!(trips(files), named(&[(1, "Bruges & Groningen")]));
    }

    #[test]
    fn a_village_next_to_a_town_is_named_after_the_town_only_when_you_photographed_the_town_too() {
        let mut first = stay(1000, "2024-01-10T09:00:00", 20, 240, BEACH_VILLAGE);
        first.extend(stay(1100, "2024-01-11T10:00:00", 8, 60, COAST_TOWN));
        let mut second = stay(2000, "2025-01-10T09:00:00", 20, 240, BEACH_VILLAGE);
        second.extend(stay(2100, "2025-01-11T10:00:00", 2, 60, COAST_TOWN));
        let files = library(vec![first, second], &AMSTERDAM_HOME);

        assert_eq!(
            trips(files),
            named(&[(1, "Coast Town"), (2, "Beach Village")])
        );
    }

    #[test]
    fn entries_for_one_place_count_together_but_namesakes_and_neighbours_stay_apart() {
        let mut harbour = stay(1000, "2024-08-10T09:00:00", 5, 240, HARBOUR_TOWN);
        harbour.extend(stay(1100, "2024-08-11T09:00:00", 4, 240, HARBOUR_TOWN_WEST));
        harbour.extend(stay(1200, "2024-08-12T09:00:00", 3, 240, HILL_VILLAGE));
        let mut villages = stay(2000, "2025-02-10T09:00:00", 10, 240, TEMPLE_VILLAGE);
        villages.extend(stay(2100, "2025-02-12T09:00:00", 10, 240, RIVER_VILLAGE));
        let mut namesakes = stay(3000, "2025-09-10T09:00:00", 8, 240, SAN_MARCO_NORTH);
        namesakes.extend(stay(3100, "2025-09-12T09:00:00", 8, 240, SAN_MARCO_SOUTH));
        namesakes.extend(stay(3200, "2025-09-14T09:00:00", 4, 240, ROME));
        let files = library(vec![harbour, villages, namesakes], &AMSTERDAM_HOME);

        assert_eq!(
            trips(files),
            named(&[
                (1, "Porto Belém"),
                (2, "River Village & Temple Village"),
                (3, "Italy")
            ])
        );
    }

    #[test]
    fn a_trip_across_a_foreign_country_is_named_after_the_country_unless_one_city_has_most_photos()
    {
        let mut tour = stay(1000, "2023-04-10T09:00:00", 14, 240, ROME);
        tour.extend(stay(1100, "2023-04-14T09:00:00", 8, 240, FLORENCE));
        let mut city_break = stay(2000, "2024-10-10T09:00:00", 18, 240, ROME);
        city_break.extend(stay(2100, "2024-10-14T09:00:00", 4, 240, FLORENCE));
        let mut around_rome = stay(3000, "2026-04-10T09:00:00", 14, 240, ROME);
        around_rome.extend(stay(3100, "2026-04-14T09:00:00", 8, 240, TIVOLI));
        let files = library(vec![tour, city_break, around_rome], &AMSTERDAM_HOME);

        assert_eq!(
            trips(files),
            named(&[(1, "Italy"), (2, "Rome"), (3, "Rome")])
        );
    }

    #[test]
    fn a_trip_abroad_leaves_out_photos_from_home_before_and_after_it() {
        let mut holiday = stay(2000, "2024-06-09T18:00:00", 3, 60, ROTTERDAM);
        holiday.extend(stay(2003, "2024-06-10T06:00:00", 2, 30, ROTTERDAM));
        holiday.extend(stay(1100, "2024-06-10T10:00:00", 1, 0, MATTERHORN_BORDER));
        holiday.extend(stay(1000, "2024-06-10T15:00:00", 7, 480, ROME));
        holiday.extend(stay(1101, "2024-06-13T03:00:00", 1, 0, MATTERHORN_BORDER));
        holiday.extend(stay(2005, "2024-06-13T12:00:00", 1, 0, ROTTERDAM));
        let mut road_trip = stay(3000, "2025-05-01T09:00:00", 10, 180, GRONINGEN);
        road_trip.extend(stay(4000, "2025-05-02T20:00:00", 14, 360, ROME));
        let files = library(vec![holiday, road_trip], &AMSTERDAM_HOME);
        let rome = memories(files.clone())
            .into_iter()
            .find(|memory| memory.file_ids.contains(&1000))
            .unwrap();
        let newest_first: Vec<i64> = memories(files.clone())
            .iter()
            .filter(|memory| matches!(memory.kind, MemoryKind::Trip(_)))
            .map(|memory| memory.file_ids[0] / 1000)
            .collect();

        assert!(rome.file_ids.contains(&1100) && rome.file_ids.contains(&1101));
        assert_eq!(newest_first, [4, 3, 1]);
        assert_eq!(
            trips(files),
            named(&[(1, "Rome"), (3, "Groningen"), (4, "Rome")])
        );
    }

    #[test]
    fn towns_and_villages_split_across_entries_are_measured_as_whole_places() {
        let mut split_village = stay(1000, "2024-03-10T09:00:00", 10, 120, BEACH_VILLAGE);
        split_village.extend(stay(
            1100,
            "2024-03-11T09:00:00",
            10,
            120,
            BEACH_VILLAGE_SOUTH,
        ));
        split_village.extend(stay(1200, "2024-03-12T09:00:00", 4, 60, COAST_TOWN));
        let mut chain = stay(2000, "2025-03-10T09:00:00", 30, 120, TEMPLE_VILLAGE);
        chain.extend(stay(2100, "2025-03-13T09:00:00", 10, 60, MARKET_TOWN));
        chain.extend(stay(2200, "2025-03-14T09:00:00", 4, 60, DISTRICT_TOWN));
        let mut split_town = stay(3000, "2026-03-10T09:00:00", 15, 120, BEACH_VILLAGE);
        split_town.extend(stay(3100, "2026-03-12T09:00:00", 3, 60, COAST_TOWN));
        split_town.extend(stay(3200, "2026-03-12T14:00:00", 3, 60, COAST_TOWN_NORTH));
        let files = library(vec![split_village, chain, split_town], &AMSTERDAM_HOME);

        assert_eq!(
            trips(files),
            named(&[(1, "Beach Village"), (2, "Market Town"), (3, "Coast Town")])
        );
    }

    #[test]
    fn a_town_takes_in_a_village_only_with_photos_of_its_own() {
        let mut trip = stay(1000, "2024-05-10T09:00:00", 12, 120, BEACH_VILLAGE);
        trip.extend(stay(1100, "2024-05-12T09:00:00", 6, 120, HILL_VILLAGE));
        trip.extend(stay(1200, "2024-05-13T09:00:00", 3, 60, COAST_TOWN));

        assert_eq!(
            trips(library(vec![trip], &AMSTERDAM_HOME)),
            named(&[(1, "Beach Village")])
        );
    }

    #[test]
    fn trips_leave_out_a_few_photos_from_the_way_there_and_back_but_keep_the_stops_of_a_tour() {
        let mut rome = stay(9000, "2024-05-10T21:00:00", 1, 0, PARIS);
        rome.extend(stay(1000, "2024-05-11T10:00:00", 30, 180, ROME));
        rome.extend(stay(9100, "2024-05-15T09:00:00", 1, 0, FLORENCE));
        let mut tour = stay(2000, "2025-06-01T09:00:00", 1, 0, BRUSSELS);
        tour.extend(stay(2001, "2025-06-01T12:00:00", 1, 0, LUXEMBOURG));
        tour.extend(stay(2002, "2025-06-01T18:00:00", 30, 240, ZURICH));
        tour.extend(stay(2100, "2025-06-07T10:00:00", 1, 0, ZERMATT));
        tour.extend(stay(2101, "2025-06-07T14:00:00", 1, 0, PARIS));
        let files = library(vec![rome, tour], &AMSTERDAM_HOME);
        let zurich = trip_with(&files, 2002);

        assert!(zurich.contains(&2000) && zurich.contains(&2101));
        assert_eq!(trips(files), named(&[(1, "Rome"), (2, "Zurich")]));
    }

    #[test]
    fn shared_photos_never_decide_where_a_trip_starts_or_ends() {
        let mut rome = stay(9000, "2024-05-10T21:00:00", 1, 0, PARIS);
        rome.extend(shared(stay(9300, "2024-05-10T21:30:00", 2, 20, PARIS)));
        rome.extend(stay(1000, "2024-05-11T10:00:00", 30, 180, ROME));
        rome.extend(shared(stay(1500, "2024-05-15T08:00:00", 2, 20, ROME)));
        rome.extend(stay(9100, "2024-05-15T20:00:00", 1, 0, FLORENCE));
        rome.extend(shared(stay(9101, "2024-05-15T20:00:00", 1, 0, FLORENCE)));
        let mut day_out = stay(2000, "2025-05-10T08:00:00", 1, 0, ROME_NORTH);
        day_out.extend(shared(stay(2001, "2025-05-10T10:00:00", 20, 20, ROME)));
        day_out.extend(stay(2100, "2025-05-10T19:00:00", 1, 0, ROME_SOUTH));
        let mut barely_a_stray = stay(3000, "2026-01-10T21:00:00", 1, 0, PARIS);
        barely_a_stray.extend(stay(3001, "2026-01-11T10:00:00", 19, 180, ROME));
        barely_a_stray.extend(shared(stay(3500, "2026-01-11T10:30:00", 1, 0, ROME)));
        let mut drifting = stay(9400, "2023-06-10T20:00:00", 1, 0, ROME_NORTH);
        drifting.extend(shared(stay(4500, "2023-06-10T21:00:00", 1, 0, NEAR_ROME)));
        drifting.extend(stay(4000, "2023-06-11T10:00:00", 30, 180, ROME));
        let files = library(
            vec![rome, day_out, barely_a_stray, drifting],
            &AMSTERDAM_HOME,
        );
        let day_out_trip = trip_with(&files, 2001);

        assert!(trip_with(&files, 1000).contains(&1501));
        assert!(day_out_trip.contains(&2000) && day_out_trip.contains(&2100));
        assert!(trip_with(&files, 3001).contains(&3000));
        assert_eq!(
            trips(files),
            named(&[(1, "Rome"), (2, "Rome"), (3, "Rome"), (4, "Rome")])
        );
    }

    #[test]
    fn shared_photos_before_or_after_your_own_stay_only_at_a_stop_you_kept() {
        let mut at_the_place_before_you = stay(9000, "2023-01-10T20:00:00", 1, 0, ROME_NORTH);
        at_the_place_before_you.extend(shared(stay(1500, "2023-01-10T21:00:00", 1, 0, ROME)));
        at_the_place_before_you.extend(stay(1000, "2023-01-11T10:00:00", 30, 180, ROME));
        let mut away_from_your_photo = stay(9100, "2023-08-10T14:00:00", 1, 0, ROME_NORTH);
        away_from_your_photo.extend(shared(stay(9101, "2023-08-10T23:30:00", 1, 0, ROME_NORTH)));
        away_from_your_photo.extend(stay(2000, "2023-08-11T08:00:00", 30, 180, ROME));
        let mut beside_a_kept_photo = stay(9200, "2024-03-10T20:00:00", 1, 0, ROME_SOUTH);
        beside_a_kept_photo.extend(shared(stay(3500, "2024-03-10T21:00:00", 1, 0, ROME)));
        beside_a_kept_photo.extend(stay(3000, "2024-03-11T08:00:00", 1, 0, ROME));
        beside_a_kept_photo.extend(stay(3001, "2024-03-11T11:00:00", 1, 0, NORTH_EDGE_OF_ROME));
        beside_a_kept_photo.extend(stay(3002, "2024-03-11T14:00:00", 30, 180, ROME_NORTH));
        let mut beside_a_photo_from_home = stay(9300, "2024-10-10T18:00:00", 1, 0, DUTCH_COAST);
        beside_a_photo_from_home.extend(shared(stay(
            9301,
            "2024-10-10T18:10:00",
            1,
            0,
            BELGIAN_COAST,
        )));
        beside_a_photo_from_home.extend(stay(4000, "2024-10-11T10:00:00", 30, 180, ROME));
        let mut at_a_last_stop = stay(5000, "2025-05-11T10:00:00", 30, 180, ROME);
        at_a_last_stop.extend(stay(5100, "2025-05-15T09:00:00", 1, 0, FLORENCE));
        at_a_last_stop.extend(stay(5101, "2025-05-15T12:00:00", 1, 0, BOLOGNA));
        at_a_last_stop.extend(shared(stay(5500, "2025-05-15T12:30:00", 1, 0, BOLOGNA)));
        at_a_last_stop.extend(stay(9400, "2025-05-16T08:00:00", 1, 0, DUTCH_COAST));
        let mut at_the_same_moment = stay(600, "2025-12-10T10:00:00", 1, 0, PARIS);
        at_the_same_moment.extend(shared(stay(601, "2025-12-10T10:00:00", 1, 0, PARIS)));
        at_the_same_moment.extend(stay(6100, "2025-12-10T10:00:00", 30, 180, ROME));
        let mut near_a_stop_only_through_a_stray =
            stay(9500, "2026-02-10T20:00:00", 1, 0, ROME_NORTH);
        near_a_stop_only_through_a_stray.extend(shared(stay(
            9501,
            "2026-02-10T21:00:00",
            1,
            0,
            JUST_SOUTH_OF_ROME_NORTH,
        )));
        near_a_stop_only_through_a_stray.extend(stay(7000, "2026-02-11T10:00:00", 20, 180, ROME));
        near_a_stop_only_through_a_stray.extend(stay(
            7500,
            "2026-02-13T23:00:00",
            1,
            0,
            BEYOND_ROME_NORTH,
        ));
        near_a_stop_only_through_a_stray.extend(stay(7020, "2026-02-14T08:00:00", 20, 180, ROME));
        let files = library(
            vec![
                at_the_place_before_you,
                away_from_your_photo,
                beside_a_kept_photo,
                beside_a_photo_from_home,
                at_a_last_stop,
                at_the_same_moment,
                near_a_stop_only_through_a_stray,
            ],
            &AMSTERDAM_HOME,
        );

        assert_eq!(trip_with(&files, 1000)[0], 1500);
        assert_eq!(trip_with(&files, 3000)[0], 3500);
        for first in [2000, 4000, 6100, 7000] {
            assert_eq!(trip_with(&files, first)[0], first);
        }
        assert!(trip_with(&files, 5000).contains(&5500));
        assert!(trip_with(&files, 7000).contains(&7500));
        assert_eq!(
            trips(files),
            named(&[
                (1, "Rome"),
                (2, "Rome"),
                (3, "Italy"),
                (4, "Rome"),
                (5, "Rome"),
                (6, "Rome"),
                (7, "Rome")
            ])
        );
    }

    #[test]
    fn shared_photos_at_a_kept_stop_stay_when_a_long_trip_splits_by_country() {
        let mut long_trip = stay(1000, "2024-07-01T09:00:00", 40, 720, LUXEMBOURG);
        long_trip.extend(shared(stay(1500, "2024-07-21T07:00:00", 1, 0, LUXEMBOURG)));
        long_trip.extend(stay(2000, "2024-07-21T08:00:00", 30, 720, TRIER));
        let files = library(vec![long_trip], &AMSTERDAM_HOME);

        assert!(trip_with(&files, 1000).contains(&1500));
        assert_eq!(trips(files), named(&[(1, "Luxembourg"), (2, "Trier")]));
    }

    #[test]
    fn a_short_country_leg_joins_its_neighbour_whatever_shared_photos_it_has() {
        let mut long_trip = stay(1000, "2024-07-01T09:00:00", 30, 720, PARIS);
        long_trip.extend(stay(1100, "2024-07-16T09:00:00", 8, 720, LUXEMBOURG));
        long_trip.extend(shared(stay(2500, "2024-07-20T07:00:00", 3, 10, TRIER)));
        long_trip.extend(stay(2000, "2024-07-20T09:00:00", 40, 720, TRIER));
        let files = library(vec![long_trip], &AMSTERDAM_HOME);
        let paris = trip_with(&files, 1000);

        assert!((1100..1108).all(|id| paris.contains(&id)));
        assert_eq!(trips(files), named(&[(1, "Paris"), (2, "Trier")]));
    }

    #[test]
    fn a_shared_photo_left_out_of_a_trip_never_takes_the_trip_away() {
        let mut rome = stay(9300, "2024-10-10T18:00:00", 2, 5, DUTCH_COAST);
        rome.extend(stay(1000, "2024-10-11T10:00:00", 9, 180, ROME));
        let mut with_a_shared_photo = rome.clone();
        with_a_shared_photo.extend(shared(stay(
            9302,
            "2024-10-10T18:10:00",
            1,
            0,
            BELGIAN_COAST,
        )));

        assert_eq!(
            trips(library(vec![rome], &AMSTERDAM_HOME)),
            named(&[(1, "Rome")])
        );
        assert_eq!(
            trips(library(vec![with_a_shared_photo], &AMSTERDAM_HOME)),
            named(&[(1, "Rome")])
        );
    }

    #[test]
    fn a_home_country_end_left_with_too_few_photos_is_not_a_trip_of_its_own() {
        let mut files = stay(2000, "2024-05-10T18:00:00", 2, 5, DUTCH_COAST);
        files.extend(shared(stay(2100, "2024-05-10T18:10:00", 13, 5, ROTTERDAM)));
        files.extend(stay(1000, "2024-05-11T10:00:00", 30, 180, ROME));

        assert_eq!(
            trips(library(vec![files], &AMSTERDAM_HOME)),
            named(&[(1, "Rome")])
        );
    }

    #[test]
    fn shared_photos_between_the_countries_of_a_long_trip_never_make_a_trip_of_their_own() {
        let mut long_trip = stay(1000, "2024-07-01T09:00:00", 40, 720, BELGIAN_COAST);
        long_trip.extend(shared(stay(
            1500,
            "2024-07-20T22:00:00",
            12,
            100,
            DUTCH_COAST,
        )));
        long_trip.extend(stay(2000, "2024-07-22T20:00:00", 30, 720, GRONINGEN));

        assert_eq!(
            trips(library(vec![long_trip], &AMSTERDAM_HOME)),
            vec![(1, None), (2, Some("Groningen".to_owned()))]
        );
    }

    #[test]
    fn shared_photos_taken_as_your_trip_starts_stay_only_near_your_photos() {
        let mut files = shared(stay(999, "2024-05-11T10:00:00", 1, 0, ROME_NORTH));
        files.extend(stay(1000, "2024-05-11T10:00:00", 30, 180, ROME));
        files.extend(shared(stay(1998, "2024-05-11T10:00:00", 1, 0, ROME_NORTH)));
        files.extend(shared(stay(1999, "2024-05-11T10:00:00", 1, 0, ROME)));
        let rome = trip_with(&library(vec![files], &AMSTERDAM_HOME), 1000);

        assert!(!rome.contains(&999) && !rome.contains(&1998) && rome.contains(&1999));
    }

    #[test]
    fn shared_photos_from_abroad_never_turn_a_trip_at_home_into_one_abroad() {
        let mut coast = stay(1000, "2024-08-10T18:00:00", 6, 30, DUTCH_COAST);
        coast.extend(shared(stay(
            1500,
            "2024-08-10T21:00:00",
            13,
            20,
            BELGIAN_COAST,
        )));
        coast.extend(stay(1006, "2024-08-11T08:00:00", 6, 30, DUTCH_COAST));
        let files = library(vec![coast], &AMSTERDAM_HOME);
        let trip = trip_with(&files, 1000);

        assert!((1000..1012).all(|id| trip.contains(&id)));
    }

    #[test]
    fn shared_photos_left_at_home_never_make_the_trip_abroad_a_trip() {
        let mut files = stay(9300, "2024-10-10T18:00:00", 1, 0, DUTCH_COAST);
        files.extend(shared(stay(
            9301,
            "2024-10-10T18:10:00",
            6,
            5,
            BELGIAN_COAST,
        )));
        files.extend(stay(9310, "2024-10-10T18:40:00", 1, 0, DUTCH_COAST));
        files.extend(stay(1000, "2024-10-11T10:00:00", 3, 180, ROME));

        assert_eq!(trips(library(vec![files], &AMSTERDAM_HOME)), named(&[]));
    }

    #[test]
    fn a_road_trip_through_many_small_stops_stays_whole() {
        let start = micros("2024-06-01T09:00:00");
        let road_trip: Vec<MemoryFile> = (0..41)
            .map(|index| {
                let stop = if index < 2 { index } else { index - 1 };
                located_file(
                    1000 + index,
                    start + index * 2 * HOUR,
                    (46.0, -1.0 + stop as f64 * 0.35),
                )
            })
            .collect();
        let files = library(vec![road_trip], &AMSTERDAM_HOME);

        assert_eq!(trip_with(&files, 1000).len(), 41);
    }

    #[test]
    fn a_trip_left_with_too_few_photos_by_its_shared_photos_is_not_a_trip() {
        let mut files = stay(9300, "2024-10-10T18:00:00", 1, 0, DUTCH_COAST);
        files.extend(shared(stay(
            9301,
            "2024-10-10T18:10:00",
            13,
            5,
            BELGIAN_COAST,
        )));
        files.extend(stay(1000, "2024-10-11T10:00:00", 2, 180, ROME));

        assert_eq!(trips(library(vec![files], &AMSTERDAM_HOME)), named(&[]));
    }

    #[test]
    fn a_trip_across_the_date_line_is_centered_on_it() {
        let mut trip = stay(1000, "2024-03-09T08:00:00", 32, 180, TAVEUNI_WEST);
        trip.extend(stay(1032, "2024-03-13T08:00:00", 8, 90, TAVEUNI_EAST));

        let locations: Vec<Coordinate> = memories(library(vec![trip], &AMSTERDAM_HOME))
            .into_iter()
            .filter_map(|memory| match memory.kind {
                MemoryKind::Trip(trip) => Some(trip.location),
                _ => None,
            })
            .collect();

        assert_eq!(locations.len(), 1);
        assert!(
            locations[0].distance_km(Coordinate::new(-16.80, 179.994)) < 0.1,
            "{locations:?}"
        );
    }

    #[test]
    fn repeat_visits_across_the_date_line_count_as_one_destination() {
        let mixed = |first_id: i64, start: &str, west: f64, east: f64| {
            let mut files = stay(first_id, start, 12, 120, (TAVEUNI_WEST.0, west));
            for file in files.iter_mut().skip(1).step_by(2) {
                file.location = Some(Coordinate::new(TAVEUNI_WEST.0, east));
            }
            files
        };
        let mixed_visits = vec![
            mixed(1000, "2024-03-02T08:00:00", 179.99, -179.98),
            mixed(2000, "2024-03-16T08:00:00", 179.99, -179.98),
            mixed(3000, "2024-03-30T08:00:00", 179.98, -179.99),
            mixed(4000, "2024-04-13T08:00:00", 179.98, -179.99),
        ];
        let one_sided_visits = vec![
            stay(1000, "2024-03-02T08:00:00", 12, 120, TAVEUNI_WEST),
            stay(2000, "2024-03-16T08:00:00", 12, 120, TAVEUNI_EAST),
            stay(3000, "2024-03-30T08:00:00", 12, 120, TAVEUNI_WEST),
            stay(4000, "2024-04-13T08:00:00", 12, 120, TAVEUNI_EAST),
        ];

        for visits in [mixed_visits, one_sided_visits] {
            assert_eq!(
                trips(library(visits[..2].to_vec(), &AMSTERDAM_HOME)).len(),
                2
            );
            assert_eq!(trips(library(visits, &AMSTERDAM_HOME)), named(&[]));
        }
    }

    #[test]
    fn repeated_itineraries_count_as_one_destination_in_either_direction() {
        let itinerary = |first_id: i64, start: &str, stops: [(f64, f64); 3]| {
            let start = micros(start);
            stops
                .iter()
                .enumerate()
                .flat_map(|(stop, &place)| {
                    (0..10).map(move |index| {
                        located_file(
                            first_id + stop as i64 * 10 + index,
                            start + stop as i64 * 2 * MICROS_PER_DAY + index * HOUR,
                            place,
                        )
                    })
                })
                .collect::<Vec<_>>()
        };
        let forward = [LOS_ANGELES, SYDNEY, LONDON];
        let reverse = [LONDON, SYDNEY, LOS_ANGELES];
        let itineraries = vec![
            itinerary(1000, "2024-03-02T08:00:00", forward),
            itinerary(2000, "2024-04-06T08:00:00", reverse),
            itinerary(3000, "2024-05-11T08:00:00", forward),
            itinerary(4000, "2024-06-15T08:00:00", reverse),
        ];

        assert_eq!(trips(library(itineraries, &AMSTERDAM_HOME)), named(&[]));
    }

    #[test]
    fn trip_keys_round_exact_ties_like_before() {
        for longitudes in [vec![0.125], vec![0.1240234375, 0.1259765625]] {
            let mut trip = stay(1000, "2024-03-09T08:00:00", 40, 180, (51.55, 0.125));
            for (index, file) in trip.iter_mut().enumerate() {
                file.location = Some(Coordinate::new(51.55, longitudes[index % longitudes.len()]));
            }

            let keys: Vec<String> = memories(library(vec![trip], &AMSTERDAM_HOME))
                .into_iter()
                .filter_map(|memory| match memory.kind {
                    MemoryKind::Trip(trip) => Some(trip.key),
                    _ => None,
                })
                .collect();

            assert_eq!(keys.len(), 1);
            assert!(keys[0].starts_with("trip_51.55_0.13_"), "{keys:?}");
        }
    }
}
