use crate::read::{Error, Limits, be16, be32, le32};
use crate::{Format, Ifd, Metadata, Mode};
use std::io::{Read, Seek, SeekFrom, Write};

const XMP_HEADER: &[u8] = b"http://ns.adobe.com/xap/1.0/\0";
const EXTENDED_XMP_HEADER: &[u8] = b"http://ns.adobe.com/xmp/extension/\0";
const EXIF_HEADER: &[u8] = b"Exif\0\0";
const ICC_HEADER: &[u8] = b"ICC_PROFILE\0";
const COPY_BUF_SIZE: usize = 64 * 1024;
const VP8X_FLAG_EXIF: u8 = 0x08;
const VP8X_FLAG_XMP: u8 = 0x04;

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

pub fn strip<R: Read + Seek, W: Write>(
    input: &mut R,
    output: &mut W,
) -> Result<StripReport, Error> {
    let format = detect_supported_format(input)?;
    input.seek(SeekFrom::Start(0))?;
    match format {
        Format::Jpeg => strip_jpeg(input, output),
        Format::Png => strip_png(input, output),
        Format::Webp => strip_webp(input, output),
        _ => Err(Error::Unsupported("format")),
    }
}

pub fn verify_clean<R: Read + Seek>(source: &mut R) -> Result<(), Error> {
    let format = detect_supported_format(source)?;
    source.seek(SeekFrom::Start(0))?;
    let metadata = crate::read(source, Mode::Details, Limits::default())?;
    verify_metadata_clean(&metadata)?;
    source.seek(SeekFrom::Start(0))?;
    match format {
        Format::Jpeg => verify_jpeg_container(source),
        Format::Png => verify_png_container(source),
        Format::Webp => verify_webp_container(source),
        _ => Err(Error::Unsupported("format")),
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

fn detect_supported_format<R: Read + Seek>(source: &mut R) -> Result<Format, Error> {
    let len = source.seek(SeekFrom::End(0))?;
    source.seek(SeekFrom::Start(0))?;
    let mut header = [0u8; 12];
    let n = (len as usize).min(header.len());
    source.read_exact(&mut header[..n])?;
    let header = &header[..n];
    if header.starts_with(b"\xff\xd8") {
        Ok(Format::Jpeg)
    } else if header.starts_with(b"\x89PNG\r\n\x1a\n") {
        Ok(Format::Png)
    } else if header.starts_with(b"RIFF") && header.get(8..12) == Some(b"WEBP") {
        Ok(Format::Webp)
    } else {
        Err(Error::Unsupported("format"))
    }
}

// --- JPEG ---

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
) -> Result<StripReport, Error> {
    let total_len = input.seek(SeekFrom::End(0))?;
    input.seek(SeekFrom::Start(0))?;
    let metadata = crate::read(input, Mode::Details, Limits::default())?;
    let layout = scan_jpeg(input, total_len)?;

    let orientation = metadata.orientation().filter(|o| (2..=8).contains(o));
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
                                if let Some(exif) = pending_exif.take() {
                                    output.write_all(&exif)?;
                                }
                            }
                        }
                    }
                    0xe1 => {
                        let prefix = read_exact_vec(
                            input,
                            payload_offset,
                            payload_len.min(EXTENDED_XMP_HEADER.len()),
                        )?;
                        if prefix.starts_with(EXIF_HEADER) {
                            report.exif_removed = true;
                        } else if prefix.starts_with(XMP_HEADER)
                            || prefix.starts_with(EXTENDED_XMP_HEADER)
                        {
                            report.xmp_removed = true;
                        }
                    }
                    0xe2 => {
                        let prefix = read_exact_vec(
                            input,
                            payload_offset,
                            payload_len.min(ICC_HEADER.len()),
                        )?;
                        if prefix == ICC_HEADER {
                            if let Some(exif) = pending_exif.take() {
                                output.write_all(&exif)?;
                            }
                            copy_range(input, output, seg_start, seg_total, &mut buf)?;
                        }
                    }
                    0xeb => {
                        report.jumbf_removed = true;
                    }
                    0xed => {
                        report.iptc_or_photoshop_removed = true;
                    }
                    0xee => {
                        let prefix = read_exact_vec(input, payload_offset, payload_len.min(5))?;
                        if prefix == b"Adobe" {
                            if let Some(exif) = pending_exif.take() {
                                output.write_all(&exif)?;
                            }
                            copy_range(input, output, seg_start, seg_total, &mut buf)?;
                        }
                    }
                    0xfe => {
                        report.comment_removed = true;
                    }
                    0xe3..=0xea | 0xec | 0xef => {}
                    _ => {
                        if let Some(exif) = pending_exif.take() {
                            output.write_all(&exif)?;
                        }
                        copy_range(input, output, seg_start, seg_total, &mut buf)?;
                    }
                }
            }
            JpegPiece::Scan { offset, len } | JpegPiece::RawSlice { offset, len } => {
                if let Some(exif) = pending_exif.take() {
                    output.write_all(&exif)?;
                }
                copy_range(input, output, offset, len, &mut buf)?;
            }
        }
    }

    if let Some(exif) = pending_exif.take() {
        output.write_all(&exif)?;
    }
    output.write_all(&[0xff, 0xd9])?;

    Ok(report)
}

