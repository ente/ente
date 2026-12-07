const PHOTO_LIMIT: usize = 10;

pub fn select_memory_video_end_card_photos(photo_slots: &[bool]) -> Option<Vec<u32>> {
    let (&last_is_photo, earlier_slots) = photo_slots.split_last()?;
    if !last_is_photo {
        return None;
    }
    let hero = u32::try_from(earlier_slots.len()).ok()?;
    let earlier_photos = earlier_slots
        .iter()
        .enumerate()
        .filter_map(|(index, &is_photo)| is_photo.then_some(index as u32));
    let available = earlier_photos.clone().count();
    let samples = available.min(PHOTO_LIMIT - 1);
    let mut photo_indices = Vec::with_capacity(samples + 1);
    photo_indices.push(hero);
    let mut consumed = 0;
    let mut earlier_photos = earlier_photos;
    for sample in 0..samples {
        let rank = (sample as u64 * (available - 1) as u64 / (samples - 1).max(1) as u64) as usize;
        photo_indices.push(earlier_photos.nth(rank - consumed)?);
        consumed = rank + 1;
    }
    Some(photo_indices)
}

#[cfg(test)]
mod tests {
    use super::select_memory_video_end_card_photos;

    #[test]
    fn picks_the_last_photo_then_nine_evenly_spaced_earlier_photos() {
        let mut slots = Vec::new();
        for _ in 0..19 {
            slots.extend([true, false]);
        }
        slots.push(true);
        let indices = select_memory_video_end_card_photos(&slots).expect("photo-ending memory");
        assert_eq!(indices, [38, 0, 4, 8, 12, 18, 22, 26, 30, 36]);
        slots.push(false);
        assert!(select_memory_video_end_card_photos(&slots).is_none());
        assert!(select_memory_video_end_card_photos(&[]).is_none());
    }

    #[test]
    fn picks_the_last_photo_first_for_small_memories() {
        assert_eq!(select_memory_video_end_card_photos(&[true]), Some(vec![0]));
        assert_eq!(
            select_memory_video_end_card_photos(&[true, false, true, true]),
            Some(vec![3, 0, 2]),
        );
    }
}
