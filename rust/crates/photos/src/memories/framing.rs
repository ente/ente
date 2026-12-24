use crate::ml_db::ImageFaceBoxes;

const ZOOM: f64 = 1.08;
const MIN_ZOOM: f64 = 1.04;
const DETAIL: f64 = 1.15;
const MAX_CROP: f64 = 2.4;
const MAX_FACE_CROP: f64 = 4.2;
const MAX_PAN: f64 = 1.5;
const MAX_LANDSCAPE_PAN: f64 = 0.5;
const MAX_HEADROOM_CROP: f64 = 1.25;
const MAX_INSET: f64 = 0.3;
const FACE_PADDING: f64 = 0.25;
const MIN_FACE_AREA: f64 = 1.0 / 9.0;
const MIN_KNOWN_FACE_AREA: f64 = 1.0 / 25.0;
const MIN_FACE_HEIGHT: f64 = 0.03;
const SCREEN: Span = Span { min: 0.0, max: 1.0 };

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MemoryPhotoPose {
    pub scale: f64,
    pub dx: f64,
    pub dy: f64,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MemoryPhotoFraming {
    pub start: MemoryPhotoPose,
    pub end: MemoryPhotoPose,
    pub decode_scale: f64,
    pub fills: bool,
}

pub fn memory_video_scale(
    video_aspect: f64,
    poster_aspect: Option<f64>,
    viewport_aspect: f64,
) -> f64 {
    let valid = |aspect: f64| aspect.is_finite() && aspect > 0.0;
    let video_aspect = poster_aspect
        .filter(|&poster| {
            valid(poster) && (!valid(video_aspect) || (poster - 1.0) * (video_aspect - 1.0) < 0.0)
        })
        .unwrap_or(video_aspect);
    let ratio = video_aspect / viewport_aspect;
    let cover = ratio.max(ratio.recip());
    let same_orientation = (video_aspect - 1.0) * (viewport_aspect - 1.0) > 0.0;
    if same_orientation && (1.0..=MAX_CROP).contains(&cover) {
        cover
    } else {
        1.0
    }
}

pub fn plan_memory_photo_framing(
    metadata_aspect: f64,
    viewport_aspect: f64,
    faces: Option<&ImageFaceBoxes>,
    person: Option<&str>,
    safe_top: f64,
    safe_bottom: f64,
    reverse: bool,
) -> MemoryPhotoFraming {
    let image_aspect = faces
        .filter(|faces| faces.image_width > 0 && faces.image_height > 0)
        .map_or(metadata_aspect, |faces| {
            faces.image_width as f64 / faces.image_height as f64
        });
    let ratio = image_aspect / viewport_aspect;
    if !(image_aspect > 0.0 && viewport_aspect > 0.0 && ratio.is_finite()) {
        return MemoryPhotoFraming {
            fills: false,
            ..unframed(1.0, 1.0, false, reverse)
        };
    }
    let (width, height) = (ratio.min(1.0), ratio.recip().min(1.0));
    let cover = ratio.max(ratio.recip());
    let Some((across, down)) = faces.and_then(|faces| subjects(faces, person)) else {
        let scale = if cover <= MAX_CROP { cover } else { 1.0 };
        let drifts = image_aspect > 1.0 && width * scale * ZOOM > 1.0;
        return unframed(cover, scale, drifts, reverse);
    };

    let top = inset(safe_top);
    let bottom = inset(safe_bottom);
    let window = Span {
        min: top,
        max: 1.0 - bottom,
    };
    let fit = |across: f64, down: f64| (across * width).max(down * height / window.len()).recip();
    let shown = fit(across.faces.len(), down.faces.len());
    let framing = |scale: f64| {
        let pan_across = across.pan(width * scale, SCREEN);
        let pan_down = down.pan(height * scale, window);
        let panned = pan_across.or(pan_down).is_some();
        let travel = |pan: Option<(f64, f64)>| pan.map_or(0.0, |pan| (pan.0 - pan.1).abs());
        let zoom = if panned {
            1.0
        } else {
            ZOOM.min(shown / scale).max(MIN_ZOOM)
        };
        let pose = |scale: f64, side: fn((f64, f64)) -> f64| MemoryPhotoPose {
            scale,
            dx: pan_across.map_or_else(|| across.hold(width * scale, SCREEN), side),
            dy: pan_down.map_or_else(|| down.hold(height * scale, window), side),
        };
        let seen = if panned {
            scale <= fit(across.longest, down.longest)
                && travel(pan_across).max(travel(pan_down)) <= MAX_PAN
        } else {
            scale <= shown
        };
        let framing = MemoryPhotoFraming {
            start: pose(scale, |pan| pan.0),
            end: pose(scale * zoom, |pan| pan.1),
            decode_scale: DETAIL.max(scale * zoom),
            fills: scale >= cover,
        };
        (framing, seen)
    };
    let deep = cover > MAX_CROP;
    let can_fill =
        !deep || (cover <= MAX_FACE_CROP && down.longest * height * cover >= MIN_FACE_HEIGHT);
    let candidate = if can_fill {
        let clear = clearance(top, down.faces.min * height)
            .max(clearance(bottom, (1.0 - down.faces.max) * height));
        let roomiest = fit(across.padded.len(), down.padded.len())
            .min(cover * MAX_HEADROOM_CROP)
            .min(if deep { MAX_FACE_CROP } else { MAX_CROP })
            .max(cover);
        let (candidate, seen) = framing(clear.clamp(cover, roomiest));
        if seen || cover <= ZOOM {
            candidate
        } else {
            framing((shown / ZOOM).max(1.0)).0
        }
    } else {
        framing(1.0).0
    };
    if image_aspect > 1.0 && (candidate.start.dx - candidate.end.dx).abs() > MAX_LANDSCAPE_PAN {
        let side_extent = width * (0.5 - across.faces.min).max(across.faces.max - 0.5);
        let top_extent = height * (0.5 - down.faces.min).max(0.0);
        let bottom_extent = height * (down.faces.max - 0.5).max(0.0);
        let zoom = (0.5 / side_extent)
            .min((0.5 - window.min) / top_extent)
            .min((window.max - 0.5) / bottom_extent)
            .clamp(1.0, ZOOM);
        let mut centered = unframed(cover, 1.0, false, reverse);
        centered.start.scale = centered.start.scale.min(zoom);
        centered.end.scale = centered.end.scale.min(zoom);
        return centered;
    }
    candidate
}

fn unframed(cover: f64, scale: f64, drifts: bool, reverse: bool) -> MemoryPhotoFraming {
    let pose = |scale, dx| MemoryPhotoPose { scale, dx, dy: 0.0 };
    let drift = (ZOOM - 1.0) / 2.0;
    let (start, end) = if drifts {
        (pose(scale * ZOOM, drift), pose(scale * ZOOM, -drift))
    } else {
        (pose(scale, 0.0), pose(scale * ZOOM, 0.0))
    };
    let (start, end) = if reverse { (end, start) } else { (start, end) };
    MemoryPhotoFraming {
        start,
        end,
        decode_scale: DETAIL.max(scale * ZOOM),
        fills: scale >= cover,
    }
}

fn inset(fraction: f64) -> f64 {
    if fraction.is_nan() {
        0.0
    } else {
        fraction.clamp(0.0, MAX_INSET)
    }
}

fn clearance(inset: f64, room: f64) -> f64 {
    if inset > 0.0 { inset / room } else { 0.0 }
}

fn offset(point: f64, target: f64, length: f64) -> f64 {
    target - 0.5 - (point - 0.5) * length
}

#[derive(Clone, Copy)]
struct Span {
    min: f64,
    max: f64,
}

impl Span {
    fn clipped(start: f64, size: f64) -> Option<Self> {
        let (min, max) = (start.max(0.0), (start + size).min(1.0));
        (start.is_finite() && size.is_finite() && max > min).then_some(Self { min, max })
    }

    fn len(self) -> f64 {
        self.max - self.min
    }

    fn mid(self) -> f64 {
        (self.min + self.max) / 2.0
    }

    fn padded(self) -> Self {
        let padding = self.len() * FACE_PADDING;
        Self {
            min: (self.min - padding).max(0.0),
            max: (self.max + padding).min(1.0),
        }
    }

    fn union(self, other: Self) -> Self {
        Self {
            min: self.min.min(other.min),
            max: self.max.max(other.max),
        }
    }
}

struct Subject {
    faces: Span,
    padded: Span,
    person: Option<Span>,
    longest: f64,
}

impl Subject {
    fn of(face: Span, is_person: bool) -> Self {
        Self {
            faces: face,
            padded: face.padded(),
            person: is_person.then_some(face),
            longest: face.len(),
        }
    }

    fn union(self, other: Self) -> Self {
        Self {
            faces: self.faces.union(other.faces),
            padded: self.padded.union(other.padded),
            person: match (self.person, other.person) {
                (Some(a), Some(b)) => Some(a.union(b)),
                (a, b) => a.or(b),
            },
            longest: self.longest.max(other.longest),
        }
    }

    fn hold(&self, length: f64, window: Span) -> f64 {
        let travel = ((length - 1.0) / 2.0).max(0.0);
        let within = |window: Span, held: f64| {
            let low = offset(self.faces.min, window.min, length);
            let high = offset(self.faces.max, window.max, length);
            held.clamp(low.min(high), low.max(high))
        };
        let centred = offset(
            self.person.unwrap_or(self.faces).mid(),
            window.mid(),
            length,
        );
        within(SCREEN, within(window, centred)).clamp(-travel, travel)
    }

    fn pan(&self, length: f64, window: Span) -> Option<(f64, f64)> {
        if self.faces.len() <= self.longest || self.faces.len() * length <= window.len() {
            return None;
        }
        let travel = ((length - 1.0) / 2.0).max(0.0);
        let first = offset(self.padded.min, window.min, length).clamp(-travel, travel);
        let last = offset(self.padded.max, window.max, length).clamp(-travel, travel);
        if first == last {
            return None;
        }
        let Some(person) = self.person else {
            return Some((first, last));
        };
        let held = offset(person.mid(), window.mid(), length).clamp(last, first);
        Some((
            held,
            if first - held >= held - last {
                first
            } else {
                last
            },
        ))
    }
}

fn subjects(faces: &ImageFaceBoxes, person: Option<&str>) -> Option<(Subject, Subject)> {
    let faces: Vec<(Span, Span, bool, f64)> = faces
        .boxes
        .iter()
        .enumerate()
        .filter_map(|(index, face)| {
            let known = faces.people.get(index).and_then(Option::as_deref);
            Some((
                Span::clipped(face.x, face.width)?,
                Span::clipped(face.y, face.height)?,
                known.is_some() && known == person,
                if known.is_some() {
                    MIN_KNOWN_FACE_AREA
                } else {
                    MIN_FACE_AREA
                },
            ))
        })
        .collect();
    let largest = faces
        .iter()
        .map(|(across, down, ..)| across.len() * down.len())
        .fold(0.0, f64::max);
    faces
        .into_iter()
        .filter(|(across, down, is_person, share)| {
            *is_person || across.len() * down.len() >= largest * share
        })
        .map(|(across, down, is_person, _)| {
            (Subject::of(across, is_person), Subject::of(down, is_person))
        })
        .reduce(|a, b| (a.0.union(b.0), a.1.union(b.1)))
}

#[cfg(test)]
mod tests {
    use super::{
        ImageFaceBoxes, MemoryPhotoFraming, MemoryPhotoPose, memory_video_scale,
        plan_memory_photo_framing,
    };
    use crate::ml_db::FaceBox;

    const PHONE: f64 = 9.0 / 20.0;
    const TOP: f64 = 0.14;
    const BOTTOM: f64 = 0.12;

    fn face(x: f64, y: f64, width: f64, height: f64) -> FaceBox {
        FaceBox {
            x,
            y,
            width,
            height,
        }
    }

    fn found(faces: &[FaceBox]) -> ImageFaceBoxes {
        ImageFaceBoxes {
            boxes: faces.to_vec(),
            ..Default::default()
        }
    }

    fn plan(image_aspect: f64, faces: &[FaceBox]) -> MemoryPhotoFraming {
        plan_for(image_aspect, PHONE, &found(faces), None)
    }

    fn plan_for(
        image_aspect: f64,
        viewport_aspect: f64,
        faces: &ImageFaceBoxes,
        person: Option<&str>,
    ) -> MemoryPhotoFraming {
        plan_memory_photo_framing(
            image_aspect,
            viewport_aspect,
            Some(faces),
            person,
            TOP,
            BOTTOM,
            false,
        )
    }

    fn lerp(framing: MemoryPhotoFraming, t: f64) -> MemoryPhotoPose {
        let mix = |from: f64, to: f64| from + (to - from) * t;
        MemoryPhotoPose {
            scale: mix(framing.start.scale, framing.end.scale),
            dx: mix(framing.start.dx, framing.end.dx),
            dy: mix(framing.start.dy, framing.end.dy),
        }
    }

    fn on_screen(pose: MemoryPhotoPose, ratio: f64, face: &FaceBox) -> [f64; 4] {
        let width = pose.scale * ratio.min(1.0);
        let height = pose.scale * ratio.recip().min(1.0);
        let left = 0.5 + pose.dx + (face.x - 0.5) * width;
        let top = 0.5 + pose.dy + (face.y - 0.5) * height;
        [
            left,
            top,
            left + face.width * width,
            top + face.height * height,
        ]
    }

    fn sees(pose: MemoryPhotoPose, ratio: f64, face: &FaceBox) -> bool {
        let [left, top, right, bottom] = on_screen(pose, ratio, face);
        left >= -1e-9 && top >= -1e-9 && right <= 1.0 + 1e-9 && bottom <= 1.0 + 1e-9
    }

    fn close(actual: f64, expected: f64) -> bool {
        (actual - expected).abs() < 1e-9
    }

    #[test]
    fn photos_fill_the_viewport_unless_the_crop_would_be_too_deep() {
        let person = [face(0.6, 0.3, 0.08, 0.11)];
        let distant = [face(0.8, 0.5, 0.02, 0.02)];
        let row = [face(0.2, 0.3, 0.08, 0.11), face(0.58, 0.3, 0.08, 0.11)];
        let spread = [face(0.05, 0.3, 0.08, 0.11), face(0.87, 0.3, 0.08, 0.11)];
        let high = [face(0.6, 0.02, 0.08, 0.11)];
        for (image_aspect, faces, fills) in [
            (3.0 / 4.0, &[][..], true),
            (1.0, &[], true),
            (4.0 / 3.0, &[], false),
            (4.0 / 3.0, &person, true),
            (4.0 / 3.0, &distant, false),
            (4.0 / 3.0, &row, true),
            (4.0 / 3.0, &spread, false),
            (4.0 / 3.0, &high, true),
            (16.0 / 9.0, &person, true),
            (2.0, &person, false),
            (0.0, &[], false),
            (f64::NAN, &person, false),
        ] {
            let framing = plan(image_aspect, faces);
            let cover = (image_aspect / PHONE).max(PHONE / image_aspect);
            assert_eq!(
                (
                    framing.start.scale.min(framing.end.scale) >= cover - 1e-9,
                    framing.fills
                ),
                (fills, fills),
                "{image_aspect} {faces:?} {framing:?}"
            );
        }
    }

    #[test]
    fn a_photo_without_faces_zooms_and_a_wide_one_drifts() {
        let cover = 0.75 / PHONE;
        let zoom = plan(0.75, &[]);
        assert!(close(zoom.start.scale, cover) && close(zoom.end.scale, cover * 1.08));
        assert_eq!((zoom.start.dx, zoom.end.dx), (0.0, 0.0));
        let out = plan_memory_photo_framing(0.75, PHONE, None, None, TOP, BOTTOM, true);
        assert_eq!((out.start, out.end), (zoom.end, zoom.start));
        assert_eq!(out.decode_scale, zoom.decode_scale);

        let cover = (4.0 / 3.0) / 0.75;
        for (viewport_aspect, scale) in [(PHONE, 1.08), (0.75, cover * 1.08)] {
            let drift = plan_for(4.0 / 3.0, viewport_aspect, &found(&[]), None);
            assert!(close(drift.start.scale, scale) && close(drift.end.scale, scale));
            assert!(close(drift.start.dx, 0.04) && close(drift.end.dx, -0.04));
        }

        let narrow = plan_for(1.2, 3.0, &found(&[]), None);
        assert_eq!((narrow.start.scale, narrow.end.scale), (1.0, 1.08));
        assert_eq!((narrow.start.dx, narrow.end.dx), (0.0, 0.0));
    }

    #[test]
    fn a_face_is_centred_and_zoomed_towards() {
        let faces = found(&[face(0.1, 0.3, 0.16, 0.12)]);
        let ratio = 0.75 / PHONE;
        for reverse in [false, true] {
            let framing =
                plan_memory_photo_framing(0.75, PHONE, Some(&faces), None, TOP, BOTTOM, reverse);
            assert!(close(framing.start.scale, ratio));
            assert!(close(framing.end.scale, ratio * 1.08));
            assert!(close(framing.start.dx, (ratio - 1.0) / 2.0));
            for pose in [framing.start, framing.end] {
                let [left, top, right, bottom] = on_screen(pose, ratio, &faces.boxes[0]);
                assert!(left >= 0.0 && right <= 1.0, "{pose:?}");
                assert!(top >= TOP && bottom <= 1.0 - BOTTOM, "{pose:?}");
            }
        }

        let centred = plan(0.75, &[face(0.42, 0.3, 0.16, 0.12)]);
        assert_eq!((centred.start.dx, centred.end.dx), (0.0, 0.0));
    }

    #[test]
    fn a_zoom_is_held_back_by_the_faces_but_never_stops() {
        let faces = [face(0.22, 0.3, 0.2, 0.15), face(0.58, 0.3, 0.2, 0.15)];
        let ratio = 0.75 / PHONE;
        let framing = plan(0.75, &faces);
        assert!(close(framing.start.scale, ratio));
        assert!(close(framing.end.scale, 1.0 / 0.56));
        for face in &faces {
            assert!(sees(framing.start, ratio, face) && sees(framing.end, ratio, face));
        }

        let far_apart = [face(0.02, 0.3, 0.15, 0.15), face(0.83, 0.3, 0.15, 0.15)];
        let framing = plan(4.0 / 3.0, &far_apart);
        assert!(close(framing.start.scale, 1.0) && close(framing.end.scale, 1.0 / 0.96));

        let close_up = face(0.2, 0.3, 0.6, 0.64);
        let framing = plan(1.0, &[close_up]);
        assert!(framing.start.scale > 1.0);
        assert!(sees(framing.start, 1.0 / PHONE, &close_up));
        assert!(sees(framing.end, 1.0 / PHONE, &close_up));
    }

    #[test]
    fn a_face_under_the_title_is_brought_down_by_a_bounded_crop() {
        let ratio = 0.75 / PHONE;
        let near = [face(0.42, 0.12, 0.16, 0.12)];
        let framing = plan(0.75, &near);
        assert!(close(framing.start.scale, ratio * TOP / 0.12));
        assert!(close(on_screen(framing.start, ratio, &near[0])[1], TOP));

        let edge = plan(0.75, &[face(0.42, 0.01, 0.16, 0.12)]);
        assert!(close(edge.start.scale, ratio * 1.25));
        assert!(close(edge.start.dy, (edge.start.scale / ratio - 1.0) / 2.0));

        let low = [face(0.42, 0.78, 0.16, 0.12)];
        let framing = plan(0.75, &low);
        assert!(close(
            on_screen(framing.start, ratio, &low[0])[3],
            1.0 - BOTTOM
        ));

        let selfie = plan(0.75, &[face(0.25, 0.08, 0.5, 0.4)]);
        assert!(close(selfie.start.scale, ratio));

        let wide = (4.0 / 3.0) / PHONE;
        let high = [face(0.46, 0.12, 0.08, 0.11)];
        let framing = plan(4.0 / 3.0, &high);
        assert!(close(framing.start.scale, wide * TOP / 0.12));
        assert!(close(on_screen(framing.start, wide, &high[0])[1], TOP));
    }

    #[test]
    fn faces_wider_than_the_crop_are_panned_starting_on_the_person() {
        let faces = [face(0.15, 0.3, 0.25, 0.2), face(0.6, 0.32, 0.25, 0.2)];
        let ratio = 0.75 / PHONE;
        let framing = plan(0.75, &faces);
        assert_eq!(framing.start.scale, framing.end.scale);
        assert!(close(framing.start.scale, ratio));
        assert!(sees(framing.start, ratio, &faces[0]) && !sees(framing.start, ratio, &faces[1]));
        assert!(sees(framing.end, ratio, &faces[1]) && !sees(framing.end, ratio, &faces[0]));

        let known = ImageFaceBoxes {
            people: vec![None, Some("person".into())],
            ..found(&faces)
        };
        let away = plan_for(0.75, PHONE, &known, Some("person"));
        assert_eq!((away.start, away.end), (framing.end, framing.start));
        assert_eq!(plan_for(0.75, PHONE, &known, Some("other")), framing);
    }

    #[test]
    fn wide_photos_fill_for_short_pans_and_fit_for_long_pans() {
        let aspect = 4.0 / 3.0;
        let ratio = aspect / PHONE;
        let first = face(0.2, 0.3, 0.08, 0.11);
        let nearby = face(0.58, 0.3, 0.08, 0.11);
        let distant = face(0.7, 0.3, 0.08, 0.11);

        let short = plan(aspect, &[first, nearby]);
        assert!(short.fills);
        let travel = (short.start.dx - short.end.dx).abs();
        assert!(travel > 0.0 && travel <= 0.5);
        assert!(sees(short.start, ratio, &first) && sees(short.end, ratio, &nearby));

        let far_apart = found(&[first, distant]);
        for viewport in [PHONE, 16.0 / 9.0] {
            let long = plan_for(ratio * viewport, viewport, &far_apart, None);
            assert_eq!(
                (long.start.scale, long.start.dx, long.start.dy),
                (1.0, 0.0, 0.0)
            );
            assert_eq!((long.end.scale, long.end.dx, long.end.dy), (1.08, 0.0, 0.0));
            for pose in [long.start, long.end] {
                assert!(sees(pose, ratio, &first) && sees(pose, ratio, &distant));
            }
        }

        let edge = face(0.91, 0.3, 0.08, 0.11);
        let capped = plan(aspect, &[first, edge]);
        assert!(capped.end.scale > 1.0 && capped.end.scale < 1.08);
        assert_eq!((capped.end.dx, capped.end.dy), (0.0, 0.0));
        assert!(sees(capped.end, ratio, &edge));

        let near_title = face(0.2, 0.064, 0.08, 0.05);
        let faces = found(&[near_title, face(0.85, near_title.y, 0.08, 0.05)]);
        let safe_top = 0.28;
        let capped =
            plan_memory_photo_framing(4.0, 2.0, Some(&faces), None, safe_top, BOTTOM, false);
        assert_eq!((capped.end.dx, capped.end.dy), (0.0, 0.0));
        assert!(close(on_screen(capped.end, 2.0, &near_title)[1], safe_top));
    }

    #[test]
    fn background_faces_and_parts_outside_the_image_do_not_move_the_frame() {
        let subject = face(0.42, 0.3, 0.2, 0.15);
        let bystander = face(0.95, 0.4, 0.03, 0.025);
        let outside = face(1.1, 0.3, 0.2, 0.15);
        assert_eq!(
            plan(0.75, &[subject, bystander, outside]),
            plan(0.75, &[subject])
        );
        assert_eq!(
            plan(0.75, &[face(-0.1, 0.3, 0.3, 0.15)]),
            plan(0.75, &[face(0.0, 0.3, 0.2, 0.15)])
        );

        let known = ImageFaceBoxes {
            people: vec![None, Some("person".into())],
            ..found(&[subject, bystander])
        };
        let framing = plan_for(0.75, PHONE, &known, Some("person"));
        assert!(sees(framing.end, 0.75 / PHONE, &bystander));
        assert!(!sees(plan(0.75, &[subject]).end, 0.75 / PHONE, &bystander));

        let friend = face(0.8, 0.35, 0.06, 0.045);
        assert_eq!(plan(0.75, &[subject, friend]), plan(0.75, &[subject]));
        let known = ImageFaceBoxes {
            people: vec![None, Some("friend".into())],
            ..found(&[subject, friend])
        };
        let framing = plan_for(0.75, PHONE, &known, None);
        assert!(sees(framing.end, 0.75 / PHONE, &friend));
    }

    #[test]
    fn the_image_the_faces_were_found_in_decides_the_shape() {
        let faces = ImageFaceBoxes {
            image_width: 3000,
            image_height: 4000,
            ..found(&[face(0.42, 0.3, 0.2, 0.15)])
        };
        assert_eq!(
            plan_for(4.0 / 3.0, PHONE, &faces, None),
            plan(0.75, &faces.boxes)
        );
        assert_eq!(
            plan_memory_photo_framing(0.75, PHONE, None, None, TOP, BOTTOM, false),
            plan(0.75, &[])
        );
    }

    #[test]
    fn a_video_fills_a_viewport_of_its_own_orientation() {
        for (video_aspect, poster_aspect, viewport_aspect, scale) in [
            (9.0 / 16.0, None, PHONE, 1.25),
            (16.0 / 9.0, None, 4.0 / 3.0, 4.0 / 3.0),
            (16.0 / 9.0, None, PHONE, 1.0),
            (9.0 / 16.0, None, 4.0 / 3.0, 1.0),
            (1.0, None, PHONE, 1.0),
            (1.0, None, 4.0 / 3.0, 1.0),
            (0.1, None, 0.9, 1.0),
            (0.0, None, PHONE, 1.0),
            (-0.5, None, PHONE, 1.0),
            (f64::NAN, None, PHONE, 1.0),
            (f64::INFINITY, None, 2.0, 1.0),
            (0.5, None, 0.0, 1.0),
            (16.0 / 9.0, Some(9.0 / 16.0), PHONE, 1.25),
            (f64::NAN, Some(9.0 / 16.0), PHONE, 1.25),
            (f64::NAN, Some(16.0 / 9.0), 4.0 / 3.0, 4.0 / 3.0),
            (0.0, Some(9.0 / 16.0), PHONE, 1.25),
            (1.0, Some(255.0 / 256.0), PHONE, 1.0),
            (9.0 / 16.0, Some(f64::INFINITY), PHONE, 1.25),
            (9.0 / 16.0, Some(16.0 / 9.0), PHONE, 1.0),
            (9.0 / 16.0, Some(0.5), PHONE, 1.25),
            (9.0 / 16.0, Some(f64::NAN), PHONE, 1.25),
            (16.0 / 9.0, Some(0.0), PHONE, 1.0),
        ] {
            let actual = memory_video_scale(video_aspect, poster_aspect, viewport_aspect);
            assert!(close(actual, scale), "{video_aspect} {viewport_aspect}");
        }
    }

    #[test]
    fn every_plan_keeps_the_viewport_covered_and_the_faces_it_can_in_view() {
        let mut seed = 0x2545_f491_4f6c_dd1d_u64;
        let mut random = move || {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            (seed >> 11) as f64 / (1u64 << 53) as f64
        };
        let odd = [0.0, -1.0, f64::NAN, f64::INFINITY, f64::MIN_POSITIVE, 1e300];
        for round in 0..20_000 {
            let image_aspect = 0.2 + random() * 3.8;
            let viewport_aspect = 0.4 + random() * 1.6;
            let size = 0.02 + random() * 0.5;
            let mut faces: Vec<FaceBox> = (0..(random() * 5.0) as usize)
                .map(|_| {
                    let width = (size * (1.0 + random())).min(1.0);
                    let height = (size * (1.0 + random())).min(1.0);
                    face(
                        random() * (1.0 - width),
                        random() * (1.0 - height),
                        width,
                        height,
                    )
                })
                .collect();
            let (mut top, mut bottom) = (random() * 0.35, random() * 0.35);
            let (mut image, mut viewport) = (image_aspect, viewport_aspect);
            if round % 50 == 0 {
                let pick = odd[round / 50 % odd.len()];
                match round / 300 % 5 {
                    0 => image = pick,
                    1 => viewport = pick,
                    2 => top = pick,
                    3 => bottom = pick,
                    _ => faces.push(face(pick, 0.2, 0.1, pick)),
                }
            }
            let known = ImageFaceBoxes {
                people: faces
                    .iter()
                    .map(|_| (random() < 0.3).then(|| "person".to_owned()))
                    .collect(),
                ..found(&faces)
            };
            let person = (round % 2 == 0).then_some("person");
            let framing = plan_memory_photo_framing(
                image,
                viewport,
                Some(&known),
                person,
                top,
                bottom,
                round % 3 == 0,
            );
            let case = format!("{image} {viewport} {top} {bottom} {known:?} {framing:?}");

            let ratio = image / viewport;
            let known_shape = image > 0.0 && viewport > 0.0 && ratio.is_finite();
            let (width, height) = if known_shape {
                (ratio.min(1.0), ratio.recip().min(1.0))
            } else {
                (0.0, 0.0)
            };
            let scale = framing.start.scale.max(framing.end.scale);
            assert!(close(framing.decode_scale, scale.max(1.15)), "{case}");
            for step in 0..=4 {
                let pose = lerp(framing, f64::from(step) / 4.0);
                assert!(pose.scale >= 1.0 && pose.scale.is_finite(), "{case}");
                for (offset, length) in [
                    (pose.dx, width * pose.scale),
                    (pose.dy, height * pose.scale),
                ] {
                    let travel = ((length - 1.0) / 2.0).max(0.0);
                    assert!(offset.abs() <= travel + 1e-9, "{case}");
                }
            }

            if framing.start == framing.end {
                assert!(image > 1.0 && !framing.fills, "{case}");
                assert_eq!(
                    (framing.start.scale, framing.start.dx, framing.start.dy),
                    (1.0, 0.0, 0.0),
                    "{case}"
                );
                let (across, down) =
                    super::subjects(&known, person).expect("a static fit has framing subjects");
                let bounds = face(
                    across.faces.min,
                    down.faces.min,
                    across.faces.len(),
                    down.faces.len(),
                );
                let [left, face_top, right, face_bottom] = on_screen(framing.start, ratio, &bounds);
                let clearance = [
                    left,
                    face_top - super::inset(top),
                    1.0 - right,
                    1.0 - super::inset(bottom) - face_bottom,
                ];
                assert!(clearance.into_iter().any(|room| room <= 1e-9), "{case}");
            }
            if !known_shape || round % 50 == 0 {
                continue;
            }
            let window = 1.0 - top.min(0.3) - bottom.min(0.3);
            let span = |start: fn(&FaceBox) -> f64, size: fn(&FaceBox) -> f64| {
                faces.iter().map(|f| start(f) + size(f)).fold(0.0, f64::max)
                    - faces.iter().map(start).fold(1.0, f64::min)
            };
            let fits = span(|f| f.x, |f| f.width) * width * scale <= 1.0
                && span(|f| f.y, |f| f.height) * height * scale <= window;
            let small = faces.iter().all(|face| {
                face.width * width * scale <= 0.95 && face.height * height * scale <= 0.95
            });
            for face in &faces {
                if fits {
                    assert!(
                        sees(framing.start, ratio, face) && sees(framing.end, ratio, face),
                        "{case}"
                    );
                } else if small && person.is_none() && framing.start.scale == framing.end.scale {
                    let seen = (0..=100)
                        .any(|step| sees(lerp(framing, f64::from(step) / 100.0), ratio, face));
                    assert!(seen, "{case}");
                }
            }
        }
    }
}
