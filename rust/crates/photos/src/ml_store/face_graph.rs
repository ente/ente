use std::cell::RefCell;
use std::collections::HashMap;

use super::{Error, FillState, Index, MlStore, Result};
use crate::face_clustering::graph::Neighbours;

pub const NO_NEIGHBOUR: i32 = -1;
pub(super) const FACE_GRAPH_WIDTH: usize = 30;

#[derive(Clone, Debug, PartialEq)]
pub struct FaceGraph {
    pub epoch: u64,
    pub face_ids: Vec<String>,
    pub width: usize,
    pub neighbours: Vec<i32>,
    pub distances: Vec<f32>,
}

impl FaceGraph {
    pub fn neighbours_of(&self, position: usize) -> impl Iterator<Item = (usize, f32)> + '_ {
        let row = position * self.width..(position + 1) * self.width;
        self.neighbours[row.clone()]
            .iter()
            .zip(&self.distances[row])
            .map_while(|(&neighbour, &distance)| {
                usize::try_from(neighbour)
                    .ok()
                    .map(|neighbour| (neighbour, distance))
            })
    }
}

impl Neighbours for FaceGraph {
    fn similar_to(&self, face: usize) -> impl Iterator<Item = (usize, f32)> {
        self.neighbours_of(face)
            .map(|(neighbour, distance)| (neighbour, 1.0 - distance))
    }
}

impl MlStore {
    pub fn face_graph(&self, face_ids: Vec<String>, width: usize) -> Result<FaceGraph> {
        if self.fill_state(Index::Face)? != FillState::Filled {
            return Err(Error::NotFilled(Index::Face));
        }
        let epoch = self.current_cluster_mutation_epoch();
        let positions = positions_of(&face_ids)?;
        let rows = RefCell::new((
            vec![NO_NEIGHBOUR; face_ids.len() * width],
            vec![f32::INFINITY; face_ids.len() * width],
        ));
        self.read_index(Index::Face, |vecdb| {
            let mut rows = rows.borrow_mut();
            let (neighbours, distances) = &mut *rows;
            vecdb.for_each_stored_search(&face_ids, width, None, false, true, |key, matches| {
                let start = positions[key] as usize * width;
                for (slot, matched) in matches.iter().enumerate() {
                    neighbours[start + slot] = positions[matched.key.as_str()];
                    distances[start + slot] = matched.distance;
                }
            })
        })?;
        let (neighbours, distances) = rows.into_inner();
        Ok(FaceGraph {
            epoch,
            face_ids,
            width,
            neighbours,
            distances,
        })
    }
}

impl MlStore {
    pub(super) fn face_neighbours_among(
        &self,
        face_ids: &[String],
        candidates: &[String],
        width: usize,
    ) -> Result<HashMap<String, Vec<(String, f32)>>> {
        if self.fill_state(Index::Face)? != FillState::Filled {
            return Err(Error::NotFilled(Index::Face));
        }
        let found = RefCell::new(HashMap::with_capacity(face_ids.len()));
        self.read_index(Index::Face, |vecdb| {
            vecdb.for_each_stored_search_among(
                face_ids,
                candidates,
                width,
                false,
                |key, matches| {
                    let similar = matches
                        .into_iter()
                        .map(|matched| (matched.key, 1.0 - matched.distance))
                        .collect();
                    found.borrow_mut().insert(key.to_owned(), similar);
                },
            )
        })?;
        Ok(found.into_inner())
    }
}

