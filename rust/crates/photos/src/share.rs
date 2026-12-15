#[cfg(not(target_arch = "wasm32"))]
use std::fs::File;
#[cfg(not(target_arch = "wasm32"))]
use std::io::{self, Read};
#[cfg(not(target_arch = "wasm32"))]
use std::path::Path;

use serde_json::{Map, Value};

#[cfg(not(target_arch = "wasm32"))]
const IMAGE_FTYP_BRANDS: [&[u8; 4]; 11] = [
    b"heic", b"heix", b"hevc", b"hevx", b"heim", b"heis", b"avif", b"avis", b"mif1", b"msf1",
    b"jxl ",
];

#[cfg(not(target_arch = "wasm32"))]
const LEGACY_MOV_ATOMS: [&[u8; 4]; 6] = [b"moov", b"mdat", b"free", b"wide", b"skip", b"pnot"];

const ALLOWED_FORMAT_KEYS: &[&str] = &[
    "filename",
    "nb_streams",
    "nb_programs",
    "nb_stream_groups",
    "format_name",
    "format_long_name",
    "start_time",
    "start_us",
    "duration",
    "duration_us",
    "size",
    "bit_rate",
    "probe_score",
];

const ALLOWED_FORMAT_TAG_KEYS: &[&str] = &["major_brand", "minor_version", "compatible_brands"];

const ALLOWED_STREAM_SCALAR_KEYS: &[&str] = &[
    "index",
    "codec_name",
    "codec_long_name",
    "profile",
    "codec_type",
    "codec_tag_string",
    "codec_tag",
    "mime_codec_string",
    "width",
    "height",
    "coded_width",
    "coded_height",
    "closed_captions",
    "film_grain",
    "has_b_frames",
    "sample_aspect_ratio",
    "display_aspect_ratio",
    "pix_fmt",
    "level",
    "color_range",
    "color_space",
    "color_transfer",
    "color_primaries",
    "chroma_location",
    "field_order",
    "refs",
    "is_avc",
    "nal_length_size",
    "id",
    "r_frame_rate",
    "avg_frame_rate",
    "time_base",
    "start_pts",
    "start_time",
    "duration_ts",
    "duration",
    "bit_rate",
    "max_bit_rate",
    "bits_per_raw_sample",
    "nb_frames",
    "nb_read_frames",
    "nb_read_packets",
    "extradata",
    "extradata_size",
    "sample_fmt",
    "sample_rate",
    "channels",
    "channel_layout",
    "bits_per_sample",
    "initial_padding",
    "trailing_padding",
    "codec_time_base",
    "view_ids_available",
    "view_pos_available",
];

#[cfg(not(target_arch = "wasm32"))]
pub fn detect_video_container_extension(
    path: &Path,
    title: Option<&str>,
) -> io::Result<Option<&'static str>> {
    let mut file = File::open(path)?;
    let mut header = [0u8; 12];
    let mut read_len = 0usize;
    while read_len < header.len() {
        let n = file.read(&mut header[read_len..])?;
        if n == 0 {
            break;
        }
        read_len += n;
    }
    let header = &header[..read_len];
    if header.len() < 8 {
        return Ok(None);
    }

    let atom = &header[4..8];
    if atom == b"ftyp" && header.len() >= 12 {
        let brand = &header[8..12];
        if brand == b"qt  " {
            return Ok(Some(".mov"));
        }
        if IMAGE_FTYP_BRANDS.iter().any(|b| b.as_slice() == brand) {
            return Ok(None);
        }
        return Ok(Some(".mp4"));
    }

    if LEGACY_MOV_ATOMS.iter().any(|a| a.as_slice() == atom) {
        let path_ext = path.extension().and_then(|e| e.to_str());
        let title_ext = title
            .map(Path::new)
            .and_then(|p| p.extension())
            .and_then(|e| e.to_str());
        for ext in [path_ext, title_ext].into_iter().flatten() {
            if ext.eq_ignore_ascii_case("mov") {
                return Ok(Some(".mov"));
            }
            if ext.eq_ignore_ascii_case("mp4") {
                return Ok(Some(".mp4"));
            }
        }
    }

    Ok(None)
}

