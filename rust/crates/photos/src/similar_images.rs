use std::{
    cmp::Reverse,
    collections::{BTreeSet, HashMap, HashSet},
    ops::RangeInclusive,
};

use crate::{
    files::{File, Kind},
    ml_store::{Index, MlStore, Result},
};

pub const CLOSE_DISTANCE: f64 = 0.001;
pub const SIMILAR_DISTANCE: f64 = 0.02;
pub const DEFAULT_DISTANCE: f64 = 0.04;
pub const DISTANCE_RANGE: RangeInclusive<f64> = 0.01..=0.15;
const NEIGHBORS: usize = 100;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Tier {
    Close,
    Similar,
    Related,
}

impl Tier {
    pub fn name(self) -> &'static str {
        match self {
            Self::Close => "close",
            Self::Similar => "similar",
            Self::Related => "related",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Group {
    pub file_ids: Vec<i64>,
    pub furthest_distance: f64,
}

impl Group {
    pub fn tier(&self) -> Tier {
        if self.furthest_distance <= CLOSE_DISTANCE {
            Tier::Close
        } else if self.furthest_distance <= SIMILAR_DISTANCE {
            Tier::Similar
        } else {
            Tier::Related
        }
    }
}

pub type People = HashMap<i64, BTreeSet<String>>;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Candidate {
    pub file_id: i64,
    pub created_at_micros: i64,
}

pub fn candidate(
    file: &File,
    album_ids: &[i64],
    hidden_albums: &HashSet<i64>,
    user_id: i64,
) -> Option<Candidate> {
    (file.owner_id == user_id
        && file.kind != Kind::Video
        && !in_hidden_album(album_ids, hidden_albums))
    .then_some(Candidate {
        file_id: file.id,
        created_at_micros: file.created_at_micros,
    })
}

pub fn in_hidden_album(album_ids: &[i64], hidden_albums: &HashSet<i64>) -> bool {
    album_ids.iter().any(|id| hidden_albums.contains(id))
}

type Neighbors = Vec<(i64, f64)>;

pub fn groups(
    store: &MlStore,
    candidates: &[Candidate],
    people: &People,
    max_distance: f64,
    exact: bool,
) -> Result<Vec<Group>> {
    store.fill_clip_index(false)?;
    let indexed = store.db().clip_indexed_file_with_version()?;
    let mut newest_first: Vec<Candidate> = candidates
        .iter()
        .copied()
        .filter(|candidate| indexed.contains_key(&candidate.file_id))
        .collect();
    newest_first.sort_by_key(|candidate| Reverse((candidate.created_at_micros, candidate.file_id)));
    let mut seen = HashSet::new();
    newest_first.retain(|candidate| seen.insert(candidate.file_id));
    if newest_first.is_empty() {
        return Ok(Vec::new());
    }
    let keys: Vec<String> = newest_first
        .iter()
        .map(|candidate| candidate.file_id.to_string())
        .collect();
    let found = store.bulk_search_stored(
        Index::Clip,
        &keys,
        NEIGHBORS,
        Some(max_distance as f32),
        exact,
        true,
    )?;
    if let Err(error) = store.release() {
        log::warn!("could not save the similar images search graph: {error}");
    }
    let matches: Vec<(i64, Neighbors)> = found
        .into_iter()
        .filter_map(|found| {
            let neighbors = found
                .matches
                .into_iter()
                .filter_map(|neighbor| {
                    Some((neighbor.key.parse().ok()?, f64::from(neighbor.distance)))
                })
                .collect();
            Some((found.key.parse().ok()?, neighbors))
        })
        .collect();
    Ok(group(&matches, &seen, people, max_distance))
}

fn group(
    matches: &[(i64, Neighbors)],
    candidates: &HashSet<i64>,
    people: &People,
    max_distance: f64,
) -> Vec<Group> {
    let seeds = Seeds {
        matches,
        candidates,
        people,
    };
    let mut used = HashSet::new();
    let mut groups = seeds.group(CLOSE_DISTANCE, false, &mut used);
    groups.extend(seeds.group(max_distance, true, &mut used));
    groups
}

struct Seeds<'a> {
    matches: &'a [(i64, Neighbors)],
    candidates: &'a HashSet<i64>,
    people: &'a People,
}

impl Seeds<'_> {
    fn people_in(&self, file_id: i64) -> Option<&BTreeSet<String>> {
        self.people
            .get(&file_id)
            .filter(|people| !people.is_empty())
    }