fn positions_of(face_ids: &[String]) -> Result<HashMap<&str, i32>> {
    face_ids
        .iter()
        .enumerate()
        .map(|(position, face_id)| {
            i32::try_from(position)
                .map(|position| (face_id.as_str(), position))
                .map_err(|_| {
                    Error::InvalidArgument(format!(
                        "{} faces exceed the face graph limit",
                        face_ids.len()
                    ))
                })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use tempfile::TempDir;

    use super::{FaceGraph, NO_NEIGHBOUR};
    use crate::face_clustering::graph::Neighbours;
    use crate::ml_db::FaceRow;
    use crate::ml_store::tests::{face, open};
    use crate::ml_store::{Error, Index, MlStore};

    fn filled(faces: &[FaceRow]) -> (TempDir, MlStore) {
        let (directory, store) = open();
        store.db().bulk_insert_faces(faces).unwrap();
        store.fill_face_index(false).unwrap();
        (directory, store)
    }

    fn faces(angles: &[(i64, f64)]) -> Vec<FaceRow> {
        angles
            .iter()
            .map(|&(file_id, degrees)| face(file_id, degrees))
            .collect()
    }

    fn face_ids(file_ids: &[i64]) -> Vec<String> {
        file_ids
            .iter()
            .map(|file_id| format!("{file_id}_0"))
            .collect()
    }

    fn neighbour_ids(graph: &FaceGraph, face_id: &str) -> Vec<String> {
        let position = graph.face_ids.iter().position(|id| id == face_id).unwrap();
        graph
            .neighbours_of(position)
            .map(|(neighbour, _)| graph.face_ids[neighbour].clone())
            .collect()
    }

    #[test]
    fn links_each_face_to_its_nearest_faces_in_distance_order() {
        let (_directory, store) = filled(&faces(&[(1, 0.0), (2, 10.0), (3, 30.0), (4, 90.0)]));

        let graph = store.face_graph(face_ids(&[1, 2, 3, 4]), 2).unwrap();

        assert_eq!(graph.face_ids, ["1_0", "2_0", "3_0", "4_0"]);
        assert_eq!(graph.width, 2);
        assert_eq!(neighbour_ids(&graph, "1_0"), ["2_0", "3_0"]);
        assert_eq!(neighbour_ids(&graph, "2_0"), ["1_0", "3_0"]);
        assert_eq!(neighbour_ids(&graph, "4_0"), ["3_0", "2_0"]);
        let distances: Vec<f32> = graph
            .neighbours_of(0)
            .map(|(_, distance)| distance)
            .collect();
        for (distance, degrees) in distances.iter().zip([10.0_f32, 30.0]) {
            let expected = 1.0 - degrees.to_radians().cos();
            assert!(
                (distance - expected).abs() < 0.01,
                "{distance} != {expected}"
            );
        }
    }

    #[test]
    fn reports_neighbours_as_cosine_similarities() {
        let (_directory, store) = filled(&faces(&[(1, 0.0), (2, 60.0)]));

        let graph = store.face_graph(face_ids(&[1, 2]), 1).unwrap();

        let similar: Vec<(usize, f32)> = graph.similar_to(0).collect();
        assert_eq!(similar.len(), 1);
        assert_eq!(similar[0].0, 1);
        assert!((similar[0].1 - 0.5).abs() < 0.01, "{}", similar[0].1);
    }

    #[test]
    fn pads_rows_beyond_the_available_faces() {
        let (_directory, store) = filled(&faces(&[(1, 0.0), (2, 10.0), (3, 30.0)]));

        let graph = store.face_graph(face_ids(&[1, 2, 3]), 4).unwrap();

        assert_eq!(graph.neighbours.len(), 12);
        for position in 0..3 {
            assert_eq!(graph.neighbours_of(position).count(), 2);
            let row = position * 4..(position + 1) * 4;
            assert_eq!(graph.neighbours[row.clone()][2..], [NO_NEIGHBOUR; 2]);
            assert!(
                graph.distances[row][2..]
                    .iter()
                    .all(|distance| distance.is_infinite())
            );
        }
    }

    #[test]
    fn searches_only_the_given_faces_in_the_given_order() {
        let (_directory, store) = filled(&faces(&[
            (1, 0.0),
            (2, 1.0),
            (3, 20.0),
            (4, 50.0),
            (5, 2.0),
        ]));

        let graph = store.face_graph(face_ids(&[4, 1, 3]), 1).unwrap();

        assert_eq!(graph.face_ids, ["4_0", "1_0", "3_0"]);
        assert_eq!(neighbour_ids(&graph, "1_0"), ["3_0"]);
        assert_eq!(neighbour_ids(&graph, "3_0"), ["1_0"]);
        assert_eq!(neighbour_ids(&graph, "4_0"), ["3_0"]);
    }

    #[test]
    fn records_the_cluster_mutation_epoch_it_was_built_from() {
        let (_directory, store) = filled(&faces(&[(1, 0.0), (2, 10.0)]));

        let graph = store.face_graph(face_ids(&[1, 2]), 1).unwrap();

        assert_eq!(graph.epoch, store.current_cluster_mutation_epoch());
        store.bulk_insert_faces(&faces(&[(3, 20.0)])).unwrap();
        assert_ne!(graph.epoch, store.current_cluster_mutation_epoch());
        store.delete_face_index_for_files(&[3]).unwrap();
        assert_ne!(graph.epoch, store.current_cluster_mutation_epoch());
    }

    #[test]
    fn requires_a_filled_face_index() {
        let (_directory, store) = open();
        store.db().bulk_insert_faces(&faces(&[(1, 0.0)])).unwrap();

        assert!(matches!(
            store.face_graph(face_ids(&[1]), 30),
            Err(Error::NotFilled(Index::Face))
        ));
    }
}
