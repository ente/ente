use std::f64::consts::{PI, TAU};

const PHOTO_LIMIT: usize = 10;
const FRAME_COUNT: usize = 72;
const FRAME_RATE: f64 = 30.0;
const STAR_COUNT: usize = 220;
const HEART_LANES: [f64; 3] = [0.0, -1.0, 1.0];
const POP_TIME: f64 = 0.95;
const LAST_ARRIVAL: f64 = POP_TIME - 0.04;
const RADIUS: f64 = 540.0;
const PERSPECTIVE: f64 = 2_200.0;
const CENTER_X: f64 = 540.0;
const CENTER_Y: f64 = 878.0;
const PROJECTION_Y: f64 = 900.0;
const ZOOM_ORIGIN_Y: f64 = 960.0;
const SMALL_MEMORY_SPOTS: [[f64; 3]; 3] = [
    [-0.55, 0.32, -0.3],
    [0.55, -0.3, -0.3],
    [0.05, -0.62, -0.35],
];

#[derive(Debug)]
pub struct MemoryVideoEndCard {
    pub photo_indices: Vec<u32>,
    pub frames: Vec<MemoryVideoEndCardFrame>,
}

#[derive(Debug)]
pub struct MemoryVideoEndCardFrame {
    pub stars: Vec<f32>,
    pub photos: Vec<MemoryVideoEndCardPhoto>,
    pub hearts: Vec<MemoryVideoEndCardHeart>,
    pub mark_scale: f32,
    pub mark_shine_position: Option<f32>,
    pub headline_offsets: Vec<f32>,
    pub wordmark_opacity: f32,
    pub wordmark_offset_y: f32,
}

#[derive(Debug)]
pub struct MemoryVideoEndCardPhoto {
    pub source_index: u32,
    pub center_x: f32,
    pub center_y: f32,
    pub width: f32,
    pub height: f32,
    pub corner_radius: f32,
    pub brightness: f32,
    pub sheen_position: Option<f32>,
}

#[derive(Debug)]
pub struct MemoryVideoEndCardHeart {
    pub center_x: f32,
    pub center_y: f32,
    pub scale: f32,
    pub rotation_degrees: f32,
}

pub fn plan_memory_video_end_card(photo_slots: &[bool]) -> Option<MemoryVideoEndCard> {
    let (&last_is_photo, earlier_slots) = photo_slots.split_last()?;
    if !last_is_photo {
        return None;
    }
    let hero = u32::try_from(earlier_slots.len()).ok()?;
    let earlier_photos = earlier_slots
        .iter()
        .enumerate()
        .filter_map(|(index, &is_photo)| is_photo.then_some(index as u32));
    let available = earlier_photos.clone().count();
    let samples = available.min(PHOTO_LIMIT - 1);
    let mut photo_indices = Vec::with_capacity(samples + 1);
    photo_indices.push(hero);
    let mut consumed = 0;
    let mut earlier_photos = earlier_photos;
    for sample in 0..samples {
        let rank = (sample as u64 * (available - 1) as u64 / (samples - 1).max(1) as u64) as usize;
        photo_indices.push(earlier_photos.nth(rank - consumed)?);
        consumed = rank + 1;
    }

    let scene = Scene::new(&photo_indices);
    let frames = (0..FRAME_COUNT)
        .map(|frame| scene.frame(frame as f64 / FRAME_RATE))
        .collect();
    Some(MemoryVideoEndCard {
        photo_indices,
        frames,
    })
}

struct Random(u64);

impl Random {
    fn next_unit(&mut self) -> f64 {
        self.0 = self.0 * 16_807 % 2_147_483_647;
        self.0 as f64 / 2_147_483_647.0
    }
}

struct Scene {
    photos: Vec<PhotoPlacement>,
    stars: Vec<Star>,
    hearts: [Heart; HEART_LANES.len()],
    arrivals: Vec<f64>,
}

impl Scene {
    fn new(photo_indices: &[u32]) -> Self {
        let mut random = Random(7);
        let photos = place_photos(photo_indices, &mut random);
        let stars = (0..STAR_COUNT).map(|_| Star::new(&mut random)).collect();
        let hearts = HEART_LANES.map(|lane| Heart::new(lane, &mut random));
        let arrivals = if photos.len() == 1 {
            vec![LAST_ARRIVAL]
        } else {
            (0..photos.len())
                .map(|rank| arrival(rank, photos.len(), 0.34))
                .collect()
        };
        Self {
            photos,
            stars,
            hearts,
            arrivals,
        }
    }

