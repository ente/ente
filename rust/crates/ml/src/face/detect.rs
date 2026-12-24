use crate::{
    error::{MlError, MlResult},
    inference::{BackendSession, BorrowedFloatTensor, EngineKind, FloatTensorData},
    models::Model,
    postprocess::{NmsDetection, YoloOutputRow, greedy_non_max_suppression},
    preprocess::{YOLO_INPUT_SIZE, YoloInput},
    runtime::MlRuntimeView,
    types::FaceDetection,
};

const IOU_THRESHOLD: f32 = 0.4;
const MIN_SCORE_THRESHOLD: f32 = 0.5;
const YOLO_ROW_LEN: usize = 16;
const YOLO_LANDMARKS: std::ops::Range<usize> = 5..15;
const YOLO_SCALES: [(usize, [[f32; 2]; 3]); 3] = [
    (8, [[4.0, 5.0], [8.0, 10.0], [13.0, 16.0]]),
    (16, [[23.0, 29.0], [43.0, 55.0], [73.0, 105.0]]),
    (32, [[146.0, 217.0], [231.0, 300.0], [335.0, 433.0]]),
];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum DetectorHead {
    Decoded,
    Raw,
}

impl DetectorHead {
    fn for_model_path(model_path: &str) -> Self {
        match EngineKind::for_model_path(model_path) {
            EngineKind::LiteRt => Self::Raw,
            _ => Self::Decoded,
        }
    }
}

impl NmsDetection for FaceDetection {
    fn score(&self) -> f32 {
        self.score
    }

    fn box_xyxy(&self) -> &[f32; 4] {
        &self.box_xyxy
    }
}

pub(crate) fn run_face_detection(
    runtime: &MlRuntimeView<'_>,
    input: &YoloInput,
) -> MlResult<Vec<FaceDetection>> {
    let head = DetectorHead::for_model_path(runtime.model_path(Model::FaceDetection));
    runtime.run(Model::FaceDetection, |session| {
        session.with_prepared_float_output(
            &input.tensor,
            &input.layout.input_shape(YOLO_INPUT_SIZE),
            |_output_shape, output_data| postprocess_face_detections(head, output_data, input),
        )
    })
}

fn postprocess_face_detections(
    head: DetectorHead,
    output_data: BorrowedFloatTensor<'_>,
    input: &YoloInput,
) -> MlResult<Vec<FaceDetection>> {
    match (head, output_data) {
        (DetectorHead::Decoded, BorrowedFloatTensor::F32(data)) => {
            postprocess_face_tensor(data, input)
        }
        (DetectorHead::Decoded, BorrowedFloatTensor::F16(data)) => {
            postprocess_face_tensor(data, input)
        }
        (DetectorHead::Raw, BorrowedFloatTensor::F32(data)) => {
            postprocess_decoded_rows(&decode_raw_head(data)?, input)
        }
        (DetectorHead::Raw, BorrowedFloatTensor::F16(data)) => {
            postprocess_decoded_rows(&decode_raw_head(data)?, input)
        }
    }
}

fn postprocess_decoded_rows(rows: &[f32], input: &YoloInput) -> MlResult<Vec<FaceDetection>> {
    if rows.is_empty() {
        return Ok(Vec::new());
    }
    postprocess_face_tensor(rows, input)
}

fn decode_raw_head<T: FloatTensorData>(raw: T) -> MlResult<Vec<f32>> {
    let expected_len = YOLO_SCALES
        .iter()
        .map(|(stride, anchors)| (YOLO_INPUT_SIZE / stride).pow(2) * anchors.len() * YOLO_ROW_LEN)
        .sum::<usize>();
    if raw.len() != expected_len {
        return Err(MlError::Postprocess(format!(
            "raw face detector output has {} values, expected {expected_len}",
            raw.len()
        )));
    }

    let mut decoded = Vec::new();
    let mut scale_start = 0;
    for (stride, anchors) in YOLO_SCALES {
        let size = YOLO_INPUT_SIZE / stride;
        let stride = stride as f32;
        for (anchor_index, anchor) in anchors.iter().enumerate() {
            for cell in 0..size * size {
                let start = scale_start + (cell * anchors.len() + anchor_index) * YOLO_ROW_LEN;
                if raw.value(start + 4) < 0.0 {
                    continue;
                }
                let grid = [(cell % size) as f32, (cell / size) as f32];
                let mut row = [0.0f32; YOLO_ROW_LEN];
                for axis in 0..2 {
                    row[axis] =
                        (sigmoid(raw.value(start + axis)) * 2.0 - 0.5 + grid[axis]) * stride;
                    let extent = sigmoid(raw.value(start + 2 + axis)) * 2.0;
                    row[2 + axis] = extent * extent * anchor[axis];
                    for landmark in YOLO_LANDMARKS.skip(axis).step_by(2) {
                        row[landmark] =
                            raw.value(start + landmark) * anchor[axis] + grid[axis] * stride;
                    }
                }
                row[4] = sigmoid(raw.value(start + 4));
                row[YOLO_ROW_LEN - 1] = sigmoid(raw.value(start + YOLO_ROW_LEN - 1));
                decoded.extend(row);
            }
        }
        scale_start += size * size * anchors.len() * YOLO_ROW_LEN;
    }
    Ok(decoded)
}

fn sigmoid(value: f32) -> f32 {
    1.0 / (1.0 + (-value).exp())
}

