use crate::read::{Error, Limits, be16, be32, le32};
use crate::{Format, Ifd, Metadata, Mode};
use std::fs::{self, File};
use std::io::{BufReader, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::Path;

const XMP_HEADER: &[u8] = b"http://ns.adobe.com/xap/1.0/\0";
const EXTENDED_XMP_HEADER: &[u8] = b"http://ns.adobe.com/xmp/extension/\0";
const EXIF_HEADER: [u8; 6] = *b"Exif\0\0";
const ICC_HEADER: [u8; 12] = *b"ICC_PROFILE\0";
const PNG_SIGNATURE: [u8; 8] = *b"\x89PNG\r\n\x1a\n";
const COPY_BUF_SIZE: usize = 64 * 1024;
const VP8X_FLAG_ICCP: u8 = 0x20;
const VP8X_FLAG_EXIF: u8 = 0x08;
const VP8X_FLAG_XMP: u8 = 0x04;
const MAX_ICC_PROFILE_BYTES: usize = 4 * 1024 * 1024;

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct StripReport {
    pub format: Format,
    pub exif_removed: bool,
    pub xmp_removed: bool,
    pub iptc_or_photoshop_removed: bool,
    pub comment_removed: bool,
    pub jumbf_removed: bool,
    pub png_text_or_time_removed: bool,
    pub motion_video_removed: bool,
    pub orientation_preserved: Option<u32>,
}

enum SupportedFormat {
    Jpeg,
    Png,
    Webp,
}

pub fn strip<R: Read + Seek, W: Write>(
    input: &mut R,
    output: &mut W,
) -> Result<StripReport, Error> {
    let (format, total_len) = detect_supported_format(input)?;
    input.seek(SeekFrom::Start(0))?;
    match format {
        SupportedFormat::Jpeg => strip_jpeg(input, output, total_len),
        SupportedFormat::Png => strip_png(input, output, total_len),
        SupportedFormat::Webp => strip_webp(input, output, total_len),
    }
}

pub fn strip_extension(path: &Path) -> Result<Option<&'static str>, Error> {
    let mut reader = BufReader::new(File::open(path)?);
    match detect_supported_format(&mut reader) {
        Ok((SupportedFormat::Jpeg, _)) => Ok(Some(".jpg")),
        Ok((SupportedFormat::Png, _)) => Ok(Some(".png")),
        Ok((SupportedFormat::Webp, _)) => Ok(Some(".webp")),
        Err(Error::Unsupported(_)) => Ok(None),
        Err(e) => Err(e),
    }
}

pub fn strip_file(input: &Path, output: &Path) -> Result<StripReport, Error> {
    if same_path(input, output) {
        return Err(Error::Io(std::io::Error::new(
            std::io::ErrorKind::InvalidInput,
            "input and output paths must differ",
        )));
    }
    let mut reader = BufReader::new(File::open(input)?);
    let result = strip_and_verify_file(&mut reader, output);
    if result.is_err() {
        let _ = fs::remove_file(output);
    }
    result
}

fn same_path(input: &Path, output: &Path) -> bool {
    input == output
        || matches!(
            (fs::canonicalize(input), fs::canonicalize(output)),
            (Ok(a), Ok(b)) if a == b
        )
}

fn strip_and_verify_file(
    reader: &mut BufReader<File>,
    output: &Path,
) -> Result<StripReport, Error> {
    let report = {
        let mut writer = BufWriter::new(File::create(output)?);
        let report = strip(reader, &mut writer)?;
        writer.flush()?;
        report
    };
    let mut verify_reader = BufReader::new(File::open(output)?);
    verify_clean(&mut verify_reader)?;
    Ok(report)
}

pub fn verify_clean<R: Read + Seek>(source: &mut R) -> Result<(), Error> {
    let (format, total_len) = detect_supported_format(source)?;
    source.seek(SeekFrom::Start(0))?;
    let metadata = crate::read(source, Mode::Details, Limits::default())?;
    verify_metadata_clean(&metadata)?;
    match format {
        SupportedFormat::Jpeg => verify_jpeg_container(source, total_len),
        SupportedFormat::Png => verify_png_container(source, total_len),
        SupportedFormat::Webp => verify_webp_container(source, total_len),
    }
}