    fn frame(&self, time: f64) -> MemoryVideoEndCardFrame {
        let camera = Camera::new(time);
        let mut photos: Vec<_> = self
            .photos
            .iter()
            .filter_map(|photo| photo.project(&camera))
            .collect();
        photos.sort_by(|(a, _), (b, _)| a.total_cmp(b));
        let sky = Sky::new(time);
        let mut stars = Vec::with_capacity(STAR_COUNT * 4);
        for star in &self.stars {
            stars.extend(star.render(&sky, &self.arrivals));
        }
        let mark = spring(time - (POP_TIME - 0.1), 260.0, 14.0).max(0.0);
        let recoil = if time >= POP_TIME {
            1.0 + 0.03 * (1.0 - spring(time - POP_TIME, 200.0, 18.0))
        } else {
            1.0
        };
        let wordmark = spring(time - (POP_TIME + 0.32), 170.0, 26.0);
        MemoryVideoEndCardFrame {
            stars,
            photos: photos.into_iter().map(|(_, photo)| photo).collect(),
            hearts: self
                .hearts
                .iter()
                .enumerate()
                .filter_map(|(index, heart)| heart.render(time, index))
                .collect(),
            mark_scale: (mark * recoil) as f32,
            mark_shine_position: sweep(time, POP_TIME + 0.12, POP_TIME + 0.7, 100.0, -50.0),
            headline_offsets: (0..3)
                .map(|index| {
                    let rise = spring(time - (POP_TIME + 0.16 + index as f64 * 0.07), 190.0, 24.0);
                    lerp(1.05, 0.0, rise) as f32
                })
                .collect(),
            wordmark_opacity: clamp_unit(wordmark * 1.4) as f32,
            wordmark_offset_y: lerp(24.0, 0.0, wordmark) as f32,
        }
    }
}

fn place_photos(photo_indices: &[u32], random: &mut Random) -> Vec<PhotoPlacement> {
    let count = photo_indices.len();
    let mut photos: Vec<_> = photo_indices
        .iter()
        .enumerate()
        .map(|(index, &source_index)| {
            let hero = index == 0;
            let (position, size) = if hero {
                ([0.0, 0.0, 1.0], 1.0)
            } else {
                let y = 1.0 - 2.0 * (index as f64 + 0.5) / count as f64;
                let radius = (1.0 - y * y).sqrt();
                let angle = index as f64 * 2.39996;
                let jitter = 0.85 + random.next_unit() * 0.3;
                (
                    [
                        angle.cos() * radius * jitter,
                        y * 0.9 * jitter,
                        angle.sin() * radius * jitter,
                    ],
                    0.5 + random.next_unit() * 0.25,
                )
            };
            PhotoPlacement {
                source_index,
                hero,
                position,
                size,
                lands_at: LAST_ARRIVAL,
                leaves_at: 0.10,
            }
        })
        .collect();
    let others = &mut photos[1..];
    if count <= 4 {
        for (photo, position) in others.iter_mut().zip(SMALL_MEMORY_SPOTS) {
            photo.position = position;
            photo.size = 0.62;
        }
    } else {
        let center = std::array::from_fn::<_, 3, _>(|axis| {
            others.iter().map(|photo| photo.position[axis]).sum::<f64>() / others.len() as f64
        });
        for photo in others {
            for (coordinate, mean) in photo.position.iter_mut().zip(center) {
                *coordinate -= mean;
            }
        }
        if count == PHOTO_LIMIT {
            photos[9].position[0] *= -1.0;
            photos[9].position[2] *= -1.0;
        }
    }

    let (sin, cos) = spin(0.55).to_radians().sin_cos();
    let angle = |index: usize| {
        let [x, y, z] = photos[index].position;
        ((y.atan2(x * cos + z * sin)) + 2.5 * PI) % TAU
    };
    let mut order: Vec<_> = (1..count).collect();
    order.sort_by(|&a, &b| angle(a).total_cmp(&angle(b)));
    let half = order.len().div_ceil(2);
    let (first_arrival, travel_time) = if count <= 4 {
        (0.62, 0.30)
    } else {
        (0.34, 0.26)
    };
    for (rank, index) in order.into_iter().enumerate() {
        let rank = if rank < half {
            rank * 2
        } else {
            (rank - half) * 2 + 1
        };
        let lands_at = arrival(rank, count, first_arrival);
        photos[index].lands_at = lands_at;
        photos[index].leaves_at = lands_at - travel_time;
    }
    photos
}

