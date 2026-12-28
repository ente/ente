use crate::MAX_SPACE_POST_UPLOAD_BYTES;

pub const MAX_POST_PHOTOS: usize = 10;
// The web's limit. It counts 42 bytes for encryption, which adds 41.
pub const MAX_VIDEO_BYTES: usize = MAX_SPACE_POST_UPLOAD_BYTES - 42;
pub const MAX_VIDEO_DURATION_MS: u32 = 20_000;
pub const MIN_CLIP_DURATION_MS: u32 = 1_000;
const MIN_USERNAME_LEN: usize = 4;
const MAX_USERNAME_LEN: usize = 30;
const MAX_CLIP_LONG_SIDE: u32 = 1920;
const MAX_CLIP_SHORT_SIDE: u32 = 1080;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UsernameProblem {
    Short,
    Long,
    Characters,
    Reserved,
}

fn is_username_char(ch: char) -> bool {
    ch.is_ascii_lowercase() || ch.is_ascii_digit() || ch == '.' || ch == '_'
}

pub fn validate_username(username: &str) -> Option<UsernameProblem> {
    let len = username.chars().count();
    if len < MIN_USERNAME_LEN {
        return Some(UsernameProblem::Short);
    }
    if len > MAX_USERNAME_LEN {
        return Some(UsernameProblem::Long);
    }
    let mut chars = username.chars();
    if !chars
        .next()
        .is_some_and(|ch| ch.is_ascii_lowercase() || ch.is_ascii_digit())
        || !chars.all(is_username_char)
    {
        return Some(UsernameProblem::Characters);
    }
    if username.starts_with("ente") {
        return Some(UsernameProblem::Reserved);
    }
    None
}

pub fn sanitize_username(typed: &str) -> String {
    typed
        .chars()
        .flat_map(char::to_lowercase)
        .filter(|&ch| is_username_char(ch))
        .take(MAX_USERNAME_LEN)
        .collect()
}

// Fits inside 1920x1080 in either orientation, never scales up, and rounds down to even H.264 sizes.
pub fn clip_dimensions(width: u32, height: u32) -> (u32, u32) {
    let long = f64::from(width.max(height));
    let short = f64::from(width.min(height));
    let scale = 1.0_f64
        .min(f64::from(MAX_CLIP_LONG_SIDE) / long)
        .min(f64::from(MAX_CLIP_SHORT_SIDE) / short);
    // A side that should come out whole can land just under it, such as 1919.9999.
    let even = |side: u32| -> u32 { (((f64::from(side) * scale + 0.001) as u32) / 2 * 2).max(2) };
    (even(width), even(height))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn username_validation_checks_shape_and_reserved_prefix() {
        assert_eq!(validate_username(""), Some(UsernameProblem::Short));
        assert_eq!(validate_username("abc"), Some(UsernameProblem::Short));
        assert_eq!(
            validate_username(&"a".repeat(31)),
            Some(UsernameProblem::Long)
        );
        assert_eq!(validate_username("Noor"), Some(UsernameProblem::Characters));
        assert_eq!(
            validate_username(".noor"),
            Some(UsernameProblem::Characters)
        );
        assert_eq!(
            validate_username("_noor"),
            Some(UsernameProblem::Characters)
        );
        assert_eq!(
            validate_username("noor-1"),
            Some(UsernameProblem::Characters)
        );
        assert_eq!(validate_username("noör"), Some(UsernameProblem::Characters));
        assert_eq!(validate_username("ente"), Some(UsernameProblem::Reserved));
        assert_eq!(
            validate_username("entefan"),
            Some(UsernameProblem::Reserved)
        );
        assert_eq!(validate_username("noor"), None);
        assert_eq!(validate_username("noor_9.k"), None);
        assert_eq!(validate_username(&"a".repeat(30)), None);
        assert_eq!(sanitize_username("@Noor_9.K! "), "noor_9.k");
        assert_eq!(sanitize_username(&"A".repeat(40)), "a".repeat(30));
    }

    #[test]
    fn clip_dimensions_fit_stay_even_and_never_grow() {
        for (width, height, expected) in [
            (3840, 2160, (1920, 1080)),
            (2160, 3840, (1080, 1920)),
            (4032, 3024, (1440, 1080)),
            (1170, 2532, (886, 1920)),
            (3000, 3000, (1080, 1080)),
            (3840, 1600, (1920, 800)),
            (2300, 1080, (1920, 900)),
            (1280, 720, (1280, 720)),
            (853, 479, (852, 478)),
            (639, 359, (638, 358)),
        ] {
            assert_eq!(clip_dimensions(width, height), expected, "{width}x{height}");
        }
    }
}
