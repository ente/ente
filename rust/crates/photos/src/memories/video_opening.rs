use crate::metadata::CaptureTime;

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
    date_time: Option<&str>,
    creation_time: Option<i64>,
    utc_offset_seconds: Option<i32>,
) -> Option<MemoryVideoOpeningPlan> {
    if first_photo_duration_ms? <= HOLD_MS + FADE_MS {
        return None;
    }

    let capture_time = CaptureTime::of(creation_time.unwrap_or_default(), date_time);
    let local_time = match (capture_time, utc_offset_seconds) {
        (CaptureTime::Instant(0), _) | (CaptureTime::Instant(_), None) => None,
        (capture_time, offset) => capture_time.local_micros(offset.unwrap_or_default()),
    };
    Some(MemoryVideoOpeningPlan {
        hold_ms: HOLD_MS,
        fade_ms: FADE_MS,
        capture_day_micros: local_time
            .and_then(|timestamp| timestamp.checked_sub(timestamp.rem_euclid(DAY_MICROS))),
    })
}

#[cfg(test)]
mod tests {
    use super::{DAY_MICROS, MemoryVideoOpeningPlan, plan_memory_video_opening};

    #[test]
    fn opening_leaves_time_for_the_photo_after_the_fade() {
        for duration in [None, Some(2_599), Some(2_600)] {
            assert_eq!(plan_memory_video_opening(duration, None, None, None), None);
        }
        assert_eq!(
            plan_memory_video_opening(Some(2_601), None, None, None),
            Some(MemoryVideoOpeningPlan {
                hold_ms: 2_000,
                fade_ms: 600,
                capture_day_micros: None,
            })
        );
    }

    #[test]
    fn opening_preserves_the_saved_calendar_day_before_using_the_creation_time() {
        const JULY_4: i64 = 1_783_123_200_000_000;
        let creation_time = Some(JULY_4 + 3_600_000_000);
        let offset = Some(-7 * 3_600);
        for (saved_date, expected) in [
            (Some("2026-07-04T00:15:00"), JULY_4),
            (Some("2026-07-04T00:15:00.012+09:00"), JULY_4),
            (Some("2026-07-04"), JULY_4 - DAY_MICROS),
            (Some("2026-02-30T00:15:00"), JULY_4 - DAY_MICROS),
            (None, JULY_4 - DAY_MICROS),
        ] {
            let plan = plan_memory_video_opening(Some(5_000), saved_date, creation_time, offset)
                .expect("five-second photo has an opening");
            assert_eq!(plan.capture_day_micros, Some(expected), "{saved_date:?}");
        }
    }

    #[test]
    fn opening_handles_missing_dates_and_epoch_boundaries() {
        for (saved_date, creation_time, offset, expected) in [
            (Some("1970-01-01T00:00:00"), None, None, Some(0)),
            (None, Some(1), Some(-1), Some(-DAY_MICROS)),
            (None, Some(0), Some(0), None),
            (None, Some(1), None, None),
            (None, Some(i64::MIN), Some(0), None),
            (None, Some(i64::MAX), Some(1), None),
        ] {
            let plan = plan_memory_video_opening(Some(5_000), saved_date, creation_time, offset)
                .expect("five-second photo has an opening");
            assert_eq!(
                plan.capture_day_micros, expected,
                "{saved_date:?}, {creation_time:?}, {offset:?}"
            );
        }
    }
}