fn arrival(rank: usize, count: usize, first: f64) -> f64 {
    first + rank as f64 * ((LAST_ARRIVAL - first) / (count - 1) as f64)
}

struct Camera {
    time: f64,
    pullback: f64,
    progress: f64,
    zoom: f64,
    spin: f64,
    spin_sin: f64,
    spin_cos: f64,
    tilt_sin: f64,
    tilt_cos: f64,
    ring_top: f64,
}

impl Camera {
    fn new(time: f64) -> Self {
        let progress = clamp_unit(time / POP_TIME);
        let pullback = 0.5 - 0.5 * (PI * clamp_unit(time / 0.8).powf(0.8)).cos();
        let spin = spin(time);
        let (spin_sin, spin_cos) = spin.to_radians().sin_cos();
        let (tilt_sin, tilt_cos) = (-10.0 * pullback).to_radians().sin_cos();
        Self {
            time,
            pullback,
            progress,
            zoom: lerp(3.0, 1.05, pullback) * (1.0 + 0.12 * progress.powi(3)),
            spin,
            spin_sin,
            spin_cos,
            tilt_sin,
            tilt_cos,
            ring_top: lerp(ZOOM_ORIGIN_Y, CENTER_Y, pullback),
        }
    }
}

struct PhotoPlacement {
    source_index: u32,
    hero: bool,
    position: [f64; 3],
    size: f64,
    lands_at: f64,
    leaves_at: f64,
}

impl PhotoPlacement {
    fn project(&self, camera: &Camera) -> Option<(f64, MemoryVideoEndCardPhoto)> {
        if camera.time >= self.lands_at {
            return None;
        }
        let flight = segment(camera.time, self.leaves_at, self.lands_at);
        let progress = if self.hero {
            0.5 * flight * flight + 0.5 * smoothstep(flight)
        } else {
            flight * flight * (1.6 - 0.6 * flight)
        };
        let radius = RADIUS * (1.0 - 0.35 * camera.progress.powi(2)) * (1.0 - progress);
        let off = (spin(self.leaves_at) - camera.spin) * smoothstep(clamp_unit(flight * 2.2));
        let [x, y, z] = self.position;
        let push = if self.hero {
            300.0 * (1.0 - progress)
        } else {
            0.0
        };
        let base_depth = -RADIUS + z * radius;
        let correction = (PERSPECTIVE - base_depth - push) / (PERSPECTIVE - base_depth);
        let ring_top =
            (ZOOM_ORIGIN_Y - PROJECTION_Y) + camera.zoom * (camera.ring_top - ZOOM_ORIGIN_Y);
        let rise = ring_top * (correction - 1.0) / camera.zoom;
        let yaw = if self.hero { off } else { camera.spin + off };
        let (sin, cos) = yaw.to_radians().sin_cos();
        let rotated_x = cos * (x * radius) + sin * (z * radius + push);
        let rotated_z = -sin * (x * radius) + cos * (z * radius + push);
        let rotated_y = y * radius + rise;
        let world_y = camera.tilt_cos * rotated_y - camera.tilt_sin * rotated_z;
        let world_z = -RADIUS + camera.tilt_sin * rotated_y + camera.tilt_cos * rotated_z;
        let perspective = PERSPECTIVE / (PERSPECTIVE - world_z);
        let shrink = if self.hero {
            lerp(1.0, 0.7, camera.pullback)
        } else {
            self.size
        };
        let scale = (shrink * (1.0 - progress).powf(0.55) * correction).max(0.001)
            * camera.zoom
            * perspective;
        let corner_radius = if self.hero {
            lerp(0.0, 40.0, camera.pullback)
        } else {
            40.0
        };
        let lit_depth = x * camera.spin_sin + z * camera.spin_cos;
        let light = (lerp(0.72, 1.0, (lit_depth + 1.0) / 2.0) + progress * 0.5).min(1.0);
        let brightness = if self.hero {
            lerp(1.0, light, smoothstep(camera.pullback))
        } else {
            light
        };
        Some((
            world_z,
            MemoryVideoEndCardPhoto {
                source_index: self.source_index,
                center_x: (CENTER_X + camera.zoom * rotated_x * perspective) as f32,
                center_y: (PROJECTION_Y + (ring_top + camera.zoom * world_y) * perspective) as f32,
                width: (360.0 * scale) as f32,
                height: (640.0 * scale) as f32,
                corner_radius: (corner_radius * scale) as f32,
                brightness: brightness as f32,
                sheen_position: self
                    .hero
                    .then(|| sweep(camera.time, 0.03, 0.52, 115.0, -15.0))
                    .flatten(),
            },
        ))
    }
}