fn scan_jpeg<R: Read + Seek>(input: &mut R, end: u64) -> Result<JpegLayout, Error> {
    if end < 4 {
        return Err(Error::Malformed("JPEG too small"));
    }
    let soi = read_exact_array::<2, _>(input, 0)?;
    if soi != [0xff, 0xd8] {
        return Err(Error::Malformed("JPEG SOI"));
    }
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
        } else if marker_start + 4 == payload_offset {
            pieces.push(JpegPiece::Segment {
                marker,
                payload_offset,
                payload_len,
            });
        } else {
            // Multiple 0xFF fill bytes before marker: normalize non-metadata coding segments via RawSlice.
            if matches!(marker, 0xe0..=0xef | 0xfe) {
                return Err(Error::Malformed("padded JPEG metadata marker"));
            }
            pieces.push(JpegPiece::RawSlice {
                offset: marker_start,
                len: offset - marker_start,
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
        let want = ((end - pos) as usize).min(buf.len());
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

fn build_minimal_jpeg_exif(orientation: u32) -> Vec<u8> {
    let mut seg = Vec::with_capacity(36);
    seg.extend_from_slice(&[0xff, 0xe1]);
    seg.extend_from_slice(&34u16.to_be_bytes());
    seg.extend_from_slice(EXIF_HEADER);
    seg.extend_from_slice(b"II*\0\x08\0\0\0");
    seg.extend_from_slice(&1u16.to_le_bytes());
    seg.extend_from_slice(&0x0112u16.to_le_bytes());
    seg.extend_from_slice(&3u16.to_le_bytes());
    seg.extend_from_slice(&1u32.to_le_bytes());
    seg.extend_from_slice(&(orientation as u16).to_le_bytes());
    seg.extend_from_slice(&0u16.to_le_bytes());
    seg.extend_from_slice(&0u32.to_le_bytes());
    seg
}

fn verify_jpeg_container<R: Read + Seek>(source: &mut R) -> Result<(), Error> {
    let total_len = source.seek(SeekFrom::End(0))?;
    let layout = scan_jpeg(source, total_len)?;
    if layout.eoi_end != total_len {
        return Err(Error::Malformed("trailing bytes after JPEG EOI"));
    }

    let mut saw_sos = false;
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
                let prefix =
                    read_exact_vec(source, payload_offset, payload_len.min(EXIF_HEADER.len()))?;
                if prefix != EXIF_HEADER {
                    return Err(Error::Malformed("remaining APP1 metadata"));
                }
            }
            0xe2 => {
                let prefix =
                    read_exact_vec(source, payload_offset, payload_len.min(ICC_HEADER.len()))?;
                if prefix != ICC_HEADER {
                    return Err(Error::Malformed("remaining APP2 metadata"));
                }
            }
            0xee => {
                let prefix = read_exact_vec(source, payload_offset, payload_len.min(5))?;
                if prefix != b"Adobe" {
                    return Err(Error::Malformed("remaining APP14 metadata"));
                }
            }
            0xe3..=0xea | 0xec | 0xef => {
                return Err(Error::Malformed("remaining APP metadata"));
            }
            _ => {}
        }
    }

    Ok(())
}

// --- PNG ---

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