fn postprocess_face_tensor<T: FloatTensorData>(
    output_data: T,
    input: &YoloInput,
) -> MlResult<Vec<FaceDetection>> {
    let row_len = YOLO_ROW_LEN;
    if output_data.len() < row_len {
        return Err(MlError::Postprocess(
            "unexpected face detector output size".to_string(),
        ));
    }

    let detection_rows = output_data.len() / row_len;
    let mut detections = Vec::new();
    for i in 0..detection_rows {
        let start = i * row_len;
        let row = YoloOutputRow::new(output_data, start);
        let score = row.confidence();
        if score < MIN_SCORE_THRESHOLD {
            continue;
        }

        let mut box_xyxy = row.box_xyxy();
        let mut keypoints = [
            row.keypoint(5),
            row.keypoint(7),
            row.keypoint(9),
            row.keypoint(11),
            row.keypoint(13),
        ];

        input.correct_box_and_keypoints(&mut box_xyxy, &mut keypoints);

        detections.push(FaceDetection {
            score,
            box_xyxy,
            keypoints,
        });
    }

    Ok(greedy_non_max_suppression(detections, IOU_THRESHOLD))
}

#[cfg(test)]
mod tests {
    use crate::postprocess::MAX_DETECTIONS_PER_IMAGE;

    use super::{
        DetectorHead, FaceDetection, IOU_THRESHOLD, YOLO_ROW_LEN, decode_raw_head,
        greedy_non_max_suppression,
    };

    const RAW_ROWS: usize = 25_200;

    fn raw_with_rows(rows: &[(usize, [f32; YOLO_ROW_LEN])]) -> Vec<f32> {
        let mut raw = vec![-10.0; RAW_ROWS * YOLO_ROW_LEN];
        for (index, values) in rows {
            raw[index * YOLO_ROW_LEN..][..YOLO_ROW_LEN].copy_from_slice(values);
        }
        raw
    }

    #[test]
    fn raw_head_decodes_like_the_exported_detector() {
        let cell = 2 * 80 + 3;
        let mut values = [0.0; YOLO_ROW_LEN];
        values[5..15].fill(1.0);
        let raw = raw_with_rows(&[(cell * 3 + 1, values)]);

        let decoded = decode_raw_head(raw.as_slice()).unwrap();

        assert_eq!(
            decoded,
            [
                28.0, 20.0, 8.0, 10.0, 0.5, 32.0, 26.0, 32.0, 26.0, 32.0, 26.0, 32.0, 26.0, 32.0,
                26.0, 0.5
            ]
        );
    }

    #[test]
    fn raw_head_keeps_the_exported_anchor_major_row_order() {
        let later_cell_first_anchor = (4 * 80 + 4) * 3;
        let earlier_cell_second_anchor = 3 + 1;
        let mut first = [0.0; YOLO_ROW_LEN];
        first[15] = 1.0;
        let mut second = [0.0; YOLO_ROW_LEN];
        second[15] = -1.0;
        let raw = raw_with_rows(&[
            (earlier_cell_second_anchor, second),
            (later_cell_first_anchor, first),
        ]);

        let decoded = decode_raw_head(raw.as_slice()).unwrap();

        assert_eq!(decoded.len(), 2 * YOLO_ROW_LEN);
        assert!(decoded[YOLO_ROW_LEN - 1] > 0.5);
        assert!(decoded[2 * YOLO_ROW_LEN - 1] < 0.5);
    }

    #[test]
    fn raw_head_rejects_unexpected_output_sizes() {
        assert!(decode_raw_head([0.0f32; YOLO_ROW_LEN].as_slice()).is_err());
    }

    #[test]
    fn only_litert_detectors_emit_the_raw_head() {
        assert_eq!(
            DetectorHead::for_model_path("models/face.tflite"),
            DetectorHead::Raw
        );
        assert_eq!(
            DetectorHead::for_model_path("models/face.onnx"),
            DetectorHead::Decoded
        );
    }

    #[test]
    fn face_nms_retains_the_highest_scoring_hundred_detections() {
        let detections = (0..=MAX_DETECTIONS_PER_IMAGE)
            .map(|index| FaceDetection {
                score: index as f32,
                box_xyxy: separated_box(index),
                keypoints: [[0.0; 2]; 5],
            })
            .collect();

        let retained = greedy_non_max_suppression(detections, IOU_THRESHOLD);

        assert_eq!(retained.len(), MAX_DETECTIONS_PER_IMAGE);
        assert_eq!(retained.first().unwrap().score, 100.0);
        assert_eq!(retained.last().unwrap().score, 1.0);
    }

    #[test]
    fn face_nms_suppresses_lower_scoring_overlaps() {
        let retained = greedy_non_max_suppression(
            vec![
                FaceDetection {
                    score: 0.8,
                    box_xyxy: [0.0, 0.0, 1.0, 1.0],
                    keypoints: [[0.0; 2]; 5],
                },
                FaceDetection {
                    score: 0.9,
                    box_xyxy: [0.0, 0.0, 1.0, 1.0],
                    keypoints: [[0.0; 2]; 5],
                },
            ],
            IOU_THRESHOLD,
        );

        assert_eq!(retained.len(), 1);
        assert_eq!(retained[0].score, 0.9);
    }

    fn separated_box(index: usize) -> [f32; 4] {
        let x = index as f32 * 2.0;
        [x, 0.0, x + 1.0, 1.0]
    }
}