fn verify_metadata_clean(metadata: &Metadata) -> Result<(), Error> {
    if !metadata.issues.is_empty() {
        return Err(Error::Malformed("metadata parse issues remain"));
    }
    if !metadata.iptc.is_empty() {
        return Err(Error::Malformed("remaining IPTC metadata"));
    }
    if metadata.motion_video.is_some() {
        return Err(Error::Malformed("remaining motion video"));
    }
    if !metadata.xmp.is_empty() {
        return Err(Error::Malformed("remaining XMP metadata"));
    }
    for tag in &metadata.tags {
        if !(tag.ifd == Ifd::Image(0) && tag.id == 0x112) {
            return Err(Error::Malformed("remaining EXIF tag"));
        }
    }
    Ok(())
}

fn detect_supported_format<R: Read + Seek>(
    source: &mut R,
) -> Result<(SupportedFormat, u64), Error> {
    let len = source.seek(SeekFrom::End(0))?;
    source.seek(SeekFrom::Start(0))?;
    let mut header = [0u8; 12];
    let n = len.min(header.len() as u64) as usize;
    source.read_exact(&mut header[..n])?;
    let header = &header[..n];
    let format = if header.starts_with(b"\xff\xd8") {
        SupportedFormat::Jpeg
    } else if header.starts_with(&PNG_SIGNATURE) {
        SupportedFormat::Png
    } else if header.starts_with(b"RIFF") && header.get(8..12) == Some(b"WEBP") {
        SupportedFormat::Webp
    } else {
        return Err(Error::Unsupported("format"));
    };
    Ok((format, len))
}

enum JpegPiece {
    Segment {
        marker: u8,
        payload_offset: u64,
        payload_len: usize,
    },
    Scan {
        offset: u64,
        len: u64,
    },
    RawSlice {
        offset: u64,
        len: u64,
    },
}

struct JpegLayout {
    pieces: Vec<JpegPiece>,
    eoi_end: u64,
}

fn strip_jpeg<R: Read + Seek, W: Write>(
    input: &mut R,
    output: &mut W,
    total_len: u64,
) -> Result<StripReport, Error> {
    let metadata = crate::read(input, Mode::Details, Limits::default())?;
    let layout = scan_jpeg(input, total_len)?;

    let mut exif_ranges = Vec::new();
    for piece in &layout.pieces {
        if let JpegPiece::Segment {
            marker: 0xe1,
            payload_offset,
            payload_len,
        } = *piece
            && has_prefix(input, payload_offset, payload_len, EXIF_HEADER)?
        {
            exif_ranges.push((payload_offset - 4, payload_offset + payload_len as u64));
        }
    }
    if metadata.orientation().is_none() && has_issue_in_ranges(&metadata, &exif_ranges) {
        return Err(Error::Malformed("unparseable JPEG EXIF"));
    }

    let orientation = metadata.orientation().filter(|o| (2..=8).contains(o));
    let keep_icc = validate_jpeg_icc_segments(input, &layout.pieces).is_ok();
    let mut report = StripReport {
        format: Format::Jpeg,
        motion_video_removed: metadata.motion_video.is_some(),
        orientation_preserved: orientation,
        ..StripReport::default()
    };

    output.write_all(&[0xff, 0xd8])?;
    let mut buf = vec![0u8; COPY_BUF_SIZE];
    let mut pending_exif = orientation.map(build_minimal_jpeg_exif);

    for piece in &layout.pieces {
        match *piece {
            JpegPiece::Segment {
                marker,
                payload_offset,
                payload_len,
            } => {
                let seg_start = payload_offset - 4;
                let seg_total = 4 + payload_len as u64;
                match marker {
                    0xe0 => {
                        if payload_len >= 14 {
                            let header = read_exact_array::<12, _>(input, payload_offset)?;
                            if header.starts_with(b"JFIF\0") {
                                let mut jfif = [0u8; 18];
                                jfif[0..4].copy_from_slice(&[0xff, 0xe0, 0x00, 0x10]);
                                jfif[4..16].copy_from_slice(&header);
                                output.write_all(&jfif)?;
                                write_pending_exif(output, &mut pending_exif)?;
                            }
                        }
                    }
                    0xe1 => {
                        let mut prefix = [0u8; EXTENDED_XMP_HEADER.len()];
                        let n = payload_len.min(prefix.len());
                        input.seek(SeekFrom::Start(payload_offset))?;
                        input.read_exact(&mut prefix[..n])?;
                        let prefix = &prefix[..n];
                        if prefix.starts_with(&EXIF_HEADER) {
                            report.exif_removed = true;
                        } else if prefix.starts_with(XMP_HEADER)
                            || prefix.starts_with(EXTENDED_XMP_HEADER)
                        {
                            report.xmp_removed = true;
                        }
                    }
                    0xe2 if keep_icc
                        && has_prefix(input, payload_offset, payload_len, ICC_HEADER)? =>
                    {
                        write_pending_exif(output, &mut pending_exif)?;
                        copy_range(input, output, seg_start, seg_total, &mut buf)?;
                    }
                    0xee if payload_len == 12
                        && has_prefix(input, payload_offset, payload_len, *b"Adobe")? =>
                    {
                        write_pending_exif(output, &mut pending_exif)?;
                        copy_range(input, output, seg_start, seg_total, &mut buf)?;
                    }
                    0xeb => report.jumbf_removed = true,
                    0xed => report.iptc_or_photoshop_removed = true,
                    0xfe => report.comment_removed = true,
                    0xe2..=0xef => {}
                    _ => {
                        write_pending_exif(output, &mut pending_exif)?;
                        copy_range(input, output, seg_start, seg_total, &mut buf)?;
                    }
                }
            }
            JpegPiece::Scan { offset, len } | JpegPiece::RawSlice { offset, len } => {
                write_pending_exif(output, &mut pending_exif)?;
                copy_range(input, output, offset, len, &mut buf)?;
            }
        }
    }

    write_pending_exif(output, &mut pending_exif)?;
    output.write_all(&[0xff, 0xd9])?;

    Ok(report)
}

