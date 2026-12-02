const UNITS: [(&str, i64); 4] = [
    ("KB", 1024),
    ("MB", 1024_i64.pow(2)),
    ("GB", 1024_i64.pow(3)),
    ("TB", 1024_i64.pow(4)),
];

pub fn parse_storage(input: &str) -> Result<i64, String> {
    parse_size(input).map(|bytes| bytes as i64)
}

pub fn parse_size(input: &str) -> Result<f64, String> {
    let input = input.to_ascii_uppercase();
    let (number, multiplier) = UNITS
        .iter()
        .find_map(|&(unit, multiplier)| input.strip_suffix(unit).map(|number| (number, multiplier)))
        .ok_or("use a size such as 500MB or 1.5GB (KB/MB/GB/TB use powers of 1024)")?;
    let value = number.parse::<f64>().map_err(|_| "invalid size")?;
    let bytes = value * multiplier as f64;
    if !number.chars().all(|c| c.is_ascii_digit() || c == '.')
        || !bytes.is_finite()
        || bytes < 1.0
        || bytes >= i64::MAX as f64
    {
        return Err("size must be positive and fit in a signed 64-bit byte count".into());
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::{parse_size, parse_storage};

    #[test]
    fn sizes_use_kb_to_tb() {
        for (input, bytes) in [
            ("3KB", 3072.0),
            ("1.5kb", 1536.0),
            ("1.1KB", 1126.4),
            ("5MB", 5242880.0),
            ("1.5gB", 1610612736.0),
            ("2Tb", 2199023255552.0),
        ] {
            assert_eq!(parse_size(input).unwrap(), bytes);
        }
        for input in [
            "0GB",
            "-1GB",
            "1e2GB",
            "1GiB",
            "NaNGB",
            "999999999999TB",
            "100B",
            "0.0005KB",
        ] {
            assert!(parse_size(input).is_err(), "{input}");
        }
        assert_eq!(parse_storage("1.1KB").unwrap(), 1126);
    }
}