#[cfg(not(target_arch = "wasm32"))]
pub fn video_strip_ffmpeg_args(input: &Path, output: &Path) -> Vec<String> {
    vec![
        "-y".to_string(),
        "-i".to_string(),
        input.to_string_lossy().into_owned(),
        "-map".to_string(),
        "0:V:0".to_string(),
        "-map".to_string(),
        "0:a?".to_string(),
        "-c".to_string(),
        "copy".to_string(),
        "-map_metadata".to_string(),
        "-1".to_string(),
        "-map_chapters".to_string(),
        "-1".to_string(),
        "-metadata:s".to_string(),
        "encoder=".to_string(),
        "-fflags".to_string(),
        "+bitexact".to_string(),
        output.to_string_lossy().into_owned(),
    ]
}

// Returns descriptions naming only failing keys or paths, never their values.
pub fn video_metadata_violations(probe_json: &str) -> Vec<String> {
    let Ok(Value::Object(root)) = serde_json::from_str::<Value>(probe_json) else {
        return vec!["invalid probe".to_string()];
    };
    if root.is_empty() {
        return vec!["empty probe".to_string()];
    }

    let mut violations = Vec::new();
    for (key, value) in &root {
        match key.as_str() {
            "format" | "streams" => {}
            "chapters" | "programs" | "stream_groups" => {
                if !matches!(value, Value::Array(items) if items.is_empty()) {
                    violations.push(format!("top-level key: {key}"));
                }
            }
            _ => violations.push(format!("top-level key: {key}")),
        }
    }

    match root.get("format") {
        Some(Value::Object(format)) => check_format(format, &mut violations),
        _ => violations.push("missing format".to_string()),
    }

    match root.get("streams") {
        Some(Value::Array(streams)) if !streams.is_empty() => {
            check_streams(streams, &mut violations);
        }
        _ => violations.push("missing streams".to_string()),
    }

    violations
}

fn check_format(format: &Map<String, Value>, violations: &mut Vec<String>) {
    for (key, value) in format {
        match key.as_str() {
            "tags" => match value {
                Value::Object(tags) => {
                    for (tag_key, tag_val) in tags {
                        if !ALLOWED_FORMAT_TAG_KEYS.contains(&tag_key.as_str())
                            || !matches!(tag_val, Value::String(_) | Value::Number(_))
                        {
                            violations.push(format!("format.tags.{tag_key}"));
                        }
                    }
                }
                _ => violations.push("format.tags".to_string()),
            },
            k if ALLOWED_FORMAT_KEYS.contains(&k) => {
                if !is_scalar(value) {
                    violations.push(format!("format.{key}"));
                }
            }
            _ => violations.push(format!("format.{key}")),
        }
    }
}

fn check_streams(streams: &[Value], violations: &mut Vec<String>) {
    let mut has_video = false;
    for (i, stream) in streams.iter().enumerate() {
        let Some(obj) = stream.as_object() else {
            violations.push(format!("stream[{i}] invalid"));
            continue;
        };

        match obj.get("codec_type").and_then(Value::as_str) {
            Some("video") => has_video = true,
            Some("audio") => {}
            _ => violations.push(format!("stream[{i}].codec_type")),
        }

        for (key, value) in obj {
            match key.as_str() {
                "disposition" => {
                    if !is_clean_disposition(value) {
                        violations.push(format!("stream[{i}].disposition"));
                    }
                }
                "tags" => check_stream_tags(i, value, violations),
                "side_data_list" => check_side_data_list(i, value, violations),
                k if ALLOWED_STREAM_SCALAR_KEYS.contains(&k) => {
                    if !is_scalar(value) {
                        violations.push(format!("stream[{i}].{key}"));
                    }
                }
                _ => violations.push(format!("stream[{i}].{key}")),
            }
        }
    }

    if !has_video {
        violations.push("missing video stream".to_string());
    }
}

