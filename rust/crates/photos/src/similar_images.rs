use std::{
    cmp::Reverse,
    collections::{BTreeSet, HashMap, HashSet},
    ops::RangeInclusive,
};

use crate::{
    files::{File, Kind},
    ml_db::{MlDb, try_file_id_from_face_id},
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

#[derive(Clone, Debug, PartialEq)]
pub struct Extended {
    pub groups: Vec<Group>,
    pub regrouped: bool,
}

pub fn groups(
    store: &MlStore,
    candidates: &[Candidate],
    people: &People,
    max_distance: f64,
    exact: bool,
) -> Result<Vec<Group>> {
    let photos = Photos::indexed(store, candidates)?;
    grouped(store, &photos, people, max_distance, exact, true)
}

pub fn library_groups(
    store: &MlStore,
    candidates: &[Candidate],
    max_distance: f64,
    exact: bool,
) -> Result<Vec<Group>> {
    let photos = Photos::indexed(store, candidates)?;
    let people = clustered_people(store.db())?;
    grouped(store, &photos, &people, max_distance, exact, false)
}

pub fn extend_library_groups(
    store: &MlStore,
    candidates: &[Candidate],
    mut groups: Vec<Group>,
    checked: &HashSet<i64>,
    max_distance: f64,
    exact: bool,
) -> Result<Extended> {
    let photos = Photos::indexed(store, candidates)?;
    let added: Vec<i64> = photos
        .newest_first
        .iter()
        .copied()
        .filter(|file_id| !checked.contains(file_id))
        .collect();
    if added.is_empty() {
        release(store);
        return Ok(Extended {
            groups,
            regrouped: false,
        });
    }
    let people = clustered_people(store.db())?;
    let matches = neighbors(store, &added, max_distance, exact, false)?;
    let seeds = Seeds {
        matches: &matches,
        candidates: &photos.ids,
        people: &people,
    };
    if seeds.need_regrouping(&groups, checked, max_distance) {
        return Ok(Extended {
            groups: grouped(store, &photos, &people, max_distance, exact, false)?,
            regrouped: true,
        });
    }
    release(store);
    seeds.join(&mut groups, max_distance);
    Ok(Extended {
        groups,
        regrouped: false,
    })
}

pub fn clustered_people(db: &MlDb) -> Result<People> {
    let mut people = People::new();
    db.for_each_person_face_id(|person_id, face_id| {
        if let Some(file_id) = try_file_id_from_face_id(&face_id) {
            people.entry(file_id).or_default().insert(person_id);
        }
    })?;
    Ok(people)
}

struct Photos {
    newest_first: Vec<i64>,
    ids: HashSet<i64>,
}

impl Photos {
    fn indexed(store: &MlStore, candidates: &[Candidate]) -> Result<Self> {
        store.fill_clip_index(false)?;
        let indexed = store.db().clip_indexed_file_with_version()?;
        let mut newest_first: Vec<Candidate> = candidates
            .iter()
            .copied()
            .filter(|candidate| indexed.contains_key(&candidate.file_id))
            .collect();
        newest_first
            .sort_by_key(|candidate| Reverse((candidate.created_at_micros, candidate.file_id)));
        let mut ids = HashSet::new();
        newest_first.retain(|candidate| ids.insert(candidate.file_id));
        Ok(Self {
            newest_first: newest_first
                .into_iter()
                .map(|candidate| candidate.file_id)
                .collect(),
            ids,
        })
    }
}

fn grouped(
    store: &MlStore,
    photos: &Photos,
    people: &People,
    max_distance: f64,
    exact: bool,
    among_photos: bool,
) -> Result<Vec<Group>> {
    if photos.newest_first.is_empty() {
        release(store);
        return Ok(Vec::new());
    }
    let matches = neighbors(
        store,
        &photos.newest_first,
        max_distance,
        exact,
        among_photos,
    )?;
    release(store);
    Ok(group(&matches, &photos.ids, people, max_distance))
}

fn neighbors(
    store: &MlStore,
    file_ids: &[i64],
    max_distance: f64,
    exact: bool,
    among_input: bool,
) -> Result<Vec<(i64, Neighbors)>> {
    let keys: Vec<String> = file_ids.iter().map(i64::to_string).collect();
    let found = store.bulk_search_stored(
        Index::Clip,
        &keys,
        NEIGHBORS,
        Some(max_distance as f32),
        exact,
        among_input,
    )?;
    Ok(found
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
        .collect())
}

fn release(store: &MlStore) {
    if let Err(error) = store.release() {
        log::warn!("could not save the similar images search graph: {error}");
    }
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

    fn same_people(&self, file_id: i64, other: i64) -> bool {
        self.people_in(file_id) == self.people_in(other)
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
                    || (same_people && !self.same_people(*seed, other))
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

    fn need_regrouping(&self, groups: &[Group], checked: &HashSet<i64>, max_distance: f64) -> bool {
        let grouped: HashSet<i64> = groups
            .iter()
            .flat_map(|group| group.file_ids.iter().copied())
            .collect();
        self.matches
            .iter()
            .filter(|(added, _)| self.candidates.contains(added))
            .any(|(added, neighbors)| {
                within(*added, neighbors, max_distance)
                    .filter(|(other, _)| self.candidates.contains(other))
                    .any(|(other, distance)| {
                        distance <= CLOSE_DISTANCE
                            || (checked.contains(&other)
                                && !grouped.contains(&other)
                                && self.same_people(*added, other))
                    })
            })
    }

    fn join(&self, groups: &mut Vec<Group>, max_distance: f64) {
        let mut group_of: HashMap<i64, usize> = groups
            .iter()
            .enumerate()
            .flat_map(|(index, group)| group.file_ids.iter().map(move |&file_id| (file_id, index)))
            .collect();
        let mut ungrouped = Vec::new();
        for (added, neighbors) in self.matches {
            if !self.candidates.contains(added) {
                continue;
            }
            let joined = within(*added, neighbors, max_distance)
                .filter(|(other, _)| self.same_people(*added, *other))
                .find_map(|(other, distance)| {
                    group_of
                        .get(&other)
                        .copied()
                        .filter(|&index| groups[index].tier() != Tier::Close)
                        .map(|index| (index, distance))
                });
            match joined {
                Some((index, distance)) => {
                    let group = &mut groups[index];
                    group.file_ids.push(*added);
                    group.furthest_distance = group.furthest_distance.max(distance);
                    group_of.insert(*added, index);
                }
                None => ungrouped.push((*added, neighbors.clone())),
            }
        }
        let mut used: HashSet<i64> = self.candidates.clone();
        for (added, _) in &ungrouped {
            used.remove(added);
        }
        let leftovers = Seeds {
            matches: &ungrouped,
            candidates: self.candidates,
            people: self.people,
        };
        groups.extend(leftovers.group(max_distance, true, &mut used));
    }
}

fn within(
    file_id: i64,
    neighbors: &Neighbors,
    max_distance: f64,
) -> impl Iterator<Item = (i64, f64)> + '_ {
    neighbors
        .iter()
        .copied()
        .filter(move |&(other, _)| other != file_id)
        .take_while(move |&(_, distance)| distance <= max_distance)
}

#[cfg(test)]
mod tests {
    use std::collections::{HashMap, HashSet};

    use ente_core::crypto::{Header, Key};

    use super::{
        Candidate, Extended, Group, Neighbors, People, Seeds, Tier, candidate, clustered_people,
        extend_library_groups, group, groups, library_groups,
    };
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
            thumbnail_header: None,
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

    fn seeds<'a>(
        matches: &'a [(i64, Neighbors)],
        candidates: &'a HashSet<i64>,
        people: &'a People,
    ) -> Seeds<'a> {
        Seeds {
            matches,
            candidates,
            people,
        }
    }

    #[test]
    fn added_photos_join_a_similar_group_with_the_same_people() {
        let matches = matches(&[(5, &[(5, 0.0), (1, 0.02)]), (6, &[(5, 0.015)])]);
        let candidates = candidates(&[1, 2, 5, 6]);
        let people = People::new();
        let mut groups = vec![found(&[2, 1], 0.01)];

        seeds(&matches, &candidates, &people).join(&mut groups, 0.04);

        assert_eq!(groups, [found(&[2, 1, 5, 6], 0.02)]);
    }

    #[test]
    fn added_photos_skip_close_copies_and_other_people() {
        let matches = matches(&[
            (5, &[(1, 0.01), (3, 0.015), (6, 0.03)]),
            (6, &[(5, 0.03)]),
            (8, &[(5, 0.01)]),
        ]);
        let candidates = candidates(&[1, 2, 3, 4, 5, 6]);
        let people = people(&[(3, &["ada"]), (4, &["ada"])]);
        let mut groups = vec![found(&[2, 1], 0.0005), found(&[4, 3], 0.01)];

        seeds(&matches, &candidates, &people).join(&mut groups, 0.04);

        assert_eq!(
            groups,
            [
                found(&[2, 1], 0.0005),
                found(&[4, 3], 0.01),
                found(&[6, 5], 0.03)
            ]
        );
    }

    #[test]
    fn added_photos_group_only_among_themselves() {
        let matches = matches(&[(5, &[(3, 0.01), (6, 0.02)]), (6, &[(5, 0.02)])]);
        let candidates = candidates(&[3, 5, 6]);
        let people = People::new();
        let mut groups = Vec::new();

        seeds(&matches, &candidates, &people).join(&mut groups, 0.04);

        assert_eq!(groups, [found(&[6, 5], 0.02)]);
    }

    #[test]
    fn close_copies_and_ungrouped_lookalikes_need_regrouping() {
        let candidates = candidates(&[1, 2, 5, 7, 8]);
        let people = people(&[(5, &["ada"]), (7, &["ada"])]);
        let groups = [found(&[2, 1], 0.01)];
        let checked = HashSet::from([1, 2, 7]);
        let cases: [(&[(i64, f64)], bool); 6] = [
            (&[(5, 0.0), (1, 0.0008)], true),
            (&[(7, 0.02)], true),
            (&[(1, 0.02)], false),
            (&[(8, 0.02)], false),
            (&[(9, 0.0001), (7, 0.05)], false),
            (&[(2, 0.03), (7, 0.041)], false),
        ];

        for (neighbors, expected) in cases {
            let matches = matches(&[(5, neighbors)]);

            assert_eq!(
                seeds(&matches, &candidates, &people).need_regrouping(&groups, &checked, 0.04),
                expected,
                "{neighbors:?}"
            );
        }
    }

    #[test]
    fn lookalikes_with_other_people_do_not_need_regrouping() {
        let matches = matches(&[(5, &[(7, 0.02)])]);
        let candidates = candidates(&[5, 7]);
        let people = people(&[(7, &["ada"])]);

        assert!(!seeds(&matches, &candidates, &people).need_regrouping(
            &[],
            &HashSet::from([7]),
            0.04
        ));
    }

    fn cluster(store: &MlStore, person_id: &str, cluster_id: &str, face_ids: &[&str]) {
        let faces: HashMap<String, String> = face_ids
            .iter()
            .map(|face_id| ((*face_id).to_owned(), cluster_id.to_owned()))
            .collect();
        store.db().update_face_id_to_cluster_id(&faces).unwrap();
        store
            .db()
            .assign_cluster_to_person(person_id, cluster_id)
            .unwrap();
    }

    #[test]
    fn people_come_from_the_person_clusters() {
        let directory = tempfile::tempdir().unwrap();
        let store = MlStore::open(directory.path().join("ente.ml.db")).unwrap();
        cluster(&store, "ada", "c1", &["1_0", "2_0"]);
        cluster(&store, "alan", "c2", &["2_1"]);
        let unnamed: HashMap<String, String> = HashMap::from([("3_0".to_owned(), "c3".to_owned())]);
        store.db().update_face_id_to_cluster_id(&unnamed).unwrap();

        assert_eq!(
            clustered_people(store.db()).unwrap(),
            people(&[(1, &["ada"]), (2, &["ada", "alan"])])
        );
    }

    fn similar_shots(store: &MlStore) {
        store
            .db()
            .insert_clip_rows(&[
                clip(1, tilted(0, 1, 0.0)),
                clip(2, tilted(0, 2, 0.01)),
                clip(3, tilted(0, 3, 0.012)),
            ])
            .unwrap();
    }

    #[test]
    fn library_groups_keep_the_people_in_the_store_apart() {
        let directory = tempfile::tempdir().unwrap();
        let store = MlStore::open(directory.path().join("ente.ml.db")).unwrap();
        similar_shots(&store);
        cluster(&store, "ada", "c1", &["1_0", "2_0"]);

        for exact in [true, false] {
            let groups = library_groups(&store, &newest_first(&[1, 2, 3]), 0.04, exact).unwrap();

            assert_eq!(groups.len(), 1, "exact {exact}: {groups:?}");
            assert_eq!(groups[0].file_ids, [2, 1], "exact {exact}");
        }
    }

    #[test]
    fn library_neighbours_include_photos_that_are_not_candidates() {
        let directory = tempfile::tempdir().unwrap();
        let store = MlStore::open(directory.path().join("ente.ml.db")).unwrap();
        let mut rows: Vec<ClipEmbedding> = (100..200).map(|id| clip(id, angled(0.0))).collect();
        rows.extend([clip(1, angled(0.05)), clip(2, angled(-0.05))]);
        store.db().insert_clip_rows(&rows).unwrap();

        for exact in [true, false] {
            let groups = library_groups(&store, &newest_first(&[1, 2]), 0.04, exact).unwrap();

            assert!(groups.is_empty(), "exact {exact}: {groups:?}");
        }
    }

    #[test]
    fn extending_adds_a_new_photo_to_its_group() {
        let directory = tempfile::tempdir().unwrap();
        let store = MlStore::open(directory.path().join("ente.ml.db")).unwrap();
        similar_shots(&store);
        let cached = vec![found(&[2, 1], 0.01)];

        for exact in [true, false] {
            let Extended { groups, regrouped } = extend_library_groups(
                &store,
                &newest_first(&[3, 2, 1]),
                cached.clone(),
                &HashSet::from([1, 2]),
                0.04,
                exact,
            )
            .unwrap();

            assert!(!regrouped, "exact {exact}");
            assert_eq!(groups.len(), 1, "exact {exact}: {groups:?}");
            assert_eq!(groups[0].file_ids, [2, 1, 3], "exact {exact}");
            assert_eq!(groups[0].tier(), Tier::Similar, "exact {exact}");
        }
    }

    #[test]
    fn extending_regroups_everything_for_a_close_copy() {
        let directory = tempfile::tempdir().unwrap();
        let store = MlStore::open(directory.path().join("ente.ml.db")).unwrap();
        similar_shots(&store);
        store
            .db()
            .insert_clip_rows(&[
                clip(4, tilted(10, 11, 0.0)),
                clip(5, tilted(10, 11, 0.0003)),
            ])
            .unwrap();

        for exact in [true, false] {
            let Extended { groups, regrouped } = extend_library_groups(
                &store,
                &newest_first(&[5, 4, 3, 2, 1]),
                vec![found(&[2, 1], 0.01)],
                &HashSet::from([1, 2, 3, 4]),
                0.04,
                exact,
            )
            .unwrap();

            assert!(regrouped, "exact {exact}");
            assert_eq!(groups.len(), 2, "exact {exact}: {groups:?}");
            assert_eq!(groups[0].file_ids, [4, 5], "exact {exact}");
            assert_eq!(groups[0].tier(), Tier::Close, "exact {exact}");
            assert_eq!(groups[1].file_ids, [1, 2, 3], "exact {exact}");
        }
    }

    #[test]
    fn extending_without_new_photos_keeps_the_groups() {
        let directory = tempfile::tempdir().unwrap();
        let store = MlStore::open(directory.path().join("ente.ml.db")).unwrap();
        similar_shots(&store);
        let cached = vec![found(&[2, 1], 0.01)];

        let extended = extend_library_groups(
            &store,
            &newest_first(&[3, 2, 1]),
            cached.clone(),
            &HashSet::from([1, 2, 3]),
            0.04,
            false,
        )
        .unwrap();

        assert_eq!(
            extended,
            Extended {
                groups: cached,
                regrouped: false
            }
        );
    }
}
