use std::path::Path;

pub fn prepare_photo_without_metadata(
    input_path: String,
    output_dir: String,
    stem: String,
    jpeg_quality: u8,
) -> Result<String, String> {
    ente_image::image_compression::prepare_photo_without_metadata(
        Path::new(&input_path),
        Path::new(&output_dir),
        &stem,
        jpeg_quality,
    )
    .map(|path| path.to_string_lossy().into_owned())
    .map_err(|e| e.to_string())
}

pub fn detect_video_container_extension(
    input_path: String,
    title: Option<String>,
) -> Result<Option<String>, String> {
    ente_photos::share::detect_video_container_extension(Path::new(&input_path), title.as_deref())
        .map(|ext| ext.map(str::to_owned))
        .map_err(|e| e.to_string())
}

pub fn video_strip_ffmpeg_args(input_path: String, output_path: String) -> Vec<String> {
    ente_photos::share::video_strip_ffmpeg_args(Path::new(&input_path), Path::new(&output_path))
}

pub fn video_metadata_violations(probe_json: String) -> Vec<String> {
    ente_photos::share::video_metadata_violations(&probe_json)
}