fn strip_png<R: Read + Seek, W: Write>(
    input: &mut R,
    output: &mut W,
) -> Result<StripReport, Error> {
    let total_len = input.seek(SeekFrom::End(0))?;
    input.seek(SeekFrom::Start(0))?;
    let metadata = crate::read(input, Mode::Details, Limits::default())?;
    if metadata.orientation().is_some_and(|o| o != 1) {
        return Err(Error::Unsupported("PNG EXIF orientation"));
    }

    let mut report = StripReport {
        format: Format::Png,
        ..StripReport::default()
    };

    let sig = read_exact_array::<8, _>(input, 0)?;
    if &sig != b"\x89PNG\r\n\x1a\n" {
        return Err(Error::Malformed("PNG signature"));
    }

    let mut offset = 8u64;
    let mut chunks = Vec::new();
    let mut saw_ihdr = false;
    let mut saw_iend = false;
    let mut exif_ranges = Vec::new();

    while offset < total_len {
        if total_len - offset < 12 {
            return Err(Error::Malformed("PNG chunk header"));
        }
        let header = read_exact_array::<8, _>(input, offset)?;
        let len = u64::from(be32(&header));
        let kind = [header[4], header[5], header[6], header[7]];
        let chunk_total = len
            .checked_add(12)
            .ok_or(Error::Malformed("PNG chunk size"))?;
        if chunk_total > total_len - offset {
            return Err(Error::Malformed("PNG chunk length"));
        }
        match &kind {
            b"IHDR" => {
                if offset != 8 || len != 13 {
                    return Err(Error::Malformed("PNG IHDR"));
                }
                saw_ihdr = true;
                chunks.push((offset, chunk_total));
            }
            b"eXIf" => {
                exif_ranges.push((offset, offset + chunk_total));
                report.exif_removed = true;
            }
            b"tEXt" | b"zTXt" | b"iTXt" | b"tIME" => {
                report.png_text_or_time_removed = true;
            }
            b"caBX" => {
                report.jumbf_removed = true;
            }
            b"IEND" => {
                if len != 0 || !saw_ihdr {
                    return Err(Error::Malformed("PNG IEND"));
                }
                chunks.push((offset, chunk_total));
                saw_iend = true;
                break;
            }
            _ if is_allowed_png_chunk(kind) => {
                chunks.push((offset, chunk_total));
            }
            _ => {}
        }
        offset += chunk_total;
    }

    if !saw_ihdr || !saw_iend {
        return Err(Error::Malformed("incomplete PNG"));
    }
    if metadata.issues.iter().any(|issue| {
        exif_ranges
            .iter()
            .any(|&(s, e)| (s..e).contains(&issue.offset))
    }) {
        return Err(Error::Malformed("unparseable PNG EXIF"));
    }

    output.write_all(&sig)?;
    let mut buf = vec![0u8; COPY_BUF_SIZE];
    for (chunk_offset, chunk_total) in chunks {
        copy_range(input, output, chunk_offset, chunk_total, &mut buf)?;
    }
    Ok(report)
}

fn verify_png_container<R: Read + Seek>(source: &mut R) -> Result<(), Error> {
    let total_len = source.seek(SeekFrom::End(0))?;
    let sig = read_exact_array::<8, _>(source, 0)?;
    if &sig != b"\x89PNG\r\n\x1a\n" {
        return Err(Error::Malformed("PNG signature"));
    }
    let mut offset = 8u64;
    let mut saw_iend = false;
    while offset < total_len {
        if total_len - offset < 12 {
            return Err(Error::Malformed("PNG chunk header"));
        }
        let header = read_exact_array::<8, _>(source, offset)?;
        let len = u64::from(be32(&header));
        let kind = [header[4], header[5], header[6], header[7]];
        let chunk_total = len
            .checked_add(12)
            .ok_or(Error::Malformed("PNG chunk size"))?;
        if chunk_total > total_len - offset {
            return Err(Error::Malformed("PNG chunk length"));
        }
        if !is_allowed_png_chunk(kind) {
            return Err(Error::Malformed("disallowed PNG chunk"));
        }
        offset += chunk_total;
        if &kind == b"IEND" {
            saw_iend = true;
            break;
        }
    }
    if !saw_iend || offset != total_len {
        return Err(Error::Malformed("PNG trailing data or missing IEND"));
    }
    Ok(())
}

// --- WebP ---

fn is_allowed_webp_chunk(kind: [u8; 4]) -> bool {
    matches!(
        &kind,
        b"VP8 " | b"VP8L" | b"VP8X" | b"ALPH" | b"ANIM" | b"ANMF" | b"ICCP"
    )
}

