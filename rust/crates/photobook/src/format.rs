pub const SIZE_MM: f64 = 210.0;
pub const SAFE_MARGIN: f64 = 10.0 / SIZE_MM * 100.0;
pub const COVER_INSET: f64 = 29.4 / SIZE_MM * 100.0;
pub const MARGIN: f64 = 25.0 / SIZE_MM * 100.0;
pub const H_GAP: f64 = 0.9472 / SIZE_MM * 100.0;
pub const V_GAP: f64 = 0.945 / SIZE_MM * 100.0;
pub const MIN_PAGES: usize = 24;
pub const MAX_PAGES: usize = 100;
pub const LAYFLAT_PRICE: u32 = 99;
pub const SOFTCOVER_PRICE: u32 = 49;

pub fn currency(country: &str) -> &'static str {
    match country {
        "AD" | "AL" | "AT" | "AX" | "BA" | "BE" | "BG" | "BY" | "CH" | "CY" | "CZ" | "DE"
        | "DK" | "EE" | "ES" | "FI" | "FO" | "FR" | "GB" | "GG" | "GI" | "GR" | "HR" | "HU"
        | "IE" | "IM" | "IS" | "IT" | "JE" | "LI" | "LT" | "LU" | "LV" | "MC" | "MD" | "ME"
        | "MK" | "MT" | "NL" | "NO" | "PL" | "PT" | "RO" | "RS" | "RU" | "SE" | "SI" | "SJ"
        | "SK" | "SM" | "UA" | "VA" | "XK" => "EUR",
        _ => "USD",
    }
}

pub const IMAGE_FORMATS: &[(&str, &str)] = &[
    ("jpg", "image/jpeg"),
    ("jpeg", "image/jpeg"),
    ("jpe", "image/jpeg"),
    ("jfif", "image/jpeg"),
    ("png", "image/png"),
    ("webp", "image/webp"),
    ("gif", "image/gif"),
    ("bmp", "image/bmp"),
    ("avif", "image/avif"),
    ("heic", "image/heic"),
    ("heif", "image/heif"),
];

pub fn image_mime_type(file_name: &str) -> Option<&'static str> {
    let (stem, ext) = file_name.rsplit_once('.')?;
    if stem.is_empty() {
        return None;
    }
    IMAGE_FORMATS
        .iter()
        .find_map(|&(extension, mime)| ext.eq_ignore_ascii_case(extension).then_some(mime))
}

pub fn supports_image(file_name: &str, mime_type: &str) -> bool {
    image_mime_type(file_name).is_some() || IMAGE_FORMATS.iter().any(|&(_, mime)| mime == mime_type)
}