fn check_stream_tags(index: usize, value: &Value, violations: &mut Vec<String>) {
    let Some(tags) = value.as_object() else {
        violations.push(format!("stream[{index}].tags"));
        return;
    };
    for (key, tag_val) in tags {
        let allowed = match key.as_str() {
            "language" => {
                tag_val.is_null()
                    || tag_val.as_str().is_some_and(|s| {
                        let t = s.trim();
                        t.is_empty() || t.eq_ignore_ascii_case("und")
                    })
            }
            "handler_name" => {
                tag_val.is_null()
                    || tag_val
                        .as_str()
                        .is_some_and(|s| matches!(s.trim(), "" | "VideoHandler" | "SoundHandler"))
            }
            "vendor_id" => {
                tag_val.as_i64() == Some(0)
                    || tag_val.as_u64() == Some(0)
                    || tag_val
                        .as_str()
                        .is_some_and(|s| matches!(s.trim(), "" | "[0][0][0][0]" | "FFMP"))
            }
            "rotate" => is_numeric_like(tag_val),
            _ => false,
        };
        if !allowed {
            violations.push(format!("stream[{index}].tags.{key}"));
        }
    }
}

fn check_side_data_list(index: usize, value: &Value, violations: &mut Vec<String>) {
    let Some(items) = value.as_array() else {
        violations.push(format!("stream[{index}].side_data_list"));
        return;
    };
    for (j, item) in items.iter().enumerate() {
        if !is_allowed_side_data_item(item) {
            violations.push(format!("stream[{index}].side_data_list[{j}]"));
        }
    }
}

fn is_allowed_side_data_item(item: &Value) -> bool {
    let Some(obj) = item.as_object() else {
        return false;
    };
    let Some(kind) = obj.get("side_data_type").and_then(Value::as_str) else {
        return false;
    };
    for (key, value) in obj {
        if key == "side_data_type" {
            continue;
        }
        let ok = match kind {
            "Display Matrix" => match key.as_str() {
                "displaymatrix" => is_display_matrix_str(value),
                "rotation" => is_numeric_like(value),
                _ => false,
            },
            "Mastering display metadata" => {
                matches!(
                    key.as_str(),
                    "red_x"
                        | "red_y"
                        | "green_x"
                        | "green_y"
                        | "blue_x"
                        | "blue_y"
                        | "white_point_x"
                        | "white_point_y"
                        | "min_luminance"
                        | "max_luminance"
                ) && is_rational_or_numeric(value)
            }
            "Content light level metadata" => {
                matches!(key.as_str(), "max_content" | "max_average") && is_numeric_like(value)
            }
            "DOVI configuration record" => {
                matches!(
                    key.as_str(),
                    "dv_version_major"
                        | "dv_version_minor"
                        | "dv_profile"
                        | "dv_level"
                        | "rpu_present_flag"
                        | "el_present_flag"
                        | "bl_present_flag"
                        | "dv_bl_signal_compatibility_id"
                        | "compression_method"
                ) && value.is_number()
            }
            "Ambient viewing environment" => {
                matches!(
                    key.as_str(),
                    "ambient_illuminance" | "ambient_light_x" | "ambient_light_y"
                ) && is_rational_or_numeric(value)
            }
            "Audio Service Type" => key == "service_type" && value.is_number(),
            "CPB properties" => {
                matches!(
                    key.as_str(),
                    "max_bitrate" | "min_bitrate" | "avg_bitrate" | "buffer_size" | "vbv_delay"
                ) && value.is_number()
            }
            _ => false,
        };
        if !ok {
            return false;
        }
    }
    true
}

fn is_clean_disposition(value: &Value) -> bool {
    let Some(obj) = value.as_object() else {
        return false;
    };
    obj.iter().all(|(k, v)| {
        let is_scalar_flag = v.is_number() || v.is_boolean();
        if k == "attached_pic" || k == "timed_thumbnails" {
            v.as_i64() == Some(0) || v.as_u64() == Some(0) || v.as_bool() == Some(false)
        } else {
            is_scalar_flag
        }
    })
}

fn is_scalar(value: &Value) -> bool {
    matches!(
        value,
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_)
    )
}

