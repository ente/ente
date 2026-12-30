use std::collections::BTreeMap;

const HALF_COVERED: f64 = 127.5;
const TOLERANCE_PIXELS: f64 = 0.1;
const CELL_CORNERS: [(usize, usize); 4] = [(0, 0), (1, 0), (1, 1), (0, 1)];

pub(crate) type Point = [f64; 2];

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Edge {
    Horizontal(usize, usize),
    Vertical(usize, usize),
}

pub(crate) fn trace(coverage: &[u8], width: usize) -> Vec<Vec<Point>> {
    let height = coverage.len() / width;
    let padded = |x: usize, y: usize| {
        if (1..=width).contains(&x) && (1..=height).contains(&y) {
            coverage[(y - 1) * width + x - 1]
        } else {
            0
        }
    };
    let is_inside = |x, y| f64::from(padded(x, y)) > HALF_COVERED;

    let mut next = BTreeMap::new();
    for y in 0..=height {
        for x in 0..=width {
            let inside = CELL_CORNERS.map(|(dx, dy)| is_inside(x + dx, y + dy));
            let edges = [
                Edge::Horizontal(x, y),
                Edge::Vertical(x + 1, y),
                Edge::Horizontal(x, y + 1),
                Edge::Vertical(x, y),
            ];
            for enter in 0..4 {
                if inside[enter] || !inside[(enter + 1) % 4] {
                    continue;
                }
                let mut leave = (enter + 1) % 4;
                while inside[(leave + 1) % 4] {
                    leave = (leave + 1) % 4;
                }
                next.insert(edges[enter], edges[leave]);
            }
        }
    }

    let crossing = |edge| {
        let (from, to, x, y) = match edge {
            Edge::Horizontal(x, y) => (padded(x, y), padded(x + 1, y), x, y),
            Edge::Vertical(x, y) => (padded(x, y), padded(x, y + 1), x, y),
        };
        let (from, to) = (f64::from(from), f64::from(to));
        let along = (HALF_COVERED - from) / (to - from);
        let (x, y) = (x as f64 - 0.5, y as f64 - 0.5);
        match edge {
            Edge::Horizontal(..) => [x + along, y],
            Edge::Vertical(..) => [x, y + along],
        }
    };

    let mut outlines = Vec::new();
    while let Some((start, mut edge)) = next.pop_first() {
        let mut points = vec![crossing(start), crossing(edge)];
        while let Some(following) = next.remove(&edge) {
            points.push(crossing(following));
            edge = following;
        }
        let mut outline = Vec::new();
        simplify(&points, &mut outline);
        if outline.len() > 2 {
            outlines.push(outline);
        }
    }
    outlines
}

fn simplify(points: &[Point], kept: &mut Vec<Point>) {
    let [first, between @ .., last] = points else {
        return;
    };
    let farthest = between
        .iter()
        .map(|&point| distance_to_segment(point, *first, *last))
        .enumerate()
        .max_by(|a, b| a.1.total_cmp(&b.1));
    match farthest {
        Some((index, distance)) if distance > TOLERANCE_PIXELS => {
            simplify(&points[..=index + 1], kept);
            simplify(&points[index + 1..], kept);
        }
        _ => kept.push(*first),
    }
}

fn distance_to_segment(point: Point, start: Point, end: Point) -> f64 {
    let [dx, dy] = [end[0] - start[0], end[1] - start[1]];
    let [px, py] = [point[0] - start[0], point[1] - start[1]];
    let length_squared = dx * dx + dy * dy;
    let along = if length_squared > 0.0 {
        ((px * dx + py * dy) / length_squared).clamp(0.0, 1.0)
    } else {
        0.0
    };
    (px - along * dx).hypot(py - along * dy)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn coverage(width: usize, height: usize, pixel: impl Fn(usize, usize) -> u8) -> Vec<u8> {
        (0..width * height)
            .map(|index| pixel(index % width, index / width))
            .collect()
    }

    fn signed_area(outline: &[Point]) -> f64 {
        let following = outline.iter().cycle().skip(1);
        outline
            .iter()
            .zip(following)
            .map(|([ax, ay], [bx, by])| (ax * by - bx * ay) / 2.0)
            .sum()
    }

    #[test]
    fn traces_letters_with_holes_in_opposite_directions() {
        let ring = coverage(20, 20, |x, y| {
            let distance = (x as f64 - 9.5).hypot(y as f64 - 9.5);
            if (4.0..8.0).contains(&distance) {
                255
            } else {
                0
            }
        });
        let outlines = trace(&ring, 20);
        assert_eq!(outlines.len(), 2);
        let areas = outlines
            .iter()
            .map(|outline| signed_area(outline))
            .collect::<Vec<_>>();
        assert!(areas[0] * areas[1] < 0.0, "{areas:?}");
    }

    #[test]
    fn places_soft_edges_between_pixels() {
        let bar = coverage(6, 8, |x, _| [0, 64, 255, 255, 191, 0][x]);
        let outlines = trace(&bar, 6);
        assert_eq!(outlines.len(), 1);
        let xs = outlines[0].iter().map(|point| point[0]);
        let left = xs.clone().fold(f64::MAX, f64::min);
        let right = xs.fold(f64::MIN, f64::max);
        assert!((left - 1.83).abs() < 0.01, "{left}");
        assert!((right - 4.83).abs() < 0.01, "{right}");
    }

    #[test]
    fn closes_shapes_that_touch_the_border() {
        let outlines = trace(&[255; 16], 4);
        assert_eq!(outlines.len(), 1);
        assert!((signed_area(&outlines[0]).abs() - 16.0).abs() < 0.6);
    }

    #[test]
    fn finds_nothing_in_empty_coverage() {
        assert!(trace(&[0; 16], 4).is_empty());
    }
}