struct Sky {
    time: f64,
    warp: f64,
    ripple: f64,
    ripple_strength: f64,
}

impl Sky {
    fn new(time: f64) -> Self {
        let since_pop = time - POP_TIME;
        let ripple_progress = clamp_unit(since_pop / 1.3);
        Self {
            time,
            warp: smoothstep(segment(time, 0.4, POP_TIME))
                * (1.0 - smoothstep(segment(time, POP_TIME, POP_TIME + 0.7))),
            ripple: -60.0 + 1_500.0 * (1.0 - (1.0 - ripple_progress).powi(2)),
            ripple_strength: (PI * ripple_progress).sin().powi(2),
        }
    }
}

struct Star {
    sin: f64,
    cos: f64,
    distance: f64,
    size: f64,
    phase: f64,
    speed: f64,
}

impl Star {
    fn new(random: &mut Random) -> Self {
        let (sin, cos) = (random.next_unit() * TAU).sin_cos();
        Self {
            sin,
            cos,
            distance: 30.0 + random.next_unit().powf(0.7) * 1_150.0,
            size: 0.7 + random.next_unit() * 2.0,
            phase: random.next_unit() * TAU,
            speed: 1.5 + random.next_unit() * 3.0,
        }
    }

    fn render(&self, sky: &Sky, arrivals: &[f64]) -> [f32; 4] {
        let mut distance = self.distance * (1.0 + 0.06 * sky.warp);
        let mut light = 0.0;
        if sky.ripple > 0.0 {
            let x = (distance - sky.ripple) / 150.0;
            let envelope = sky.ripple_strength * (-x * x * 0.5).exp();
            distance += 55.0 * x * envelope;
            light = envelope;
        }
        for &arrival in arrivals {
            let elapsed = sky.time - arrival;
            if elapsed > 0.0 && elapsed < 0.55 {
                let x = (distance - elapsed * 1_500.0) / 90.0;
                let envelope = (1.0 - elapsed / 0.55).powi(2) * (-x * x * 0.5).exp();
                distance += 26.0 * x * envelope;
                light += 0.8 * envelope;
            }
        }
        let twinkle = 0.45 + 0.55 * (sky.time * self.speed + self.phase).sin().abs();
        let alpha = ((twinkle * (0.5 + sky.warp) + light * 0.25) * 0.6).min(0.7);
        let size = self.size * 6.5 * (1.0 + light * 0.3);
        [
            (CENTER_X + self.cos * distance - size / 2.0) as f32,
            (CENTER_Y + self.sin * distance * 1.15 - size / 2.0) as f32,
            size as f32,
            alpha as f32,
        ]
    }
}

struct Heart {
    lane: f64,
    lifetime: f64,
    rise: f64,
    phase: f64,
    variation: f64,
}

impl Heart {
    fn new(lane: f64, random: &mut Random) -> Self {
        let [_, _, _, _, r1, _, r3, r4] = std::array::from_fn(|_| random.next_unit());
        Self {
            lane: lane * 110.0,
            lifetime: 1.05 + r1 * 0.25,
            rise: 420.0 + r1 * 160.0,
            phase: r3 * 6.0,
            variation: r4,
        }
    }

    fn render(&self, time: f64, index: usize) -> Option<MemoryVideoEndCardHeart> {
        let elapsed = time - (POP_TIME - 0.09 + index as f64 * 0.08);
        if elapsed <= 0.0 || elapsed >= self.lifetime {
            return None;
        }
        let progress = clamp_unit(elapsed / self.lifetime);
        let rise = progress * (1.0 - 0.35 * progress);
        let sway = (elapsed * 4.5 + self.phase).sin() * (22.0 + self.variation * 18.0);
        let scale = (0.8 + self.variation * 0.7)
            * spring(elapsed, 300.0, 18.0)
            * (1.0 - smoothstep(segment(progress, 0.7, 1.0)));
        Some(MemoryVideoEndCardHeart {
            center_x: (CENTER_X
                + self.lane * (elapsed * 2.2).min(1.0)
                + sway * (elapsed * 3.0).min(1.0)) as f32,
            center_y: (CENTER_Y - 40.0 - rise * self.rise) as f32,
            scale: scale as f32,
            rotation_degrees: ((elapsed * 5.5 + self.phase).sin() * 12.0) as f32,
        })
    }
}

fn clamp_unit(value: f64) -> f64 {
    value.clamp(0.0, 1.0)
}