    fn group(&self, max_distance: f64, same_people: bool, used: &mut HashSet<i64>) -> Vec<Group> {
        let mut groups = Vec::new();
        for (seed, neighbors) in self.matches {
            if used.contains(seed) || !self.candidates.contains(seed) {
                continue;
            }
            let mut file_ids = Vec::new();
            let mut furthest_distance: f64 = 0.0;
            for &(other, distance) in neighbors {
                if other == *seed || used.contains(&other) {
                    continue;
                }
                if distance > max_distance {
                    break;
                }
                if !self.candidates.contains(&other)
                    || (same_people && self.people_in(*seed) != self.people_in(other))
                {
                    continue;
                }
                file_ids.push(other);
                furthest_distance = furthest_distance.max(distance);
                used.insert(other);
            }
            if file_ids.is_empty() {
                continue;
            }
            file_ids.push(*seed);
            used.insert(*seed);
            groups.push(Group {
                file_ids,
                furthest_distance,
            });
        }
        groups
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use ente_core::crypto::{Header, Key};

    use super::{Candidate, Group, Neighbors, People, Tier, candidate, group, groups};
    use crate::files::{File, Kind};
    use crate::ml_db::ClipEmbedding;
    use crate::ml_store::{Index, MlStore};

    fn people(entries: &[(i64, &[&str])]) -> People {
        entries
            .iter()
            .map(|(file_id, names)| {
                (
                    *file_id,
                    names.iter().map(|name| (*name).to_owned()).collect(),
                )
            })
            .collect()
    }

    fn candidates(ids: &[i64]) -> HashSet<i64> {
        ids.iter().copied().collect()
    }

    fn matches(entries: &[(i64, &[(i64, f64)])]) -> Vec<(i64, Neighbors)> {
        entries
            .iter()
            .map(|(file_id, neighbors)| (*file_id, neighbors.to_vec()))
            .collect()
    }

    fn found(file_ids: &[i64], furthest_distance: f64) -> Group {
        Group {
            file_ids: file_ids.to_vec(),
            furthest_distance,
        }
    }

    #[test]
    fn close_copies_group_whoever_is_in_them() {
        let matches = matches(&[(1, &[(2, 0.0005)]), (2, &[(1, 0.0005)])]);

        let groups = group(
            &matches,
            &candidates(&[1, 2]),
            &people(&[(1, &["ada"])]),
            0.04,
        );

        assert_eq!(groups, [found(&[2, 1], 0.0005)]);
        assert_eq!(groups[0].tier(), Tier::Close);
    }

    #[test]
    fn similar_files_group_only_with_the_same_people() {
        let matches = matches(&[
            (1, &[(2, 0.01), (3, 0.012), (4, 0.02)]),
            (3, &[(5, 0.03)]),
            (4, &[(6, 0.035)]),
        ]);
        let people = people(&[
            (1, &["ada", "alan"]),
            (2, &["alan", "ada"]),
            (3, &["grace"]),
            (5, &["grace"]),
            (6, &[]),
        ]);

        let groups = group(&matches, &candidates(&[1, 2, 3, 4, 5, 6]), &people, 0.04);

        assert_eq!(
            groups,
            [
                found(&[2, 1], 0.01),
                found(&[5, 3], 0.03),
                found(&[6, 4], 0.035)
            ]
        );
    }

    #[test]
    fn close_copies_are_grouped_before_similar_shots() {
        let matches = matches(&[
            (1, &[(3, 0.01), (2, 0.011)]),
            (2, &[(3, 0.0004), (1, 0.011)]),
            (3, &[(2, 0.0004), (1, 0.01)]),
        ]);

        let groups = group(&matches, &candidates(&[1, 2, 3]), &People::new(), 0.04);

        assert_eq!(groups, [found(&[3, 2], 0.0004)]);
    }

    #[test]
    fn a_seed_ignores_other_files_and_stops_at_the_threshold() {
        let matches = matches(&[
            (1, &[(1, 0.0), (9, 0.005), (2, 0.03), (3, 0.05)]),
            (2, &[(1, 0.03)]),
            (3, &[(4, 0.06)]),
        ]);

        let groups = group(&matches, &candidates(&[1, 2, 3, 4]), &People::new(), 0.04);

        assert_eq!(groups, [found(&[2, 1], 0.03)]);
    }

    #[test]
    fn files_already_grouped_are_not_grouped_again() {
        let matches = matches(&[
            (1, &[(2, 0.01)]),
            (3, &[(2, 0.012), (4, 0.02)]),
            (4, &[(3, 0.02)]),
        ]);

        let groups = group(&matches, &candidates(&[1, 2, 3, 4]), &People::new(), 0.04);

        assert_eq!(groups, [found(&[2, 1], 0.01), found(&[4, 3], 0.02)]);
    }

    #[test]
    fn tiers_follow_the_furthest_distance() {
        let tiers: Vec<_> = [0.0, 0.001, 0.0011, 0.02, 0.0201, 0.15]
            .into_iter()
            .map(|distance| found(&[1, 2], distance).tier())
            .collect();

        assert_eq!(
            tiers,
            [
                Tier::Close,
                Tier::Close,
                Tier::Similar,
                Tier::Similar,
                Tier::Related,
                Tier::Related
            ]
        );
    }

    fn tilted(base: usize, toward: usize, distance: f64) -> Vec<f64> {
        let mut vector = vec![0.0; 512];
        vector[base] = 1.0 - distance;
        vector[toward] = (1.0 - vector[base] * vector[base]).sqrt();
        vector
    }

    fn clip(file_id: i64, embedding: Vec<f64>) -> ClipEmbedding {
        ClipEmbedding {
            file_id,
            embedding,
            version: 1,
        }
    }

    #[test]
    fn groups_the_candidates_in_the_clip_index() {
        let directory = tempfile::tempdir().unwrap();
        let store = MlStore::open(directory.path().join("ente.ml.db")).unwrap();
        store
            .db()
            .insert_clip_rows(&[
                clip(1, tilted(0, 1, 0.0)),
                clip(2, tilted(0, 1, 0.0003)),
                clip(3, tilted(0, 2, 0.015)),
                clip(4, tilted(0, 3, 0.0002)),
                clip(5, tilted(10, 11, 0.0)),
                clip(6, tilted(10, 11, 0.03)),
            ])
            .unwrap();
        let people = people(&[(2, &["ada"]), (3, &["ada"])]);
        let candidates = newest_first(&[5, 6, 3, 1, 2, 1, 7]);

        for exact in [true, false] {
            let groups = groups(&store, &candidates, &people, 0.04, exact).unwrap();

            assert_eq!(groups.len(), 2, "exact {exact}: {groups:?}");
            assert_eq!(groups[0].file_ids, [2, 1], "exact {exact}");
            assert_eq!(groups[0].tier(), Tier::Close, "exact {exact}");
            assert_eq!(groups[1].file_ids, [6, 5], "exact {exact}");
            assert_eq!(groups[1].tier(), Tier::Related, "exact {exact}");
        }
    }

    fn newest_first(file_ids: &[i64]) -> Vec<Candidate> {
        file_ids
            .iter()
            .enumerate()
            .map(|(position, &file_id)| Candidate {
                file_id,
                created_at_micros: -i64::try_from(position).unwrap(),
            })
            .collect()
    }

    #[test]
    fn the_newest_photo_seeds_first_whatever_the_input_order() {
        let directory = tempfile::tempdir().unwrap();
        let store = MlStore::open(directory.path().join("ente.ml.db")).unwrap();
        store
            .db()
            .insert_clip_rows(&[
                clip(1, angled(0.0)),
                clip(2, angled(0.15)),
                clip(3, angled(0.32)),
            ])
            .unwrap();
        let candidates =
            [(1, 10), (2, 30), (3, 20)].map(|(file_id, created_at_micros)| Candidate {
                file_id,
                created_at_micros,
            });

        for exact in [true, false] {
            let groups = groups(&store, &candidates, &People::new(), 0.04, exact).unwrap();

            assert_eq!(groups.len(), 1, "exact {exact}: {groups:?}");
            assert_eq!(groups[0].file_ids, [1, 3, 2], "exact {exact}");
        }
    }

    fn angled(radians: f64) -> Vec<f64> {
        let mut vector = vec![0.0; 512];
        vector[0] = radians.cos();
        vector[1] = radians.sin();
        vector
    }

    #[test]
    fn excluded_vectors_do_not_use_up_the_neighbours() {
        let directory = tempfile::tempdir().unwrap();
        let store = MlStore::open(directory.path().join("ente.ml.db")).unwrap();
        let mut rows: Vec<ClipEmbedding> = (100..200).map(|id| clip(id, angled(0.0))).collect();
        rows.extend([clip(1, angled(0.05)), clip(2, angled(-0.05))]);
        store.db().insert_clip_rows(&rows).unwrap();

        for exact in [true, false] {
            let groups =
                groups(&store, &newest_first(&[1, 2]), &People::new(), 0.04, exact).unwrap();

            assert_eq!(groups.len(), 1, "exact {exact}: {groups:?}");
            assert_eq!(groups[0].file_ids, [2, 1], "exact {exact}");
            assert_eq!(groups[0].tier(), Tier::Similar, "exact {exact}");
        }
    }

    #[test]
    fn the_search_graph_is_kept_for_the_next_run() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("ente.ml.db");
        let store = MlStore::open(&path).unwrap();
        let rows: Vec<ClipEmbedding> = (0..50)
            .map(|id| clip(id, angled(id as f64 / 10.0)))
            .collect();
        store.db().insert_clip_rows(&rows).unwrap();
        let candidates = newest_first(&(0..50).collect::<Vec<_>>());

        groups(&store, &candidates, &People::new(), 0.04, false).unwrap();
        drop(store);

        let reopened = MlStore::open(&path).unwrap();
        assert_eq!(reopened.build_pending_graphs(usize::MAX).unwrap(), 0);
    }