fn write_pending_exif<W: Write>(
    output: &mut W,
    pending_exif: &mut Option<[u8; 36]>,
) -> Result<(), Error> {
    if let Some(exif) = pending_exif.take() {
        output.write_all(&exif)?;
    }
    Ok(())
}

fn scan_jpeg<R: Read + Seek>(input: &mut R, end: u64) -> Result<JpegLayout, Error> {
    let mut pieces = Vec::new();
    let mut offset = 2;
    let mut segments_seen = 0usize;
    let mut buf = vec![0u8; COPY_BUF_SIZE];

    while offset < end {
        segments_seen += 1;
        if segments_seen > 16_384 {
            return Err(Error::Limit("JPEG segments"));
        }
        let first = read_exact_array::<1, _>(input, offset)?[0];
        if first != 0xff {
            return Err(Error::Malformed("JPEG marker"));
        }
        let marker_start = offset;
        offset += 1;
        if offset >= end {
            return Err(Error::Malformed("truncated JPEG marker"));
        }
        let mut marker = read_exact_array::<1, _>(input, offset)?[0];
        while marker == 0xff {
            offset += 1;
            if offset >= end {
                return Err(Error::Malformed("truncated JPEG marker"));
            }
            marker = read_exact_array::<1, _>(input, offset)?[0];
        }
        offset += 1;

        if marker == 0xd9 {
            return Ok(JpegLayout {
                pieces,
                eoi_end: offset,
            });
        }
        if marker == 0xd8 {
            return Err(Error::Malformed("nested JPEG SOI"));
        }
        if marker == 0x00 {
            return Err(Error::Malformed("unexpected JPEG 0xFF00"));
        }
        if matches!(marker, 0x01 | 0xd0..=0xd7) {
            pieces.push(JpegPiece::RawSlice {
                offset: marker_start,
                len: offset - marker_start,
            });
            continue;
        }
        if end - offset < 2 {
            return Err(Error::Malformed("JPEG segment length"));
        }
        let size = u64::from(be16(&read_exact_array::<2, _>(input, offset)?));
        if size < 2 || size > end - offset {
            return Err(Error::Malformed("JPEG segment length"));
        }
        let payload_offset = offset + 2;
        let payload_len = (size - 2) as usize;
        offset += size;

        if marker == 0xda {
            let next_marker = scan_entropy_data(input, offset, end, &mut buf)?;
            pieces.push(JpegPiece::Scan {
                offset: marker_start,
                len: next_marker - marker_start,
            });
            offset = next_marker;
        } else {
            pieces.push(JpegPiece::Segment {
                marker,
                payload_offset,
                payload_len,
            });
        }
    }
    Err(Error::Malformed("missing JPEG EOI"))
}

fn scan_entropy_data<R: Read + Seek>(
    input: &mut R,
    start: u64,
    end: u64,
    buf: &mut [u8],
) -> Result<u64, Error> {
    input.seek(SeekFrom::Start(start))?;
    let mut pos = start;
    let mut prev_ff = false;
    let mut ff_start = start;
    while pos < end {
        let want = (end - pos).min(buf.len() as u64) as usize;
        let n = input.read(&mut buf[..want])?;
        if n == 0 {
            return Err(Error::Malformed("truncated JPEG scan"));
        }
        for (i, &b) in buf[..n].iter().enumerate() {
            let cur = pos + i as u64;
            if prev_ff {
                if b == 0xff {
                    continue;
                }
                if b == 0x00 || (0xd0..=0xd7).contains(&b) {
                    prev_ff = false;
                } else {
                    return Ok(ff_start);
                }
            } else if b == 0xff {
                prev_ff = true;
                ff_start = cur;
            }
        }
        pos += n as u64;
    }
    Err(Error::Malformed("missing JPEG EOI"))
}

