use std::cell::OnceCell;

use half::prelude::HalfFloatVecExt;

pub(crate) struct PreparedF32Input {
    f32_data: Vec<f32>,
    f16_data: OnceCell<Vec<half::f16>>,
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
        }
    }

    pub(crate) fn f32_data(&self) -> &[f32] {
        &self.f32_data
    }

    pub(crate) fn f16_data(&self) -> &[half::f16] {
        self.f16_data
            .get_or_init(|| Vec::<half::f16>::from_f32_slice(&self.f32_data))
    }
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
