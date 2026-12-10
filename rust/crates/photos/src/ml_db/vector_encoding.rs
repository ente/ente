use ente_vecdb::quantize_i8;

use super::{Error, Result};

const EVECTOR_VALUES_PACKED_KEY: u32 = 0x0A;
const EVECTOR_VALUES_FIXED64_KEY: u32 = 0x09;
const MAX_GROUP_DEPTH: usize = 100;
const VECTOR_MARKER: u8 = 0x00;
const FLOAT32_VECTOR: u8 = 0x01;
const INT8_VECTOR: u8 = 0x02;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VectorPrecision {
    Int8,
    Float32,
}

pub(crate) fn encode_vector(values: &[f32], precision: VectorPrecision) -> Vec<u8> {
    if values.is_empty() {
        return Vec::new();
    }
    match precision {
        VectorPrecision::Float32 => {
            let mut bytes = Vec::with_capacity(2 + values.len() * 4);
            bytes.extend([VECTOR_MARKER, FLOAT32_VECTOR]);
            bytes.extend(values.iter().flat_map(|value| value.to_le_bytes()));
            bytes
        }
        VectorPrecision::Int8 => {
            let (scale, codes) = quantize_i8(values);
            let mut bytes = Vec::with_capacity(6 + codes.len());
            bytes.extend([VECTOR_MARKER, INT8_VECTOR]);
            bytes.extend(scale.to_le_bytes());
            bytes.extend(codes.into_iter().map(|code| code.to_le_bytes()[0]));
            bytes
        }
    }
}

pub(crate) fn decode_vector(bytes: &[u8]) -> Result<Vec<f32>> {
    match bytes {
        [] => Ok(Vec::new()),
        [VECTOR_MARKER, FLOAT32_VECTOR, values @ ..] if values.len().is_multiple_of(4) => {
            Ok(decode_f32(values))
        }
        [VECTOR_MARKER, INT8_VECTOR, s0, s1, s2, s3, codes @ ..] => {
            let scale = f32::from_le_bytes([*s0, *s1, *s2, *s3]);
            Ok(codes
                .iter()
                .map(|&code| f32::from(i8::from_le_bytes([code])) * scale)
                .collect())
        }
        [VECTOR_MARKER, ..] => Err(malformed_vector()),
        _ => Ok(decode_evector(bytes)?
            .into_iter()
            .map(|value| value as f32)
            .collect()),
    }
}

pub(crate) fn has_precision(bytes: &[u8], precision: VectorPrecision) -> bool {
    match bytes {
        [] => true,
        [VECTOR_MARKER, format, ..] => *format == format_of(precision),
        _ => false,
    }
}

pub(crate) fn encode_clip_vector(values: &[f32], precision: VectorPrecision) -> Vec<u8> {
    match precision {
        VectorPrecision::Float32 => encode_f32(values.iter().copied()),
        VectorPrecision::Int8 => encode_vector(values, precision),
    }
}

pub(crate) fn decode_clip_vector(bytes: &[u8]) -> Result<Vec<f32>> {
    if is_raw_float32(bytes) {
        Ok(decode_f32(bytes))
    } else {
        decode_vector(bytes)
    }
}

pub(crate) fn clip_has_precision(bytes: &[u8], precision: VectorPrecision) -> bool {
    if is_raw_float32(bytes) {
        bytes.is_empty() || precision == VectorPrecision::Float32
    } else {
        has_precision(bytes, precision)
    }
}

fn is_raw_float32(bytes: &[u8]) -> bool {
    bytes.len().is_multiple_of(4)
}

fn format_of(precision: VectorPrecision) -> u8 {
    match precision {
        VectorPrecision::Float32 => FLOAT32_VECTOR,
        VectorPrecision::Int8 => INT8_VECTOR,
    }
}

