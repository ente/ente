use ente_photos::calendar::CalendarDate;

#[flutter_rust_bridge::frb(sync)]
pub fn calendar_ranges(
    oldest_year: u16,
    newest_year: u16,
    year: Option<u16>,
    month: Option<u8>,
    day: Option<u8>,
) -> Vec<(i64, i64)> {
    CalendarDate { year, month, day }
        .ranges(oldest_year..=newest_year)
        .into_iter()
        .map(|range| (range.start, range.end))
        .collect()
}