fn build_minimal_jpeg_exif(orientation: u32) -> [u8; 36] {
    let [lo, hi] = (orientation as u16).to_le_bytes();
    [
        0xff, 0xe1, 0x00, 34, b'E', b'x', b'i', b'f', 0, 0, b'I', b'I', b'*', 0, 8, 0, 0, 0, 1, 0,
        0x12, 0x01, 3, 0, 1, 0, 0, 0, lo, hi, 0, 0, 0, 0, 0, 0,
    ]
}

fn verify_jpeg_container<R: Read + Seek>(source: &mut R, total_len: u64) -> Result<(), Error> {
    let layout = scan_jpeg(source, total_len)?;
    if layout.eoi_end != total_len {
        return Err(Error::Malformed("trailing bytes after JPEG EOI"));
    }

    let mut saw_sos = false;
    let mut saw_exif = false;
    for piece in &layout.pieces {
        let JpegPiece::Segment {
            marker,
            payload_offset,
            payload_len,
        } = *piece
        else {
            if matches!(*piece, JpegPiece::Scan { .. }) {
                saw_sos = true;
            }
            continue;
        };
        match marker {
            0xeb => return Err(Error::Malformed("remaining JUMBF segment")),
            0xed => return Err(Error::Malformed("remaining Photoshop/IPTC segment")),
            0xfe => return Err(Error::Malformed("remaining JPEG comment")),
            0xe0 => {
                if payload_len != 14 {
                    return Err(Error::Malformed("remaining APP0 metadata"));
                }
                let payload = read_exact_array::<14, _>(source, payload_offset)?;
                if !payload.starts_with(b"JFIF\0") || payload[12] != 0 || payload[13] != 0 {
                    return Err(Error::Malformed("remaining APP0 metadata"));
                }
            }
            0xe1 => {
                if saw_sos {
                    return Err(Error::Malformed("remaining APP1 metadata after SOS"));
                }
                if saw_exif {
                    return Err(Error::Malformed("duplicate APP1 EXIF segment"));
                }
                if !has_prefix(source, payload_offset, payload_len, EXIF_HEADER)? {
                    return Err(Error::Malformed("remaining APP1 metadata"));
                }
                if payload_len > 32 {
                    return Err(Error::Malformed("oversized APP1 EXIF segment"));
                }
                saw_exif = true;
            }
            0xe2 => {
                if !has_prefix(source, payload_offset, payload_len, ICC_HEADER)? {
                    return Err(Error::Malformed("remaining APP2 metadata"));
                }
            }
            0xee => {
                if payload_len != 12 || !has_prefix(source, payload_offset, payload_len, *b"Adobe")?
                {
                    return Err(Error::Malformed("remaining APP14 metadata"));
                }
            }
            0xe3..=0xea | 0xec | 0xef => {
                return Err(Error::Malformed("remaining APP metadata"));
            }
            _ => {}
        }
    }

    validate_jpeg_icc_segments(source, &layout.pieces)?;
    Ok(())
}