fn strip_webp<R: Read + Seek, W: Write>(
    input: &mut R,
    output: &mut W,
) -> Result<StripReport, Error> {
    let total_len = input.seek(SeekFrom::End(0))?;
    input.seek(SeekFrom::Start(0))?;
    let metadata = crate::read(input, Mode::Details, Limits::default())?;
    if metadata.orientation().is_some_and(|o| o != 1) {
        return Err(Error::Unsupported("WebP EXIF orientation"));
    }

    let mut report = StripReport {
        format: Format::Webp,
        ..StripReport::default()
    };

    let header = read_exact_array::<12, _>(input, 0)?;
    if &header[0..4] != b"RIFF" || &header[8..12] != b"WEBP" {
        return Err(Error::Malformed("WebP header"));
    }
    let riff_end = u64::from(le32(&header[4..8])) + 8;
    if riff_end < 12 || riff_end > total_len {
        return Err(Error::Malformed("RIFF size"));
    }

    enum WebpChunk {
        Vp8x([u8; 10]),
        Copy { offset: u64, total: u64 },
    }

    let mut chunks = Vec::new();
    let mut body_size = 4u64; // "WEBP"
    let mut offset = 12u64;
    let mut exif_ranges = Vec::new();

    while offset < riff_end {
        if riff_end - offset < 8 {
            return Err(Error::Malformed("WebP chunk header"));
        }
        let ch = read_exact_array::<8, _>(input, offset)?;
        let kind = [ch[0], ch[1], ch[2], ch[3]];
        let len = u64::from(le32(&ch[4..8]));
        let total = 8u64
            .checked_add(len)
            .and_then(|v| v.checked_add(len & 1))
            .ok_or(Error::Malformed("WebP chunk size"))?;
        if total > riff_end - offset {
            return Err(Error::Malformed("WebP chunk length"));
        }
        match &kind {
            b"EXIF" => {
                exif_ranges.push((offset, offset + total));
                report.exif_removed = true;
            }
            b"XMP " => {
                report.xmp_removed = true;
            }
            b"C2PA" => {
                report.jumbf_removed = true;
            }
            b"VP8X" => {
                if len != 10 {
                    return Err(Error::Malformed("VP8X size"));
                }
                let mut data = read_exact_array::<10, _>(input, offset + 8)?;
                data[0] &= !(VP8X_FLAG_EXIF | VP8X_FLAG_XMP);
                chunks.push(WebpChunk::Vp8x(data));
                body_size = body_size.checked_add(18).ok_or(Error::Limit("RIFF size"))?;
            }
            _ if is_allowed_webp_chunk(kind) => {
                chunks.push(WebpChunk::Copy { offset, total });
                body_size = body_size
                    .checked_add(total)
                    .ok_or(Error::Limit("RIFF size"))?;
            }
            _ => {}
        }
        offset += total;
    }

    if metadata.issues.iter().any(|issue| {
        exif_ranges
            .iter()
            .any(|&(s, e)| (s..e).contains(&issue.offset))
    }) {
        return Err(Error::Malformed("unparseable WebP EXIF"));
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

fn verify_webp_container<R: Read + Seek>(source: &mut R) -> Result<(), Error> {
    let total_len = source.seek(SeekFrom::End(0))?;
    let header = read_exact_array::<12, _>(source, 0)?;
    if &header[0..4] != b"RIFF" || &header[8..12] != b"WEBP" {
        return Err(Error::Malformed("WebP header"));
    }
    let riff_end = u64::from(le32(&header[4..8])) + 8;
    if riff_end != total_len {
        return Err(Error::Malformed("WebP RIFF size mismatch"));
    }
    let mut offset = 12u64;
    while offset < riff_end {
        if riff_end - offset < 8 {
            return Err(Error::Malformed("WebP chunk header"));
        }
        let ch = read_exact_array::<8, _>(source, offset)?;
        let kind = [ch[0], ch[1], ch[2], ch[3]];
        let len = u64::from(le32(&ch[4..8]));
        let total = 8u64
            .checked_add(len)
            .and_then(|v| v.checked_add(len & 1))
            .ok_or(Error::Malformed("WebP chunk size"))?;
        if total > riff_end - offset {
            return Err(Error::Malformed("WebP chunk length"));
        }
        if !is_allowed_webp_chunk(kind) {
            return Err(Error::Malformed("disallowed WebP chunk"));
        }
        if &kind == b"VP8X" {
            if len != 10 {
                return Err(Error::Malformed("VP8X size"));
            }
            let flags = read_exact_array::<1, _>(source, offset + 8)?[0];
            if flags & (VP8X_FLAG_EXIF | VP8X_FLAG_XMP) != 0 {
                return Err(Error::Malformed("remaining WebP VP8X metadata flag"));
            }
        }
        offset += total;
    }
    Ok(())
}

// --- IO helpers ---

fn read_exact_array<const N: usize, R: Read + Seek>(
    input: &mut R,
    offset: u64,
) -> Result<[u8; N], Error> {
    input.seek(SeekFrom::Start(offset))?;
    let mut bytes = [0u8; N];
    input.read_exact(&mut bytes)?;
    Ok(bytes)
}

fn read_exact_vec<R: Read + Seek>(
    input: &mut R,
    offset: u64,
    len: usize,
) -> Result<Vec<u8>, Error> {
    input.seek(SeekFrom::Start(offset))?;
    let mut bytes = vec![0u8; len];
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
        let want = (remaining as usize).min(buf.len());
        input.read_exact(&mut buf[..want])?;
        output.write_all(&buf[..want])?;
        remaining -= want as u64;
    }
    Ok(())
}
