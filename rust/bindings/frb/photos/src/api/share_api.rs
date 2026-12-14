use std::path::Path;

pub fn strip_image_metadata(input_path: String, output_path: String) -> Result<(), String> {
    ente_exif::strip_file(Path::new(&input_path), Path::new(&output_path))
        .map(|_| ())
        .map_err(|e| e.to_string())
}

pub fn convert_to_jpeg(
    input_path: String,
    output_path: String,
    max_long_edge: Option<u32>,
    quality: u8,
) -> Result<(), String> {
    ente_image::image_compression::convert_file_to_jpeg(
        Path::new(&input_path),
        Path::new(&output_path),
        max_long_edge,
        quality,
    )
    .map_err(|e| e.to_string())
}
