use std::ops::{Range, RangeInclusive};

use ente_exif::DateTime;

const DAY_MICROS: i64 = 86_400_000_000;

#[derive(Debug, Clone, Copy)]
pub struct CalendarDate {
    pub year: Option<u16>,
    pub month: Option<u8>,
    pub day: Option<u8>,
}

impl CalendarDate {
    pub fn is_valid(self) -> bool {
        const LEAP_YEAR: u16 = 2000;
        self.start_in(self.year.unwrap_or(LEAP_YEAR)).is_some()
    }

    #[cfg(not(target_arch = "wasm32"))]
    pub fn matches(self, local_time: i64) -> bool {
        if self.year.is_none() && self.month.is_none() && self.day.is_none() {
            return true;
        }
        let date = crate::memories::LocalDate::of_local_time(local_time);
        self.year.is_none_or(|year| i32::from(year) == date.year)
            && self
                .month
                .is_none_or(|month| i32::from(month) == date.month)
            && self.day.is_none_or(|day| i32::from(day) == date.day)
    }

    pub fn ranges(self, library_years: RangeInclusive<u16>) -> Vec<Range<i64>> {
        let years = match (self.year, self.month, self.day) {
            (Some(year), _, _) => year..=year,
            (None, None, None) => return Vec::new(),
            _ => library_years,
        };
        if self.month.is_none() && self.day.is_some() {
            let mut ranges = Vec::new();
            for year in years {
                for month in 1..=12 {
                    let date = Self {
                        month: Some(month),
                        ..self
                    };
                    ranges.extend(date.range_in(year));
                }
            }
            return ranges;
        }
        years.filter_map(|year| self.range_in(year)).collect()
    }

    fn start_in(self, year: u16) -> Option<i64> {
        midnight(year, self.month.unwrap_or(1), self.day.unwrap_or(1))
    }

    fn range_in(self, year: u16) -> Option<Range<i64>> {
        let start = self.start_in(year)?;
        let end = match (self.month, self.day) {
            (_, Some(_)) => start + DAY_MICROS,
            (None | Some(12), None) => midnight(year, 12, 31)? + DAY_MICROS,
            (Some(month), None) => midnight(year, month + 1, 1)?,
        };
        Some(start..end)
    }
}

fn midnight(year: u16, month: u8, day: u8) -> Option<i64> {
    DateTime {
        year,
        month,
        day,
        hour: 0,
        minute: 0,
        second: 0,
        nanosecond: 0,
        offset_minutes: Some(0),
    }
    .unix_micros()
}

#[cfg(test)]
mod tests {
    use super::{CalendarDate, DAY_MICROS};

    #[test]
    fn leap_days_include_the_oldest_and_newest_years() {
        let leap_day = CalendarDate {
            year: None,
            month: Some(2),
            day: Some(29),
        };
        assert_eq!(
            leap_day.ranges(1968..=1972),
            [
                -672 * DAY_MICROS..-671 * DAY_MICROS,
                789 * DAY_MICROS..790 * DAY_MICROS,
            ]
        );
    }

    #[test]
    fn year_month_and_day_searches_include_the_last_day_of_1969() {
        let mut date = CalendarDate {
            year: Some(1969),
            month: None,
            day: None,
        };
        assert_eq!(
            date.ranges(1969..=2024).first(),
            Some(&(-365 * DAY_MICROS..0))
        );
        date.month = Some(12);
        assert_eq!(
            date.ranges(1969..=2024).first(),
            Some(&(-31 * DAY_MICROS..0))
        );
        date.day = Some(31);
        assert_eq!(date.ranges(1969..=2024).first(), Some(&(-DAY_MICROS..0)));
    }

    #[cfg(not(target_arch = "wasm32"))]
    #[test]
    fn recurring_leap_days_match_before_1970_and_after_2100() {
        let date = CalendarDate {
            year: None,
            month: Some(2),
            day: Some(29),
        };
        assert!(date.is_valid());
        for year in [1968, 2400] {
            let start = super::midnight(year, 2, 29).unwrap();
            assert!(!date.matches(start - 1));
            assert!(date.matches(start));
            assert!(date.matches(start + DAY_MICROS - 1));
            assert!(!date.matches(start + DAY_MICROS));
        }
    }

    #[cfg(not(target_arch = "wasm32"))]
    #[test]
    fn file_matches_agree_with_calendar_ranges() {
        let first = super::midnight(1968, 1, 1).unwrap() / DAY_MICROS;
        let last = super::midnight(1972, 12, 31).unwrap() / DAY_MICROS;
        for (year, month, day) in [
            (Some(1969), None, None),
            (None, Some(12), None),
            (None, None, Some(29)),
            (Some(1969), Some(12), None),
            (Some(1969), None, Some(31)),
            (None, Some(2), Some(29)),
            (Some(1969), Some(12), Some(31)),
        ] {
            let date = CalendarDate { year, month, day };
            let ranges = date.ranges(1968..=1972);
            for day in first..=last {
                let start = day * DAY_MICROS;
                for time in [start, start + DAY_MICROS - 1] {
                    assert_eq!(
                        date.matches(time),
                        ranges.iter().any(|range| range.contains(&time)),
                        "{date:?} at {time}"
                    );
                }
            }
        }
    }
}