fn validate_jpeg_icc_segments<R: Read + Seek>(
    source: &mut R,
    pieces: &[JpegPiece],
) -> Result<(), Error> {
    let mut saw_sos = false;
    let mut expected_count: Option<u8> = None;
    let mut chunks: Vec<Option<(u64, usize)>> = Vec::new();
    let mut total_bytes = 0usize;

    for piece in pieces {
        match *piece {
            JpegPiece::Scan { .. } => saw_sos = true,
            JpegPiece::Segment {
                marker: 0xe2,
                payload_offset,
                payload_len,
            } if has_prefix(source, payload_offset, payload_len, ICC_HEADER)? => {
                if saw_sos {
                    return Err(Error::Malformed("ICC profile after SOS"));
                }
                if payload_len <= 14 {
                    return Err(Error::Malformed("malformed JPEG ICC chunk"));
                }
                let [seq, count] = read_exact_array::<2, _>(source, payload_offset + 12)?;
                if seq == 0 || count == 0 || seq > count {
                    return Err(Error::Malformed("invalid JPEG ICC chunk sequence"));
                }
                match expected_count {
                    None => {
                        expected_count = Some(count);
                        chunks.resize(usize::from(count), None);
                    }
                    Some(prev) if prev != count => {
                        return Err(Error::Malformed("inconsistent JPEG ICC chunk count"));
                    }
                    _ => {}
                }
                let slot = &mut chunks[usize::from(seq - 1)];
                if slot.is_some() {
                    return Err(Error::Malformed("duplicate JPEG ICC chunk"));
                }
                let data_len = payload_len - 14;
                total_bytes = total_bytes
                    .checked_add(data_len)
                    .filter(|&n| n <= MAX_ICC_PROFILE_BYTES)
                    .ok_or(Error::Limit("JPEG ICC profile"))?;
                *slot = Some((payload_offset + 14, data_len));
            }
            _ => {}
        }
    }

    if chunks.is_empty() {
        return Ok(());
    }

    let mut icc = Vec::with_capacity(total_bytes);
    for chunk in chunks {
        let Some((offset, len)) = chunk else {
            return Err(Error::Malformed("missing JPEG ICC chunk"));
        };
        source.seek(SeekFrom::Start(offset))?;
        let start = icc.len();
        icc.resize(start + len, 0);
        source.read_exact(&mut icc[start..])?;
    }

    if !is_valid_icc_profile(&icc) {
        return Err(Error::Malformed("malformed JPEG ICC profile"));
    }
    Ok(())
}

fn is_valid_icc_profile(icc: &[u8]) -> bool {
    icc.len() >= 128 && be32(&icc[0..4]) as usize == icc.len() && &icc[36..40] == b"acsp"
}

fn validate_png_iccp_chunk<R: Read + Seek>(
    source: &mut R,
    payload_offset: u64,
    payload_len: u64,
    require_canonical_name: bool,
) -> Result<Vec<u8>, Error> {
    if payload_len < 3 || payload_len > MAX_ICC_PROFILE_BYTES as u64 {
        return Err(Error::Malformed("malformed PNG ICC profile"));
    }
    let mut payload = vec![0u8; payload_len as usize];
    source.seek(SeekFrom::Start(payload_offset))?;
    source.read_exact(&mut payload)?;

    let Some(nul) = payload.iter().position(|&b| b == 0) else {
        return Err(Error::Malformed("malformed PNG ICC profile"));
    };
    if nul == 0 || nul > 79 || nul + 2 >= payload.len() || payload[nul + 1] != 0 {
        return Err(Error::Malformed("malformed PNG ICC profile"));
    }
    if require_canonical_name && &payload[..nul] != b"icc" {
        return Err(Error::Malformed("noncanonical PNG ICC profile name"));
    }
    let compressed = &payload[nul + 2..];
    let icc =
        miniz_oxide::inflate::decompress_to_vec_zlib_with_limit(compressed, MAX_ICC_PROFILE_BYTES)
            .map_err(|_| Error::Malformed("malformed PNG ICC profile"))?;
    if !is_valid_icc_profile(&icc) {
        return Err(Error::Malformed("malformed PNG ICC profile"));
    }
    Ok(compressed.to_vec())
}

fn png_crc32(chunk_type: [u8; 4], payload: &[u8]) -> u32 {
    let mut crc = 0xffff_ffffu32;
    for &byte in chunk_type.iter().chain(payload.iter()) {
        crc ^= u32::from(byte);
        for _ in 0..8 {
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (0xedb8_8320 & mask);
        }
    }
    !crc
}

fn validate_webp_iccp_chunk<R: Read + Seek>(
    source: &mut R,
    payload_offset: u64,
    payload_len: u64,
) -> Result<(), Error> {
    if payload_len < 128 || payload_len > MAX_ICC_PROFILE_BYTES as u64 {
        return Err(Error::Malformed("malformed WebP ICC profile"));
    }
    let mut icc = vec![0u8; payload_len as usize];
    source.seek(SeekFrom::Start(payload_offset))?;
    source.read_exact(&mut icc)?;
    if !is_valid_icc_profile(&icc) {
        return Err(Error::Malformed("malformed WebP ICC profile"));
    }
    Ok(())
}

struct ChunkHeader {
    kind: [u8; 4],
    len: u64,
    total: u64,
}

fn is_allowed_png_chunk(kind: [u8; 4]) -> bool {
    matches!(
        &kind,
        b"IHDR"
            | b"PLTE"
            | b"IDAT"
            | b"IEND"
            | b"tRNS"
            | b"cHRM"
            | b"gAMA"
            | b"iCCP"
            | b"sBIT"
            | b"sRGB"
            | b"cICP"
            | b"mDCV"
            | b"mDCv"
            | b"cLLI"
            | b"cLLi"
            | b"pHYs"
            | b"acTL"
            | b"fcTL"
            | b"fdAT"
    )
}

