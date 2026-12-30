use std::sync::LazyLock;

use crate::format::{COVER_INSET, H_GAP, MARGIN, SAFE_MARGIN, V_GAP};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Margin {
    Standard,
    Narrow,
    EdgeToEdge,
}

impl Margin {
    fn inset(self) -> f64 {
        match self {
            Self::Standard => MARGIN,
            Self::Narrow => SAFE_MARGIN,
            Self::EdgeToEdge => 0.0,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Frame {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

impl Frame {
    pub fn with_margin(self, from: Margin, to: Margin) -> Self {
        if from == to {
            return self;
        }
        let base = from.inset();
        let inset = to.inset();
        let scale = |gap| (100.0 - 2.0 * inset + gap) / (100.0 - 2.0 * base + gap);
        let sx = scale(H_GAP);
        let sy = scale(V_GAP);
        Self {
            x: inset + (self.x - base) * sx,
            y: inset + (self.y - base) * sy,
            width: (self.width + H_GAP) * sx - H_GAP,
            height: (self.height + V_GAP) * sy - V_GAP,
        }
    }

    const fn inset(margin: f64) -> Self {
        let size = 100.0 - 2.0 * margin;
        Self {
            x: margin,
            y: margin,
            width: size,
            height: size,
        }
    }

    fn columns(self, count: usize) -> Vec<Self> {
        let width = (self.width - H_GAP * (count - 1) as f64) / count as f64;
        (0..count)
            .map(|i| Self {
                x: self.x + (width + H_GAP) * i as f64,
                width,
                ..self
            })
            .collect()
    }

    fn rows(self, count: usize) -> Vec<Self> {
        let height = (self.height - V_GAP * (count - 1) as f64) / count as f64;
        (0..count)
            .map(|i| Self {
                y: self.y + (height + V_GAP) * i as f64,
                height,
                ..self
            })
            .collect()
    }

    fn horizontal(self, ratio: f64, reverse: bool) -> [Self; 2] {
        let big = self.height * ratio;
        let small = self.height - big - V_GAP;
        let (top, bottom) = if reverse { (small, big) } else { (big, small) };
        [
            Self {
                height: top,
                ..self
            },
            Self {
                y: self.y + top + V_GAP,
                height: bottom,
                ..self
            },
        ]
    }

    fn vertical(self, ratio: f64, reverse: bool) -> [Self; 2] {
        let big = self.width * ratio;
        let small = self.width - big - H_GAP;
        let (left, right) = if reverse { (small, big) } else { (big, small) };
        [
            Self {
                width: left,
                ..self
            },
            Self {
                x: self.x + left + H_GAP,
                width: right,
                ..self
            },
        ]
    }
}

const PAGE: Frame = Frame::inset(MARGIN);

fn rows(ratio: f64, count: usize, reverse: bool) -> Vec<Frame> {
    let [top, bottom] = PAGE.horizontal(ratio, reverse);
    if reverse {
        let mut slots = top.columns(count);
        slots.push(bottom);
        slots
    } else {
        let mut slots = vec![top];
        slots.extend(bottom.columns(count));
        slots
    }
}

fn columns(ratio: f64, count: usize, reverse: bool) -> Vec<Frame> {
    let [left, right] = PAGE.vertical(ratio, reverse);
    if reverse {
        let mut slots = left.rows(count);
        slots.push(right);
        slots
    } else {
        let mut slots = vec![left];
        slots.extend(right.rows(count));
        slots
    }
}

fn grid(row_ratio: Option<f64>, col_ratio: Option<f64>, reverse: bool) -> Vec<Frame> {
    let rows = match row_ratio {
        Some(ratio) => PAGE.horizontal(ratio, reverse).to_vec(),
        None => PAGE.rows(2),
    };
    rows.into_iter()
        .flat_map(|row| match col_ratio {
            Some(ratio) => row.vertical(ratio, reverse).to_vec(),
            None => row.columns(2),
        })
        .collect()
}

fn staggered(reverse: bool) -> Vec<Frame> {
    let width = (PAGE.width - H_GAP) / 2.0;
    let height = (PAGE.height - V_GAP) * 0.56;
    let small_width = width * 0.68;
    let small_height = (PAGE.height - V_GAP) * 0.32;
    let right = PAGE.x + width + H_GAP;
    let lower = PAGE.y + PAGE.height - height;
    let mut slots = vec![
        Frame {
            width,
            height,
            ..PAGE
        },
        Frame {
            x: right,
            y: lower - V_GAP - small_height,
            width: small_width,
            height: small_height,
        },
        Frame {
            x: PAGE.x + width - small_width,
            y: PAGE.y + height + V_GAP,
            width: small_width,
            height: small_height,
        },
        Frame {
            x: right,
            y: lower,
            width,
            height,
        },
    ];
    if reverse {
        for slot in &mut slots {
            slot.x = PAGE.x + PAGE.width - (slot.x - PAGE.x) - slot.width;
        }
    }
    slots
}

#[derive(Debug)]
pub struct Variant {
    pub key: &'static str,
    pub mirror: Option<&'static str>,
    pub frames: Vec<Frame>,
    pub cover_only: bool,
    pub mirrored: bool,
}

impl Variant {
    pub fn frames_with_margin(&self, margin: Margin) -> Vec<Frame> {
        if self.frames.len() == 1 && margin != Margin::Standard {
            return vec![Frame::inset(margin.inset())];
        }
        self.frames
            .iter()
            .map(|f| f.with_margin(Margin::Standard, margin))
            .collect()
    }

    fn new(key: &'static str, frames: Vec<Frame>) -> Self {
        Self {
            key,
            frames,
            mirror: None,
            cover_only: key == "1-padded",
            mirrored: false,
        }
    }
}

fn pair(
    key: &'static str,
    mirror: &'static str,
    frames: impl Fn(bool) -> Vec<Frame>,
) -> [Variant; 2] {
    [
        Variant {
            mirror: Some(mirror),
            ..Variant::new(key, frames(false))
        },
        Variant {
            mirror: Some(key),
            mirrored: true,
            ..Variant::new(mirror, frames(true))
        },
    ]
}

pub static VARIANTS: LazyLock<Vec<Variant>> = LazyLock::new(|| {
    let mut layouts = vec![
        Variant::new("1-padded", vec![Frame::inset(COVER_INSET)]),
        Variant::new("1-moderate", vec![PAGE]),
        Variant::new("1-full", vec![Frame::inset(0.0)]),
        Variant::new("2-stacked", PAGE.rows(2)),
        Variant::new("2-side", PAGE.columns(2)),
    ];
    layouts.extend(pair("2-big-top", "2-big-bottom", |r| rows(0.62, 1, r)));
    layouts.extend(pair("2-big-left", "2-big-right", |r| columns(0.62, 1, r)));
    layouts.extend(pair("3-top1-bot2", "3-bot1-top2", |r| rows(0.55, 2, r)));
    layouts.extend(pair("3-left1-right2", "3-right1-left2", |r| {
        columns(0.55, 2, r)
    }));
    layouts.extend(pair("3-dominant-top", "3-dominant-bottom", |r| {
        rows(0.75, 2, r)
    }));
    layouts.extend(pair("3-dominant-left", "3-dominant-right", |r| {
        columns(0.75, 2, r)
    }));
    layouts.push(Variant::new("3-equal-rows", PAGE.rows(3)));
    layouts.push(Variant::new("3-equal-cols", PAGE.columns(3)));
    layouts.push(Variant::new("4-grid", grid(None, None, false)));
    layouts.extend(pair("4-staggered", "4-staggered-reverse", staggered));
    layouts.extend(pair("4-top1-bot3", "4-bot1-top3", |r| rows(0.5, 3, r)));
    layouts.extend(pair("4-left1-right3", "4-right1-left3", |r| {
        columns(0.5, 3, r)
    }));
    layouts.extend(pair("4-wide-left", "4-wide-right", |r| {
        grid(None, Some(0.62), r)
    }));
    layouts.extend(pair("4-tall-top", "4-tall-bottom", |r| {
        grid(Some(0.62), None, r)
    }));
    layouts.push(Variant::new("4-equal-cols", PAGE.columns(4)));
    layouts
});

pub fn variant(key: &str) -> Option<&'static Variant> {
    VARIANTS.iter().find(|v| v.key == key)
}
