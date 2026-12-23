pub const PRODUCTION_API_ORIGIN: &str = "https://api.ente.com";

// `origin` must be an origin. Preserving path prefixes is a best-effort
// convenience for self-hosters.
pub(crate) fn api_url(origin: &str, path: &str) -> String {
    format!(
        "{}/{}",
        origin.trim_end_matches('/'),
        path.trim_start_matches('/')
    )
}

pub fn normalize_api_origin(server: &str) -> Option<String> {
    let url = reqwest::Url::parse(server).ok()?;
    if !matches!(url.scheme(), "https" | "http")
        || url.host_str().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return None;
    }
    Some(url.as_str().trim_end_matches('/').to_owned())
}