fn is_numeric_like(value: &Value) -> bool {
    match value {
        Value::Number(n) => n.as_f64().is_none_or(f64::is_finite),
        Value::String(s) => {
            let trimmed = s.trim();
            !trimmed.is_empty() && trimmed.parse::<f64>().is_ok_and(f64::is_finite)
        }
        _ => false,
    }
}

fn is_rational_or_numeric(value: &Value) -> bool {
    if is_numeric_like(value) {
        return true;
    }
    let Some(s) = value.as_str() else {
        return false;
    };
    let Some((num, den)) = s.trim().split_once('/') else {
        return false;
    };
    num.trim().parse::<i64>().is_ok() && den.trim().parse::<i64>().is_ok()
}

fn is_display_matrix_str(value: &Value) -> bool {
    let Some(s) = value.as_str() else {
        return false;
    };
    !s.is_empty()
        && s.chars()
            .all(|c| c.is_ascii_digit() || c.is_ascii_whitespace() || c == '-' || c == ':')
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn clean_raw_probe() -> Value {
        json!({
            "chapters": [],
            "format": {
                "filename": "/tmp/Video 1.mp4",
                "nb_streams": 2,
                "nb_programs": 0,
                "nb_stream_groups": 0,
                "format_name": "mov,mp4,m4a,3gp,3g2,mj2",
                "format_long_name": "QuickTime / MOV",
                "start_time": "0.000000",
                "duration": "4.200000",
                "size": "1048576",
                "bit_rate": "2000000",
                "probe_score": 100,
                "tags": {
                    "major_brand": "isom",
                    "minor_version": "512",
                    "compatible_brands": "isomiso2avc1mp41"
                }
            },
            "streams": [
                {
                    "index": 0,
                    "codec_name": "h264",
                    "codec_long_name": "H.264 / AVC",
                    "profile": "High",
                    "codec_type": "video",
                    "codec_tag_string": "avc1",
                    "codec_tag": "0x31637661",
                    "mime_codec_string": "avc1.64001f",
                    "width": 1280,
                    "height": 720,
                    "coded_width": 1280,
                    "coded_height": 720,
                    "pix_fmt": "yuv420p",
                    "level": 31,
                    "r_frame_rate": "30/1",
                    "avg_frame_rate": "30/1",
                    "time_base": "1/15360",
                    "duration": "4.200000",
                    "bit_rate": "1872000",
                    "nb_frames": "126",
                    "disposition": {"default": 1, "attached_pic": 0},
                    "side_data_list": [
                        {
                            "side_data_type": "Display Matrix",
                            "displaymatrix": "\n00000000:            0       65536           0\n00000001:       -65536           0           0\n00000002:            0           0  1073741824\n",
                            "rotation": -90
                        }
                    ],
                    "tags": {
                        "language": "und",
                        "handler_name": "VideoHandler",
                        "vendor_id": "[0][0][0][0]"
                    }
                },
                {
                    "index": 1,
                    "codec_name": "aac",
                    "codec_type": "audio",
                    "sample_fmt": "fltp",
                    "sample_rate": "48000",
                    "channels": 2,
                    "channel_layout": "stereo",
                    "r_frame_rate": "0/0",
                    "avg_frame_rate": "0/0",
                    "time_base": "1/48000",
                    "duration": "4.200000",
                    "bit_rate": "128000",
                    "disposition": {"default": 1},
                    "tags": {
                        "language": "und",
                        "handler_name": "SoundHandler",
                        "vendor_id": "[0][0][0][0]"
                    }
                }
            ]
        })
    }

    #[test]
    fn accepts_clean_remuxed_video_probe() {
        let probe = clean_raw_probe().to_string();
        assert_eq!(video_metadata_violations(&probe), Vec::<String>::new());
    }

    #[test]
    fn rejects_empty_or_invalid_probe() {
        assert_eq!(video_metadata_violations(""), vec!["invalid probe"]);
        assert_eq!(video_metadata_violations("{}"), vec!["empty probe"]);
    }

    #[test]
    fn rejects_leftover_format_tags_without_leaking_values() {
        for (key, value) in [
            ("location", "+37.7749-122.4194/"),
            ("com.apple.quicktime.location.ISO6709", "+37.7749-122.4194/"),
            ("creation_time", "2025-05-10T12:34:56.000000Z"),
            ("com.android.model", "Pixel 9"),
            ("com.android.manufacturer", "Google"),
            ("com.apple.quicktime.make", "Apple"),
            ("com.apple.quicktime.model", "iPhone 16 Pro"),
            ("encoder", "Lavf60.16.100"),
            ("title", "Vacation"),
            ("duration", "spoofed-in-tags"),
            ("bit_rate", "spoofed-in-tags"),
        ] {
            let mut raw = clean_raw_probe();
            raw["format"]["tags"][key] = json!(value);
            let violations = video_metadata_violations(&raw.to_string());
            assert_eq!(
                violations,
                vec![format!("format.tags.{key}")],
                "expected format.tags.{key} violation"
            );
            assert!(!violations.join(",").contains(value));
        }
    }

    #[test]
    fn rejects_chapters_programs_stream_groups_and_data_streams() {
        let mut raw = clean_raw_probe();
        raw["chapters"] = json!([{"id": 0, "start": 0, "end": 1000}]);
        assert!(!video_metadata_violations(&raw.to_string()).is_empty());

        let mut raw = clean_raw_probe();
        raw["programs"] = json!([{"id": 1}]);
        assert!(!video_metadata_violations(&raw.to_string()).is_empty());

        let mut raw = clean_raw_probe();
        raw["stream_groups"] = json!([{"id": 1}]);
        assert!(!video_metadata_violations(&raw.to_string()).is_empty());

        let mut raw = clean_raw_probe();
        raw["streams"]
            .as_array_mut()
            .unwrap()
            .push(json!({"index": 2, "codec_type": "data", "codec_tag_string": "mebx"}));
        assert!(!video_metadata_violations(&raw.to_string()).is_empty());
    }

    #[test]
    fn validates_stream_tags_disposition_and_provenance() {
        let mut raw = clean_raw_probe();
        raw["streams"][0]["tags"]["creation_time"] = json!("2025-05-10T12:34:56Z");
        assert_eq!(
            video_metadata_violations(&raw.to_string()),
            vec!["stream[0].tags.creation_time"]
        );

        let mut raw = clean_raw_probe();
        raw["streams"][0]["tags"]["handler_name"] = json!("Core Media Video");
        assert_eq!(
            video_metadata_violations(&raw.to_string()),
            vec!["stream[0].tags.handler_name"]
        );

        let mut raw = clean_raw_probe();
        raw["streams"][0]["tags"]["codec_name"] = json!("leaked-tag-spoofing-field");
        assert_eq!(
            video_metadata_violations(&raw.to_string()),
            vec!["stream[0].tags.codec_name"]
        );

        let mut raw = clean_raw_probe();
        raw["streams"][0]["disposition"]["attached_pic"] = json!(1);
        assert_eq!(
            video_metadata_violations(&raw.to_string()),
            vec!["stream[0].disposition"]
        );

        for allowed in ["[0][0][0][0]", "FFMP"] {
            let mut raw = clean_raw_probe();
            raw["streams"][0]["tags"]["vendor_id"] = json!(allowed);
            assert_eq!(
                video_metadata_violations(&raw.to_string()),
                Vec::<String>::new()
            );
        }

        let mut raw = clean_raw_probe();
        raw["streams"][0]["tags"]["vendor_id"] = json!("appl");
        assert_eq!(
            video_metadata_violations(&raw.to_string()),
            vec!["stream[0].tags.vendor_id"]
        );

        let mut raw = clean_raw_probe();
        raw["streams"][0]["tags"]["rotate"] = json!("90");
        assert_eq!(
            video_metadata_violations(&raw.to_string()),
            Vec::<String>::new()
        );
    }

    #[test]
    fn validates_side_data_list_strictly_without_leaking_values() {
        let mut raw = clean_raw_probe();
        raw["streams"][0]["side_data_list"] = json!([
            {"side_data_type": "Display Matrix", "rotation": -90},
            {
                "side_data_type": "Mastering display metadata",
                "red_x": "34000/50000",
                "max_luminance": "10000000/10000"
            },
            {
                "side_data_type": "Content light level metadata",
                "max_content": 1000,
                "max_average": 400
            },
            {
                "side_data_type": "DOVI configuration record",
                "dv_version_major": 1,
                "dv_profile": 8
            }
        ]);
        assert_eq!(
            video_metadata_violations(&raw.to_string()),
            Vec::<String>::new()
        );

        for bad_item in [
            json!({"side_data_type": "Timecode", "value": "12:34:56:00"}),
            json!({"side_data_type": "A53 Closed Captions", "data": "secret"}),
            json!({"side_data_type": "Display Matrix", "rotation": -90, "extra": "secret"}),
            json!({"side_data_type": "Display Matrix", "displaymatrix": "secret-comment"}),
        ] {
            let mut raw = clean_raw_probe();
            raw["streams"][0]["side_data_list"] = json!([bad_item]);
            let violations = video_metadata_violations(&raw.to_string());
            assert_eq!(violations, vec!["stream[0].side_data_list[0]"]);
            assert!(!violations.join(",").contains("secret"));
        }
    }

    #[cfg(not(target_arch = "wasm32"))]
    #[test]
    fn detect_video_container_extension_sniffs_headers_and_falls_back_for_legacy_mov() {
        use std::fs;
        use tempfile::tempdir;

        let dir = tempdir().unwrap();

        let qt = dir.path().join("clip.bin");
        fs::write(&qt, b"\x00\x00\x00\x14ftypqt  ").unwrap();
        assert_eq!(
            detect_video_container_extension(&qt, None).unwrap(),
            Some(".mov")
        );

        let iso4 = dir.path().join("iso4.bin");
        fs::write(&iso4, b"\x00\x00\x00\x14ftypiso4").unwrap();
        assert_eq!(
            detect_video_container_extension(&iso4, None).unwrap(),
            Some(".mp4")
        );

        let xavc = dir.path().join("xavc.bin");
        fs::write(&xavc, b"\x00\x00\x00\x14ftypXAVC").unwrap();
        assert_eq!(
            detect_video_container_extension(&xavc, None).unwrap(),
            Some(".mp4")
        );

        for brand in [b"heic", b"avif"] {
            let img = dir
                .path()
                .join(format!("{}.mp4", String::from_utf8_lossy(brand)));
            let mut data = b"\x00\x00\x00\x14ftyp".to_vec();
            data.extend_from_slice(brand);
            fs::write(&img, data).unwrap();
            assert_eq!(detect_video_container_extension(&img, None).unwrap(), None);
        }

        let legacy_no_ext = dir.path().join("legacy_blob");
        fs::write(&legacy_no_ext, b"\x00\x00\x00\x08moov").unwrap();
        assert_eq!(
            detect_video_container_extension(&legacy_no_ext, Some("old.MOV")).unwrap(),
            Some(".mov")
        );
        assert_eq!(
            detect_video_container_extension(&legacy_no_ext, Some("old.mp4")).unwrap(),
            Some(".mp4")
        );
        assert_eq!(
            detect_video_container_extension(&legacy_no_ext, None).unwrap(),
            None
        );

        let mkv = dir.path().join("clip.mkv");
        fs::write(&mkv, b"\x1a\x45\xdf\xa3mkv-header").unwrap();
        assert_eq!(detect_video_container_extension(&mkv, None).unwrap(), None);
    }

    #[cfg(not(target_arch = "wasm32"))]
    #[test]
    fn video_strip_ffmpeg_args_builds_expected_command() {
        let args = video_strip_ffmpeg_args(Path::new("/tmp/in.mp4"), Path::new("/tmp/out.mp4"));
        assert_eq!(
            args,
            vec![
                "-y",
                "-i",
                "/tmp/in.mp4",
                "-map",
                "0:V:0",
                "-map",
                "0:a?",
                "-c",
                "copy",
                "-map_metadata",
                "-1",
                "-map_chapters",
                "-1",
                "-metadata:s",
                "encoder=",
                "-fflags",
                "+bitexact",
                "/tmp/out.mp4",
            ]
        );
    }
}