fn read_png_chunk_header<R: Read + Seek>(
    input: &mut R,
    offset: u64,
    total_len: u64,
) -> Result<ChunkHeader, Error> {
    if total_len - offset < 12 {
        return Err(Error::Malformed("PNG chunk header"));
    }
    let header = read_exact_array::<8, _>(input, offset)?;
    let len = u64::from(be32(&header));
    let total = len + 12;
    if total > total_len - offset {
        return Err(Error::Malformed("PNG chunk length"));
    }
    Ok(ChunkHeader {
        kind: [header[4], header[5], header[6], header[7]],
        len,
        total,
    })
}

fn strip_png<R: Read + Seek, W: Write>(
    input: &mut R,
    output: &mut W,
    total_len: u64,
) -> Result<StripReport, Error> {
    let metadata = crate::read(input, Mode::Details, Limits::default())?;
    if metadata.orientation().is_some_and(|o| o != 1) {
        return Err(Error::Unsupported("PNG EXIF orientation"));
    }

    let mut report = StripReport {
        format: Format::Png,
        ..StripReport::default()
    };

    enum PngChunk {
        Copy { offset: u64, total: u64 },
        Iccp(Vec<u8>),
    }

    let mut offset = 8u64;
    let mut chunks = Vec::new();
    let mut saw_ihdr = false;
    let mut saw_iend = false;
    let mut saw_iccp = false;
    let mut exif_ranges = Vec::new();

    while offset < total_len {
        let chunk = read_png_chunk_header(input, offset, total_len)?;
        match &chunk.kind {
            b"IHDR" => {
                if offset != 8 || chunk.len != 13 {
                    return Err(Error::Malformed("PNG IHDR"));
                }
                saw_ihdr = true;
                chunks.push(PngChunk::Copy {
                    offset,
                    total: chunk.total,
                });
            }
            b"eXIf" => {
                exif_ranges.push((offset, offset + chunk.total));
                report.exif_removed = true;
            }
            b"tEXt" | b"zTXt" | b"iTXt" | b"tIME" => {
                report.png_text_or_time_removed = true;
            }
            b"caBX" => {
                report.jumbf_removed = true;
            }
            b"IEND" => {
                if chunk.len != 0 || !saw_ihdr {
                    return Err(Error::Malformed("PNG IEND"));
                }
                chunks.push(PngChunk::Copy {
                    offset,
                    total: chunk.total,
                });
                saw_iend = true;
                break;
            }
            b"iCCP" => {
                if !saw_iccp
                    && let Ok(compressed) =
                        validate_png_iccp_chunk(input, offset + 8, chunk.len, false)
                    && compressed.len() + 5 <= MAX_ICC_PROFILE_BYTES
                {
                    saw_iccp = true;
                    chunks.push(PngChunk::Iccp(compressed));
                }
            }
            _ if is_allowed_png_chunk(chunk.kind) => {
                chunks.push(PngChunk::Copy {
                    offset,
                    total: chunk.total,
                });
            }
            _ => {}
        }
        offset += chunk.total;
    }

    if !saw_ihdr || !saw_iend {
        return Err(Error::Malformed("incomplete PNG"));
    }
    if has_issue_in_ranges(&metadata, &exif_ranges) {
        return Err(Error::Malformed("unparseable PNG EXIF"));
    }

    output.write_all(&PNG_SIGNATURE)?;
    let mut buf = vec![0u8; COPY_BUF_SIZE];
    for chunk in chunks {
        match chunk {
            PngChunk::Copy { offset, total } => {
                copy_range(input, output, offset, total, &mut buf)?;
            }
            PngChunk::Iccp(compressed) => {
                let mut payload = Vec::with_capacity(5 + compressed.len());
                payload.extend_from_slice(b"icc\0\0");
                payload.extend_from_slice(&compressed);
                let len =
                    u32::try_from(payload.len()).map_err(|_| Error::Limit("PNG iCCP chunk"))?;
                output.write_all(&len.to_be_bytes())?;
                output.write_all(b"iCCP")?;
                output.write_all(&payload)?;
                output.write_all(&png_crc32(*b"iCCP", &payload).to_be_bytes())?;
            }
        }
    }
    Ok(report)
}

