use std::collections::HashSet;

pub fn select_memory_collage_photos(items: &[(u32, f64)]) -> Vec<u32> {
    let Some((&(last_id, _), earlier)) = items.split_last() else {
        return Vec::new();
    };
    let mut seen = HashSet::from([last_id]);
    let candidates: Vec<_> = earlier
        .iter()
        .enumerate()
        .filter_map(|(index, &(id, _))| seen.insert(id).then_some(index as u32))
        .collect();
    let count = candidates.len().min(4);
    let mut selected = vec![earlier.len() as u32];
    for i in 0..count {
        selected.push(candidates[(2 * i + 1) * candidates.len() / (2 * count)]);
    }
    if count == 4 {
        selected[1..].sort_by(|&a, &b| items[a as usize].1.total_cmp(&items[b as usize].1));
    }
    selected
}

#[cfg(test)]
mod tests {
    use super::select_memory_collage_photos;

    #[test]
    fn keeps_the_last_item_and_the_first_of_each_other_file_in_order() {
        let items = [(1, 1.0), (2, 1.5), (2, 1.0), (3, 0.5), (1, 1.0)];
        assert_eq!(select_memory_collage_photos(&items), [4, 1, 3]);
        assert_eq!(select_memory_collage_photos(&items[..1]), [0]);
        assert!(select_memory_collage_photos(&[]).is_empty());
    }

    #[test]
    fn samples_midpoints_and_preserves_ties_when_ordering_four_tiles() {
        let items = [
            (0, 0.75),
            (1, 1.0),
            (2, 0.5),
            (3, 0.5),
            (4, 1.0),
            (5, 1.4),
            (6, 1.0),
        ];
        assert_eq!(select_memory_collage_photos(&items), [6, 2, 3, 0, 5]);
    }
}