    #[test]
    fn groups_survive_a_failed_graph_save() {
        let directory = tempfile::tempdir().unwrap();
        let store = MlStore::open(directory.path().join("ente.ml.db")).unwrap();
        store
            .db()
            .insert_clip_rows(&[clip(1, angled(0.0)), clip(2, angled(0.05))])
            .unwrap();
        store.fill_clip_index(false).unwrap();
        let mut temporary_graph = store.index_path(Index::Clip).as_os_str().to_owned();
        temporary_graph.push(".graph.tmp");
        std::fs::create_dir(&temporary_graph).unwrap();

        let found = groups(&store, &newest_first(&[1, 2]), &People::new(), 0.04, false);

        let found = found.unwrap();
        assert_eq!(found.len(), 1, "{found:?}");
        assert_eq!(found[0].file_ids, [2, 1]);
    }

    fn photo(id: i64, owner_id: i64, kind: Kind) -> File {
        File {
            id,
            owner_id,
            updated_at_micros: 0,
            name: format!("{id}.jpg"),
            kind,
            created_at_micros: id * 10,
            modified_at_micros: None,
            location: None,
            caption: None,
            edited_name: None,
            edited_time: None,
            hash: None,
            date_time: None,
            offset_time: None,
            duration_seconds: None,
            width: None,
            height: None,
            size: None,
            visibility: None,
            key: Key::generate(),
            header: Header::try_from_slice(&[0; Header::BYTES]).unwrap(),
        }
    }

    #[test]
    fn candidates_are_own_photos_outside_hidden_albums() {
        let hidden = HashSet::from([9]);
        let visible = [1, 2];

        assert_eq!(
            candidate(&photo(1, 7, Kind::Image), &visible, &hidden, 7),
            Some(Candidate {
                file_id: 1,
                created_at_micros: 10
            })
        );
        for kind in [Kind::LivePhoto, Kind::Unknown] {
            assert!(candidate(&photo(2, 7, kind), &visible, &hidden, 7).is_some());
        }
        assert!(candidate(&photo(3, 7, Kind::Video), &visible, &hidden, 7).is_none());
        assert!(candidate(&photo(4, 8, Kind::Image), &visible, &hidden, 7).is_none());
        assert!(candidate(&photo(5, 7, Kind::Image), &[1, 9], &hidden, 7).is_none());
    }
}