fn segment(time: f64, start: f64, end: f64) -> f64 {
    clamp_unit((time - start) / (end - start))
}

fn lerp(start: f64, end: f64, progress: f64) -> f64 {
    start + (end - start) * progress
}

fn smoothstep(value: f64) -> f64 {
    value * value * (3.0 - 2.0 * value)
}

fn spin(time: f64) -> f64 {
    -18.0 * time - 40.0 * clamp_unit(time / POP_TIME).powi(3)
}

fn spring(time: f64, stiffness: f64, damping: f64) -> f64 {
    if time <= 0.0 {
        return 0.0;
    }
    let frequency = stiffness.sqrt();
    let ratio = damping / (2.0 * frequency);
    if ratio < 1.0 {
        let damped = frequency * (1.0 - ratio * ratio).sqrt();
        let (sin, cos) = (damped * time).sin_cos();
        return 1.0 - (-ratio * frequency * time).exp() * (cos + ratio * frequency / damped * sin);
    }
    1.0 - (-frequency * time).exp() * (1.0 + frequency * time)
}

fn sweep(time: f64, start: f64, end: f64, from: f64, to: f64) -> Option<f32> {
    let progress = segment(time, start, end);
    (progress > 0.0 && progress < 1.0).then(|| lerp(from, to, progress) as f32)
}

#[cfg(test)]
mod tests {
    use super::plan_memory_video_end_card;

    #[test]
    fn picks_the_last_photo_then_nine_evenly_spaced_earlier_photos() {
        let mut slots = Vec::new();
        for _ in 0..19 {
            slots.extend([true, false]);
        }
        slots.push(true);
        let plan = plan_memory_video_end_card(&slots).expect("photo-ending memory");
        assert_eq!(plan.photo_indices, [38, 0, 4, 8, 12, 18, 22, 26, 30, 36]);
        slots.push(false);
        assert!(plan_memory_video_end_card(&slots).is_none());
        assert!(plan_memory_video_end_card(&[]).is_none());
    }

    #[test]
    fn hero_matches_reference_pixels_and_always_draws_last() {
        let plan = plan_memory_video_end_card(&[true; 10]).expect("ten photos");
        assert_eq!(plan.frames.len(), 72);
        for (index, x, y, width) in [
            (0, 540.0, 960.0, 1080.0),
            (3, 540.0, 981.1, 992.0),
            (4, 540.7, 991.4, 943.0),
            (11, 675.6, 1004.2, 490.0),
            (14, 709.6, 974.9, 333.0),
            (23, 614.5, 893.8, 97.0),
            (27, 545.8, 872.9, 21.0),
        ] {
            let hero = plan.frames[index]
                .photos
                .last()
                .expect("hero remains visible");
            assert_eq!(hero.source_index, 9);
            assert!((hero.center_x - x).abs() < 0.1, "frame {index}");
            assert!((hero.center_y - y).abs() < 0.1, "frame {index}");
            assert!((hero.width - width).abs() < 0.51, "frame {index}");
        }
        let hero = plan.frames[0]
            .photos
            .last()
            .expect("full frame at the seam");
        assert_eq!(
            (hero.height, hero.corner_radius, hero.brightness),
            (1920.0, 0.0, 1.0)
        );
        assert!(plan.frames[..28].iter().all(|frame| {
            frame
                .photos
                .last()
                .is_some_and(|photo| photo.source_index == 9)
        }));
        assert!(
            plan.frames[28..]
                .iter()
                .all(|frame| frame.photos.is_empty())
        );
    }

    #[test]
    fn small_memories_keep_the_hero_path_and_play_the_branding() {
        for slots in [&[true][..], &[true, false, true, true][..]] {
            let plan = plan_memory_video_end_card(slots).expect("photo-ending memory");
            assert_eq!(
                plan.photo_indices,
                if slots.len() == 1 {
                    vec![0]
                } else {
                    vec![3, 0, 2]
                }
            );
            let hero = plan.frames[14].photos.last().expect("hero is still moving");
            assert!((hero.center_x - 709.6).abs() < 0.1);
            assert!(plan.frames.iter().all(|frame| frame.stars.len() == 220 * 4));
            assert!(plan.frames[25].mark_scale == 0.0);
            assert!(plan.frames[26].mark_scale > 0.0);
            assert!(plan.frames[36].mark_shine_position.is_some());
            assert_eq!(plan.frames[35].hearts.len(), 3);
            assert!(plan.frames[71].hearts.is_empty());
            assert_eq!(plan.frames[71].wordmark_opacity, 1.0);
        }
    }
}