fn verify_png_container<R: Read + Seek>(source: &mut R, total_len: u64) -> Result<(), Error> {
    let mut offset = 8u64;
    let mut saw_iend = false;
    let mut saw_iccp = false;
    while offset < total_len {
        let chunk = read_png_chunk_header(source, offset, total_len)?;
        if !is_allowed_png_chunk(chunk.kind) {
            return Err(Error::Malformed("disallowed PNG chunk"));
        }
        if &chunk.kind == b"iCCP" {
            if saw_iccp {
                return Err(Error::Malformed("duplicate PNG ICC profile"));
            }
            saw_iccp = true;
            validate_png_iccp_chunk(source, offset + 8, chunk.len, true)?;
        }
        offset += chunk.total;
        if &chunk.kind == b"IEND" {
            saw_iend = true;
            break;
        }
    }
    if !saw_iend || offset != total_len {
        return Err(Error::Malformed("PNG trailing data or missing IEND"));
    }
    Ok(())
}

fn is_allowed_webp_chunk(kind: [u8; 4]) -> bool {
    matches!(
        &kind,
        b"VP8 " | b"VP8L" | b"VP8X" | b"ALPH" | b"ANIM" | b"ANMF" | b"ICCP"
    )
}

fn read_webp_chunk_header<R: Read + Seek>(
    input: &mut R,
    offset: u64,
    riff_end: u64,
) -> Result<ChunkHeader, Error> {
    if riff_end - offset < 8 {
        return Err(Error::Malformed("WebP chunk header"));
    }
    let ch = read_exact_array::<8, _>(input, offset)?;
    let len = u64::from(le32(&ch[4..8]));
    let total = 8 + len + (len & 1);
    if total > riff_end - offset {
        return Err(Error::Malformed("WebP chunk length"));
    }
    Ok(ChunkHeader {
        kind: [ch[0], ch[1], ch[2], ch[3]],
        len,
        total,
    })
}

fn strip_webp<R: Read + Seek, W: Write>(
    input: &mut R,
    output: &mut W,
    total_len: u64,
) -> Result<StripReport, Error> {
    let metadata = crate::read(input, Mode::Details, Limits::default())?;
    if metadata.orientation().is_some_and(|o| o != 1) {
        return Err(Error::Unsupported("WebP EXIF orientation"));
    }

    let mut report = StripReport {
        format: Format::Webp,
        ..StripReport::default()
    };

    let riff_end = u64::from(le32(&read_exact_array::<4, _>(input, 4)?)) + 8;
    if riff_end < 12 || riff_end > total_len {
        return Err(Error::Malformed("RIFF size"));
    }

    enum WebpChunk {
        Vp8x([u8; 10]),
        Copy { offset: u64, total: u64 },
    }

    let mut chunks = Vec::new();
    let mut body_size = 4u64;
    let mut offset = 12u64;
    let mut exif_ranges = Vec::new();
    let mut kept_iccp = false;

    while offset < riff_end {
        let chunk = read_webp_chunk_header(input, offset, riff_end)?;
        match &chunk.kind {
            b"EXIF" => {
                exif_ranges.push((offset, offset + chunk.total));
                report.exif_removed = true;
            }
            b"XMP " => report.xmp_removed = true,
            b"C2PA" => report.jumbf_removed = true,
            b"VP8X" => {
                if chunk.len != 10 {
                    return Err(Error::Malformed("VP8X size"));
                }
                let mut data = read_exact_array::<10, _>(input, offset + 8)?;
                data[0] &= !(VP8X_FLAG_EXIF | VP8X_FLAG_XMP);
                chunks.push(WebpChunk::Vp8x(data));
                body_size += 18;
            }
            b"ICCP" => {
                if validate_webp_iccp_chunk(input, offset + 8, chunk.len).is_ok() {
                    kept_iccp = true;
                    chunks.push(WebpChunk::Copy {
                        offset,
                        total: chunk.total,
                    });
                    body_size += chunk.total;
                }
            }
            _ if is_allowed_webp_chunk(chunk.kind) => {
                if &chunk.kind == b"ANMF" {
                    verify_webp_anmf_subchunks(input, offset + 8, chunk.len)?;
                }
                chunks.push(WebpChunk::Copy {
                    offset,
                    total: chunk.total,
                });
                body_size += chunk.total;
            }
            _ => {}
        }
        offset += chunk.total;
    }

    if has_issue_in_ranges(&metadata, &exif_ranges) {
        return Err(Error::Malformed("unparseable WebP EXIF"));
    }

    if !kept_iccp {
        for chunk in &mut chunks {
            if let WebpChunk::Vp8x(data) = chunk {
                data[0] &= !VP8X_FLAG_ICCP;
            }
        }
    }

    let riff_size = u32::try_from(body_size).map_err(|_| Error::Limit("RIFF size"))?;
    output.write_all(b"RIFF")?;
    output.write_all(&riff_size.to_le_bytes())?;
    output.write_all(b"WEBP")?;
    let mut buf = vec![0u8; COPY_BUF_SIZE];
    for chunk in chunks {
        match chunk {
            WebpChunk::Vp8x(data) => {
                output.write_all(b"VP8X")?;
                output.write_all(&10u32.to_le_bytes())?;
                output.write_all(&data)?;
            }
            WebpChunk::Copy { offset, total } => {
                copy_range(input, output, offset, total, &mut buf)?;
            }
        }
    }
    Ok(report)
}

