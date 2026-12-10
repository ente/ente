use std::cell::OnceCell;

use half::prelude::HalfFloatVecExt;

pub(crate) struct PreparedF32Input {
    f32_data: Vec<f32>,
    f16_data: OnceCell<Vec<half::f16>>,
    nhwc_f32_data: OnceCell<([usize; 4], Vec<f32>)>,
    nhwc_f16_data: OnceCell<([usize; 4], Vec<half::f16>)>,
}

#[derive(Clone, Copy)]
pub(crate) enum BorrowedFloatTensor<'a> {
    F32(&'a [f32]),
    F16(&'a [half::f16]),
}

pub(crate) trait FloatTensorData: Copy {
    fn len(self) -> usize;
    fn value(self, index: usize) -> f32;
}

impl FloatTensorData for &[f32] {
    fn len(self) -> usize {
        <[f32]>::len(self)
    }

    #[inline]
    fn value(self, index: usize) -> f32 {
        self[index]
    }
}

impl FloatTensorData for &[half::f16] {
    fn len(self) -> usize {
        <[half::f16]>::len(self)
    }

    #[inline]
    fn value(self, index: usize) -> f32 {
        self[index].to_f32()
    }
}

impl PreparedF32Input {
    pub(crate) fn new(data: Vec<f32>) -> Self {
        Self {
            f32_data: data,
            f16_data: OnceCell::new(),
            nhwc_f32_data: OnceCell::new(),
            nhwc_f16_data: OnceCell::new(),
        }
    }

    pub(crate) fn f32_data(&self) -> &[f32] {
        &self.f32_data
    }

    pub(crate) fn f16_data(&self) -> &[half::f16] {
        self.f16_data
            .get_or_init(|| Vec::<half::f16>::from_f32_slice(&self.f32_data))
    }

    pub(crate) fn nchw_to_nhwc_f32(
        &self,
        n: usize,
        c: usize,
        h: usize,
        w: usize,
    ) -> Option<&[f32]> {
        let dims = [n, c, h, w];
        if let Some((cached_dims, data)) = self.nhwc_f32_data.get() {
            return (*cached_dims == dims).then_some(data.as_slice());
        }
        let transposed = transpose_nchw_to_nhwc_f32(&self.f32_data, n, c, h, w)?;
        let (cached_dims, data) = self.nhwc_f32_data.get_or_init(|| (dims, transposed));
        (*cached_dims == dims).then_some(data.as_slice())
    }

    pub(crate) fn nchw_to_nhwc_f16(
        &self,
        n: usize,
        c: usize,
        h: usize,
        w: usize,
    ) -> Option<&[half::f16]> {
        let dims = [n, c, h, w];
        if let Some((cached_dims, data)) = self.nhwc_f16_data.get() {
            return (*cached_dims == dims).then_some(data.as_slice());
        }
        let f32_nhwc = self.nchw_to_nhwc_f32(n, c, h, w)?;
        let converted = Vec::<half::f16>::from_f32_slice(f32_nhwc);
        let (cached_dims, data) = self.nhwc_f16_data.get_or_init(|| (dims, converted));
        (*cached_dims == dims).then_some(data.as_slice())
    }
}

pub(crate) fn transpose_nchw_to_nhwc_f32(
    src: &[f32],
    n: usize,
    c: usize,
    h: usize,
    w: usize,
) -> Option<Vec<f32>> {
    let hw = h.checked_mul(w)?;
    let chw = c.checked_mul(hw)?;
    let total = n.checked_mul(chw)?;
    if src.len() != total {
        return None;
    }
    let mut dst = vec![0.0f32; total];
    for batch in 0..n {
        let batch_src = &src[batch * chw..(batch + 1) * chw];
        let batch_dst = &mut dst[batch * chw..(batch + 1) * chw];
        for channel in 0..c {
            let plane = &batch_src[channel * hw..(channel + 1) * hw];
            for (pixel_idx, &value) in plane.iter().enumerate() {
                batch_dst[pixel_idx * c + channel] = value;
            }
        }
    }
    Some(dst)
}

#[derive(Clone, Copy)]
pub(crate) enum NamedInputData<'a> {
    F32(&'a [f32]),
    BoolScalar(bool),
}

#[derive(Clone, Copy)]
pub(crate) struct NamedInput<'a> {
    pub(crate) name: &'a str,
    pub(crate) shape: &'a [i64],
    pub(crate) data: NamedInputData<'a>,
}

impl<'a> NamedInput<'a> {
    pub(crate) fn f32(name: &'a str, shape: &'a [i64], values: &'a [f32]) -> Self {
        Self {
            name,
            shape,
            data: NamedInputData::F32(values),
        }
    }

    pub(crate) fn bool_scalar(name: &'a str, shape: &'a [i64], value: bool) -> Self {
        Self {
            name,
            shape,
            data: NamedInputData::BoolScalar(value),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::PreparedF32Input;

    #[test]
    fn transposes_nchw_to_nhwc_across_batches_and_formats() {
        let mut nchw = Vec::with_capacity(2 * 3 * 2 * 3);
        for batch in 0..2 {
            for channel in 0..3 {
                for y in 0..2 {
                    for x in 0..3 {
                        nchw.push((batch * 100 + channel * 10 + y * 3 + x) as f32);
                    }
                }
            }
        }
        let input = PreparedF32Input::new(nchw);
        let nhwc = input.nchw_to_nhwc_f32(2, 3, 2, 3).unwrap();
        assert_eq!(nhwc.len(), 2 * 2 * 3 * 3);
        for batch in 0..2 {
            for y in 0..2 {
                for x in 0..3 {
                    for channel in 0..3 {
                        let idx = ((batch * 2 + y) * 3 + x) * 3 + channel;
                        let expected = (batch * 100 + channel * 10 + y * 3 + x) as f32;
                        assert_eq!(nhwc[idx], expected);
                    }
                }
            }
        }

        let nhwc_f16 = input.nchw_to_nhwc_f16(2, 3, 2, 3).unwrap();
        for (a, b) in nhwc.iter().zip(nhwc_f16.iter()) {
            assert_eq!(b.to_f32(), *a);
        }

        assert!(input.nchw_to_nhwc_f32(1, 3, 2, 3).is_none());
        assert!(input.nchw_to_nhwc_f32(2, 3, 3, 2).is_none());
    }
}