#[cfg(test)]
pub(crate) fn encode_evector(values: &[f64]) -> Vec<u8> {
    if values.is_empty() {
        return Vec::new();
    }
    let mut bytes = Vec::with_capacity(values.len() * 8 + 10);
    bytes.push(EVECTOR_VALUES_PACKED_KEY as u8);
    push_varint(&mut bytes, (values.len() * 8) as u64);
    for value in values {
        bytes.extend_from_slice(&value.to_le_bytes());
    }
    bytes
}

pub(crate) fn decode_evector(bytes: &[u8]) -> Result<Vec<f64>> {
    let mut values = Vec::new();
    let mut offset = 0;
    while offset < bytes.len() {
        let key = read_key(bytes, &mut offset)?;
        match key {
            EVECTOR_VALUES_PACKED_KEY => {
                let length = read_length(bytes, &mut offset)?;
                if length % 8 != 0 {
                    return Err(malformed());
                }
                values.extend(
                    bytes[offset..offset + length]
                        .as_chunks::<8>()
                        .0
                        .iter()
                        .map(|chunk| f64::from_le_bytes(*chunk)),
                );
                offset += length;
            }
            EVECTOR_VALUES_FIXED64_KEY => {
                let end = advance(bytes, &mut offset, 8)?;
                values.push(f64_from_le(&bytes[end - 8..end]));
            }
            _ if key >> 3 == 1 => return Err(malformed()),
            _ => skip_field(key, bytes, &mut offset, MAX_GROUP_DEPTH)?,
        }
    }
    Ok(values)
}

pub(crate) fn encode_f32(values: impl IntoIterator<Item = f32>) -> Vec<u8> {
    values.into_iter().flat_map(f32::to_le_bytes).collect()
}

pub(crate) fn decode_f32(bytes: &[u8]) -> Vec<f32> {
    bytes
        .as_chunks::<4>()
        .0
        .iter()
        .map(|chunk| f32::from_le_bytes(*chunk))
        .collect()
}

fn f64_from_le(chunk: &[u8]) -> f64 {
    let mut buffer = [0u8; 8];
    buffer.copy_from_slice(chunk);
    f64::from_le_bytes(buffer)
}

#[cfg(test)]
fn push_varint(bytes: &mut Vec<u8>, mut value: u64) {
    while value >= 0x80 {
        bytes.push((value as u8) | 0x80);
        value >>= 7;
    }
    bytes.push(value as u8);
}

fn read_key(bytes: &[u8], offset: &mut usize) -> Result<u32> {
    let key = u32::try_from(read_varint(bytes, offset)?).map_err(|_| malformed())?;
    if key >> 3 == 0 || key & 7 > 5 {
        return Err(malformed());
    }
    Ok(key)
}

fn skip_field(key: u32, bytes: &[u8], offset: &mut usize, remaining_depth: usize) -> Result<()> {
    if remaining_depth == 0 {
        return Err(malformed());
    }
    match key & 7 {
        0 => {
            read_varint(bytes, offset)?;
        }
        1 => {
            advance(bytes, offset, 8)?;
        }
        2 => {
            let length = read_length(bytes, offset)?;
            *offset += length;
        }
        3 => loop {
            let inner_key = read_key(bytes, offset)?;
            if inner_key & 7 == 4 {
                if inner_key >> 3 != key >> 3 {
                    return Err(malformed());
                }
                break;
            }
            skip_field(inner_key, bytes, offset, remaining_depth - 1)?;
        },
        5 => {
            advance(bytes, offset, 4)?;
        }
        _ => return Err(malformed()),
    }
    Ok(())
}

fn read_varint(bytes: &[u8], offset: &mut usize) -> Result<u64> {
    let mut value = 0u64;
    for shift in (0..64).step_by(7) {
        let byte = *bytes.get(*offset).ok_or_else(malformed)?;
        *offset += 1;
        if shift == 63 && byte > 1 {
            return Err(malformed());
        }
        value |= u64::from(byte & 0x7F) << shift;
        if byte & 0x80 == 0 {
            return Ok(value);
        }
    }
    Err(malformed())
}

fn read_length(bytes: &[u8], offset: &mut usize) -> Result<usize> {
    let length = usize::try_from(read_varint(bytes, offset)?).map_err(|_| malformed())?;
    if bytes.len() - *offset < length {
        return Err(malformed());
    }
    Ok(length)
}

