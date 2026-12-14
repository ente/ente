const HOLD_MS: u32 = 2_000;
const FADE_MS: u32 = 600;
const DAY_MICROS: i64 = 86_400_000_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MemoryVideoOpeningPlan {
    pub hold_ms: u32,
    pub fade_ms: u32,
    pub capture_day_micros: Option<i64>,
}

pub fn plan_memory_video_opening(
    first_photo_duration_ms: Option<u32>,
    local_time: i64,
) -> Option<MemoryVideoOpeningPlan> {
    if first_photo_duration_ms? <= HOLD_MS + FADE_MS {
        return None;
    }

    Some(MemoryVideoOpeningPlan {
        hold_ms: HOLD_MS,
        fade_ms: FADE_MS,
        capture_day_micros: local_time.checked_sub(local_time.rem_euclid(DAY_MICROS)),
    })
}

#[cfg(test)]
mod tests {
    use super::{DAY_MICROS, MemoryVideoOpeningPlan, plan_memory_video_opening};

    #[test]
    fn opening_leaves_time_for_the_photo_after_the_fade() {
        for duration in [None, Some(2_599), Some(2_600)] {
            assert_eq!(plan_memory_video_opening(duration, 0), None);
        }
        assert_eq!(
            plan_memory_video_opening(Some(2_601), 0),
            Some(MemoryVideoOpeningPlan {
                hold_ms: 2_000,
                fade_ms: 600,
                capture_day_micros: Some(0),
            })
        );
    }

    #[test]
    fn opening_shows_the_local_day_of_the_photo() {
        const JULY_4: i64 = 1_783_123_200_000_000;
        for (local_time, expected) in [
            (JULY_4 + 15 * 60_000_000, Some(JULY_4)),
            (JULY_4 - 1, Some(JULY_4 - DAY_MICROS)),
            (0, Some(0)),
            (-1, Some(-DAY_MICROS)),
            (i64::MIN, None),
        ] {
            let plan = plan_memory_video_opening(Some(5_000), local_time)
                .expect("five-second photo has an opening");
            assert_eq!(plan.capture_day_micros, expected, "{local_time:?}");
        }
    }
}