fn verify_webp_container<R: Read + Seek>(source: &mut R, total_len: u64) -> Result<(), Error> {
    let riff_end = u64::from(le32(&read_exact_array::<4, _>(source, 4)?)) + 8;
    if riff_end != total_len {
        return Err(Error::Malformed("WebP RIFF size mismatch"));
    }
    let mut offset = 12u64;
    while offset < riff_end {
        let chunk = read_webp_chunk_header(source, offset, riff_end)?;
        if !is_allowed_webp_chunk(chunk.kind) {
            return Err(Error::Malformed("disallowed WebP chunk"));
        }
        if &chunk.kind == b"VP8X" {
            if chunk.len != 10 {
                return Err(Error::Malformed("VP8X size"));
            }
            let flags = read_exact_array::<1, _>(source, offset + 8)?[0];
            if flags & (VP8X_FLAG_EXIF | VP8X_FLAG_XMP) != 0 {
                return Err(Error::Malformed("remaining WebP VP8X metadata flag"));
            }
        } else if &chunk.kind == b"ANMF" {
            verify_webp_anmf_subchunks(source, offset + 8, chunk.len)?;
        } else if &chunk.kind == b"ICCP" {
            validate_webp_iccp_chunk(source, offset + 8, chunk.len)?;
        }
        offset += chunk.total;
    }
    Ok(())
}

fn verify_webp_anmf_subchunks<R: Read + Seek>(
    source: &mut R,
    payload_offset: u64,
    payload_len: u64,
) -> Result<(), Error> {
    if payload_len < 16 {
        return Err(Error::Malformed("WebP ANMF header"));
    }
    let mut sub_offset = payload_offset + 16;
    let sub_end = payload_offset + payload_len;
    let mut saw_bitstream = false;
    while sub_offset < sub_end {
        let sub = read_webp_chunk_header(source, sub_offset, sub_end)?;
        if !matches!(&sub.kind, b"ALPH" | b"VP8 " | b"VP8L") {
            return Err(Error::Malformed("disallowed WebP ANMF subchunk"));
        }
        saw_bitstream |= matches!(&sub.kind, b"VP8 " | b"VP8L");
        sub_offset += sub.total;
    }
    if !saw_bitstream {
        return Err(Error::Malformed("empty WebP ANMF frame"));
    }
    Ok(())
}

fn has_issue_in_ranges(metadata: &Metadata, ranges: &[(u64, u64)]) -> bool {
    metadata
        .issues
        .iter()
        .any(|issue| ranges.iter().any(|&(s, e)| (s..e).contains(&issue.offset)))
}

fn has_prefix<const N: usize, R: Read + Seek>(
    input: &mut R,
    offset: u64,
    payload_len: usize,
    prefix: [u8; N],
) -> Result<bool, Error> {
    Ok(payload_len >= N && read_exact_array::<N, _>(input, offset)? == prefix)
}

fn read_exact_array<const N: usize, R: Read + Seek>(
    input: &mut R,
    offset: u64,
) -> Result<[u8; N], Error> {
    input.seek(SeekFrom::Start(offset))?;
    let mut bytes = [0u8; N];
    input.read_exact(&mut bytes)?;
    Ok(bytes)
}

fn copy_range<R: Read + Seek, W: Write>(
    input: &mut R,
    output: &mut W,
    offset: u64,
    mut remaining: u64,
    buf: &mut [u8],
) -> Result<(), Error> {
    input.seek(SeekFrom::Start(offset))?;
    while remaining > 0 {
        let want = remaining.min(buf.len() as u64) as usize;
        input.read_exact(&mut buf[..want])?;
        output.write_all(&buf[..want])?;
        remaining -= want as u64;
    }
    Ok(())
}