fn advance(bytes: &[u8], offset: &mut usize, count: usize) -> Result<usize> {
    if bytes.len() - *offset < count {
        return Err(malformed());
    }
    *offset += count;
    Ok(*offset)
}

fn malformed() -> Error {
    Error::Invalid("malformed EVector bytes".to_string())
}

fn malformed_vector() -> Error {
    Error::Invalid("malformed vector bytes".to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ml_db::CLIP_EMBEDDING_DIMENSIONS;

    #[test]
    fn evector_matches_protobuf_packed_encoding() {
        let bytes = encode_evector(&[1.0, 2.0]);
        assert_eq!(
            bytes,
            [
                0x0A, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF0, 0x3F, 0x00, 0x00, 0x00, 0x00,
                0x00, 0x00, 0x00, 0x40
            ]
        );
        assert_eq!(decode_evector(&bytes).unwrap(), vec![1.0, 2.0]);
    }

    #[test]
    fn empty_evector_is_zero_bytes() {
        assert!(encode_evector(&[]).is_empty());
        assert!(decode_evector(&[]).unwrap().is_empty());
    }

    #[test]
    fn evector_round_trips_long_vectors() {
        let values: Vec<f64> = (0..192).map(|i| i as f64 * 0.25 - 3.0).collect();
        let bytes = encode_evector(&values);
        assert_eq!(bytes[0], 0x0A);
        assert_eq!(&bytes[1..3], &[0x80, 0x0C]);
        assert_eq!(decode_evector(&bytes).unwrap(), values);
    }

    #[test]
    fn evector_accepts_unpacked_and_unknown_fields() {
        let mut bytes = vec![0x09];
        bytes.extend_from_slice(&3.5f64.to_le_bytes());
        bytes.extend_from_slice(&[0x10, 0x05]);
        bytes.extend_from_slice(&[0x1A, 0x02, 0xAA, 0xBB]);
        bytes.extend_from_slice(&[0x25, 1, 2, 3, 4]);
        bytes.extend_from_slice(&[0x09]);
        bytes.extend_from_slice(&(-1.0f64).to_le_bytes());
        assert_eq!(decode_evector(&bytes).unwrap(), vec![3.5, -1.0]);
    }

    #[test]
    fn evector_rejects_truncated_bytes() {
        assert!(decode_evector(&[0x0A, 0x10, 0x00]).is_err());
        assert!(decode_evector(&[0x0A, 0x04, 0, 0, 0, 0]).is_err());
        assert!(decode_evector(&[0x0F]).is_err());
        for bytes in [
            &[0x09, 0, 0, 0, 0, 0, 0, 0][..],
            &[0x10],
            &[0x11, 0, 0, 0, 0, 0, 0, 0],
            &[0x12, 2, 0],
            &[0x15, 0, 0, 0],
        ] {
            assert!(decode_evector(bytes).is_err(), "{bytes:?}");
        }
    }

    #[test]
    fn evector_concatenates_packed_and_unpacked_values() {
        let mut bytes = encode_evector(&[1.0, 2.0]);
        bytes.extend([0x10, 0x05, 0x09]);
        bytes.extend(3.0f64.to_le_bytes());
        bytes.extend([0x0A, 0]);
        bytes.extend(encode_evector(&[4.0, 5.0]));
        assert_eq!(decode_evector(&bytes).unwrap(), [1.0, 2.0, 3.0, 4.0, 5.0]);
    }

    #[test]
    fn evector_preserves_float_bits() {
        let bits = [
            0,
            1,
            0x8000_0000_0000_0000,
            0x7FF0_0000_0000_0000,
            0xFFF0_0000_0000_0000,
            0x7FF8_0000_0000_0042,
        ];
        let values: Vec<f64> = bits.into_iter().map(f64::from_bits).collect();
        let decoded = decode_evector(&encode_evector(&values)).unwrap();
        assert_eq!(
            decoded.into_iter().map(f64::to_bits).collect::<Vec<_>>(),
            bits
        );
    }

    #[test]
    fn evector_rejects_invalid_keys() {
        for bytes in [
            &[0, 0][..],
            &[0x02, 0],
            &[0x16],
            &[0x17],
            &[0x80, 0x80, 0x80, 0x80, 0x10, 0],
        ] {
            assert!(decode_evector(bytes).is_err(), "{bytes:?}");
        }
        assert!(
            decode_evector(&[0xF8, 0xFF, 0xFF, 0xFF, 0x0F, 0])
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn evector_rejects_incorrect_value_wire_types() {
        for bytes in [&[0x08, 0][..], &[0x0B, 0x0C], &[0x0C], &[0x0D, 0, 0, 0, 0]] {
            assert!(decode_evector(bytes).is_err(), "{bytes:?}");
        }
    }

    #[test]
    fn evector_checks_varint_limits() {
        let mut maximum = vec![0x10];
        maximum.extend([0xFF; 9]);
        maximum.push(1);
        assert!(decode_evector(&maximum).unwrap().is_empty());

        let mut overflowing = vec![0x80; 9];
        overflowing.push(2);
        for invalid in [vec![0x80; 9], vec![0x80; 10], overflowing] {
            for prefix in [&[][..], &[0x0A][..], &[0x10][..], &[0x12][..]] {
                let mut bytes = prefix.to_vec();
                bytes.extend(&invalid);
                assert!(decode_evector(&bytes).is_err(), "{bytes:?}");
            }
        }

        for key in [0x0A, 0x12] {
            maximum[0] = key;
            assert!(decode_evector(&maximum).is_err());
        }
    }

    #[test]
    fn evector_skips_nested_unknown_groups() {
        let mut bytes = encode_evector(&[1.0]);
        bytes.extend([0x13, 0x09]);
        bytes.extend(99.0f64.to_le_bytes());
        bytes.extend([0x1B, 0x08, 1, 0x25, 1, 2, 3, 4, 0x29]);
        bytes.extend([0; 8]);
        bytes.extend([0x32, 2, 0xAA, 0xBB, 0x1C, 0x14]);
        bytes.extend(encode_evector(&[2.0]));
        assert_eq!(decode_evector(&bytes).unwrap(), [1.0, 2.0]);
    }

    #[test]
    fn evector_rejects_invalid_groups() {
        for bytes in [
            &[0x14][..],
            &[0x13],
            &[0x13, 0x1C],
            &[0x13, 0x1B, 0x14, 0x1C],
            &[0x13, 0x10, 0, 0x14, 0x14],
            &[0x13, 0, 0, 0x14],
        ] {
            assert!(decode_evector(bytes).is_err(), "{bytes:?}");
        }
    }

    #[test]
    fn evector_limits_group_nesting() {
        let nested = |depth, with_value| {
            let mut bytes = vec![0x13; depth];
            if with_value {
                bytes.extend([0x10, 0]);
            }
            bytes.extend(vec![0x14; depth]);
            bytes
        };
        assert!(decode_evector(&nested(99, true)).unwrap().is_empty());
        assert!(decode_evector(&nested(100, false)).unwrap().is_empty());
        assert!(decode_evector(&nested(100, true)).is_err());
        assert!(decode_evector(&nested(101, false)).is_err());
    }

    #[test]
    fn float32_vectors_round_trip_exactly() {
        let values = [0.5f32, -2.25, 1e-7, 3.0];
        let bytes = encode_vector(&values, VectorPrecision::Float32);
        assert_eq!(bytes[..2], [0x00, 0x01]);
        assert_eq!(bytes.len(), 2 + 4 * values.len());
        assert_eq!(decode_vector(&bytes).unwrap(), values);
        assert!(has_precision(&bytes, VectorPrecision::Float32));
        assert!(!has_precision(&bytes, VectorPrecision::Int8));
    }

    #[test]
    fn int8_vectors_decode_to_the_vecdb_quantization() {
        let values: Vec<f32> = (0..192).map(|i| (i as f32 * 0.37).sin()).collect();
        let bytes = encode_vector(&values, VectorPrecision::Int8);
        assert_eq!(bytes[..2], [0x00, 0x02]);
        assert_eq!(bytes.len(), 6 + values.len());
        let (scale, codes) = quantize_i8(&values);
        let expected: Vec<f32> = codes.iter().map(|code| f32::from(*code) * scale).collect();
        let decoded = decode_vector(&bytes).unwrap();
        assert_eq!(decoded, expected);
        assert_eq!(quantize_i8(&decoded), (scale, codes));
        assert!(has_precision(&bytes, VectorPrecision::Int8));
        assert!(!has_precision(&bytes, VectorPrecision::Float32));
    }

    #[test]
    fn empty_vectors_stay_empty_in_every_precision() {
        for precision in [VectorPrecision::Int8, VectorPrecision::Float32] {
            assert!(encode_vector(&[], precision).is_empty());
            assert!(encode_clip_vector(&[], precision).is_empty());
            assert!(has_precision(&[], precision));
            assert!(clip_has_precision(&[], precision));
        }
        assert!(decode_vector(&[]).unwrap().is_empty());
        assert!(decode_clip_vector(&[]).unwrap().is_empty());
    }

    #[test]
    fn legacy_float64_vectors_still_decode_and_need_a_rewrite() {
        let bytes = encode_evector(&[1.0, -0.5]);
        assert_eq!(decode_vector(&bytes).unwrap(), [1.0, -0.5]);
        assert!(!has_precision(&bytes, VectorPrecision::Float32));
        assert!(!has_precision(&bytes, VectorPrecision::Int8));
    }

    #[test]
    fn marked_vectors_with_unknown_or_truncated_bodies_are_rejected() {
        for bytes in [
            &[0x00][..],
            &[0x00, 0x03, 1, 2, 3, 4],
            &[0x00, 0x01, 1, 2, 3],
            &[0x00, 0x02, 1, 2, 3],
        ] {
            assert!(decode_vector(bytes).is_err(), "{bytes:?}");
        }
    }

    #[test]
    fn clip_vectors_keep_the_raw_float32_layout_and_accept_int8() {
        let values: Vec<f32> = (0..CLIP_EMBEDDING_DIMENSIONS)
            .map(|i| (i as f32 * 0.11).cos())
            .collect();
        let raw = encode_clip_vector(&values, VectorPrecision::Float32);
        assert_eq!(raw, encode_f32(values.iter().copied()));
        assert_eq!(decode_clip_vector(&raw).unwrap(), values);
        assert!(clip_has_precision(&raw, VectorPrecision::Float32));
        assert!(!clip_has_precision(&raw, VectorPrecision::Int8));

        let quantized = encode_clip_vector(&values, VectorPrecision::Int8);
        assert_eq!(quantized.len(), 6 + CLIP_EMBEDDING_DIMENSIONS);
        assert_eq!(
            decode_clip_vector(&quantized).unwrap(),
            decode_vector(&quantized).unwrap()
        );
        assert!(clip_has_precision(&quantized, VectorPrecision::Int8));
        assert!(!clip_has_precision(&quantized, VectorPrecision::Float32));
    }

    #[test]
    fn f32_matches_little_endian_layout() {
        assert_eq!(encode_f32([1.0f32]), [0x00, 0x00, 0x80, 0x3F]);
        assert_eq!(decode_f32(&[0x00, 0x00, 0x80, 0x3F]), vec![1.0f32]);
        assert!(encode_f32([]).is_empty());
        assert!(decode_f32(&[]).is_empty());
    }

    #[test]
    fn f32_round_trips_and_ignores_trailing_bytes() {
        let values = vec![0.5f32, -2.25, 1e-7];
        let mut bytes = encode_f32(values.iter().copied());
        assert_eq!(decode_f32(&bytes), values);
        bytes.push(0xFF);
        assert_eq!(decode_f32(&bytes), values);
    }
}
