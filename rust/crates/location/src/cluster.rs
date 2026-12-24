use std::collections::{HashMap, HashSet};
use std::f64::consts::PI;
use std::sync::{Mutex, PoisonError};

use crate::{Coordinate, Error, Result};

const WEB_MERCATOR_TILE_SIZE: f64 = 256.0;
const MERCATOR_LATITUDE_LIMIT: f64 = 85.051_128_78;

#[derive(Clone, Copy, Debug)]
pub struct MapPoint {
    pub item_index: u32,
    pub latitude: f64,
    pub longitude: f64,
    pub preferred: bool,
}

#[derive(Clone, Copy, Debug)]
pub struct GeoBounds {
    north: f64,
    south: f64,
    east: f64,
    west: f64,
}

impl GeoBounds {
    pub fn new(north: f64, south: f64, east: f64, west: f64) -> Result<Self> {
        if !north.is_finite()
            || !south.is_finite()
            || !east.is_finite()
            || !west.is_finite()
            || !(-90.0..=90.0).contains(&north)
            || !(-90.0..=90.0).contains(&south)
            || north < south
            || !(-180.0..=180.0).contains(&east)
            || !(-180.0..=180.0).contains(&west)
        {
            return Err(Error::InvalidViewport);
        }
        Ok(Self {
            north,
            south,
            east,
            west,
        })
    }
}

#[derive(Clone, Copy, Debug)]
pub struct PixelBounds {
    min_x: f64,
    min_y: f64,
    max_x: f64,
    max_y: f64,
}

impl PixelBounds {
    pub fn new(min_x: f64, min_y: f64, max_x: f64, max_y: f64) -> Result<Self> {
        if [min_x, min_y, max_x, max_y]
            .iter()
            .any(|value| !value.is_finite())
            || min_x > max_x
            || min_y > max_y
        {
            return Err(Error::InvalidViewport);
        }
        Ok(Self {
            min_x,
            min_y,
            max_x,
            max_y,
        })
    }

    fn contains(self, x: f64, y: f64) -> bool {
        x >= self.min_x && x <= self.max_x && y >= self.min_y && y <= self.max_y
    }
}

#[derive(Clone, Copy, Debug)]
pub struct MapViewport {
    bounds: GeoBounds,
    zoom: f64,
    markers: PixelBounds,
    screen: Option<PixelBounds>,
    rotation: f64,
    single_world: bool,
}

impl MapViewport {
    pub fn new(bounds: GeoBounds, zoom: f64, markers: PixelBounds) -> Result<Self> {
        let scale = 2.0_f64.powf(zoom);
        if !zoom.is_finite() || !scale.is_finite() || scale == 0.0 {
            return Err(Error::InvalidViewport);
        }
        Ok(Self {
            bounds,
            zoom,
            markers,
            screen: None,
            rotation: 0.0,
            single_world: false,
        })
    }

    pub fn with_single_world(mut self, single_world: bool) -> Self {
        self.single_world = single_world;
        self
    }

    pub fn with_rotation(mut self, width: f64, height: f64, radians: f64) -> Result<Self> {
        if !radians.is_finite() {
            return Err(Error::InvalidViewport);
        }
        let screen = PixelBounds::new(-width / 2.0, -height / 2.0, width / 2.0, height / 2.0)?;
        self.screen = (radians != 0.0).then_some(screen);
        self.rotation = radians;
        Ok(self)
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MapMarkerGroup {
    pub item_index: u32,
    pub latitude: f64,
    pub longitude: f64,
    pub item_count: u32,
    pub north: f64,
    pub south: f64,
    pub east: f64,
    pub west: f64,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct NearestMarkerGroup {
    pub group: MapMarkerGroup,
    pub distance_km: f64,
}

#[derive(Debug, PartialEq)]
pub struct MapViewportResult {
    pub visible_item_indices: Vec<u32>,
    pub marker_groups: Vec<MapMarkerGroup>,
}

#[derive(Default)]
struct NearestGroups {
    zoom: Option<f64>,
    groups: Box<[MapMarkerGroup]>,
    date_line: [Option<HashMap<u32, MapMarkerGroup>>; 2],
}

pub struct MapClusterer {
    points: Vec<MapPoint>,
    minimum_marker_distance: f64,
    nearest_groups: Mutex<NearestGroups>,
}

impl MapClusterer {
    pub fn new(points: Vec<MapPoint>, minimum_marker_distance: f64) -> Result<Self> {
        if !minimum_marker_distance.is_finite() || minimum_marker_distance <= 0.0 {
            return Err(Error::InvalidMarkerDistance);
        }
        if let Some((index, _)) = points
            .iter()
            .enumerate()
            .find(|(_, point)| !Coordinate::new(point.latitude, point.longitude).is_valid())
        {
            return Err(Error::InvalidMapPoint(index));
        }
        Ok(Self {
            points,
            minimum_marker_distance,
            nearest_groups: Mutex::default(),
        })
    }

    pub fn cluster(&self, viewport: MapViewport, anchors: &[u32]) -> MapViewportResult {
        let anchors: HashSet<u32> = anchors.iter().copied().collect();
        let mut visible_item_indices = Vec::new();
        let mut anchor_points = Vec::new();
        let mut buffered_anchor_points = Vec::new();
        let mut visible_points = Vec::new();
        let mut wrapped_anchor_points = Vec::new();
        let mut buffered_points = Vec::new();
        let world_size = WEB_MERCATOR_TILE_SIZE * 2.0_f64.powf(viewport.zoom);
        let viewport_center_x = (viewport.markers.min_x + viewport.markers.max_x) / 2.0;
        let viewport_center_y = (viewport.markers.min_y + viewport.markers.max_y) / 2.0;
        let (sin, cos) = viewport.rotation.sin_cos();

        for point in &self.points {
            let latitude = point
                .latitude
                .clamp(-MERCATOR_LATITUDE_LIMIT, MERCATOR_LATITUDE_LIMIT);
            let sin_latitude = (latitude * PI / 180.0).sin();
            let canonical_x = (point.longitude + 180.0) / 360.0 * world_size;
            let x =
                canonical_x + ((viewport_center_x - canonical_x) / world_size).round() * world_size;
            let y = (0.5 - ((1.0 + sin_latitude) / (1.0 - sin_latitude)).ln() / (4.0 * PI))
                * world_size;
            let is_visible =
                longitude_is_visible(point.longitude, viewport.bounds.west, viewport.bounds.east)
                    && point.latitude >= viewport.bounds.south
                    && point.latitude <= viewport.bounds.north
                    && viewport.screen.is_none_or(|screen| {
                        let dx = x - viewport_center_x;
                        let dy = y - viewport_center_y;
                        screen.contains(cos * dx - sin * dy, sin * dx + cos * dy)
                    });
            if is_visible {
                visible_item_indices.push(point.item_index);
            }
            if !viewport.markers.contains(x, y) {
                continue;
            }

            let projected = ProjectedPoint {
                point: *point,
                x,
                y,
            };
            match (anchors.contains(&point.item_index), is_visible) {
                (true, true) => &mut anchor_points,
                (true, false) if viewport.single_world && x != canonical_x => {
                    &mut wrapped_anchor_points
                }
                (true, false) => &mut buffered_anchor_points,
                (false, true) => &mut visible_points,
                (false, false) => &mut buffered_points,
            }
            .push(projected);
        }

        let mut groups_by_cell = HashMap::<(i64, i64), Vec<usize>>::new();
        let mut groups = Vec::new();
        for mut points in [
            anchor_points,
            buffered_anchor_points,
            visible_points,
            wrapped_anchor_points,
            buffered_points,
        ] {
            points.sort_by_key(|projected| !projected.point.preferred);
            for point in points {
                self.add_to_group(point, &mut groups_by_cell, &mut groups);
            }
        }

        MapViewportResult {
            visible_item_indices,
            marker_groups: groups.into_iter().map(ProjectedGroup::finish).collect(),
        }
    }

    pub fn nearest_group(&self, from: Coordinate, zoom: f64) -> Result<Option<NearestMarkerGroup>> {
        if !from.is_valid() {
            return Err(Error::InvalidCoordinate);
        }
        let world_size = WEB_MERCATOR_TILE_SIZE * 2.0_f64.powf(zoom);
        let world = MapViewport::new(
            GeoBounds::new(0.0, 0.0, 0.0, 0.0)?,
            zoom,
            PixelBounds::new(0.0, -1.0, world_size, world_size + 1.0)?,
        )?;
        let mut cache = self
            .nearest_groups
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if cache.zoom != Some(zoom) {
            cache.groups = self.cluster(world, &[]).marker_groups.into_boxed_slice();
            cache.zoom = Some(zoom);
            cache.date_line = [None, None];
        }
        let nearest = cache
            .groups
            .iter()
            .copied()
            .map(|group| NearestMarkerGroup {
                group,
                distance_km: from.distance_km(Coordinate::new(group.latitude, group.longitude)),
            })
            .min_by(|a, b| a.distance_km.total_cmp(&b.distance_km));
        let Some(mut nearest) = nearest else {
            return Ok(None);
        };
        let near_edge = |longitude: f64| {
            (180.0 - longitude.abs()) / 360.0 * world_size <= self.minimum_marker_distance
        };
        if near_edge(nearest.group.longitude) {
            let western = nearest.group.longitude < 0.0;
            let (west, east) = if western { (-180.0, 0.0) } else { (0.0, 180.0) };
            let mut view = world;
            view.bounds = GeoBounds::new(90.0, -90.0, east, west)?;
            view.markers.min_x = -world_size / 2.0;
            view.markers.max_x = world_size / 2.0;
            let groups = cache.date_line[usize::from(western)].get_or_insert_with(|| {
                self.cluster(view, &[])
                    .marker_groups
                    .into_iter()
                    .filter(|g| near_edge(g.longitude) && (g.longitude < 0.0) == western)
                    .map(|g| (g.item_index, g))
                    .collect()
            });
            let id = nearest.group.item_index;
            nearest.group = *groups.entry(id).or_insert_with(|| {
                self.cluster(view, &[id])
                    .marker_groups
                    .into_iter()
                    .find(|group| group.item_index == id)
                    .unwrap_or(nearest.group)
            });
        }
        Ok(Some(nearest))
    }

    fn add_to_group(
        &self,
        point: ProjectedPoint,
        groups_by_cell: &mut HashMap<(i64, i64), Vec<usize>>,
        groups: &mut Vec<ProjectedGroup>,
    ) {
        let distance = self.minimum_marker_distance;
        let cell = (
            (point.x / distance).floor() as i64,
            (point.y / distance).floor() as i64,
        );
        let mut closest = None;
        let mut closest_distance_squared = f64::INFINITY;

        for x_offset in -1..=1 {
            for y_offset in -1..=1 {
                let Some(nearby) = groups_by_cell.get(&(cell.0 + x_offset, cell.1 + y_offset))
                else {
                    continue;
                };
                for &group_index in nearby {
                    let group = &groups[group_index];
                    let x_distance = point.x - group.x;
                    let y_distance = point.y - group.y;
                    let distance_squared = x_distance * x_distance + y_distance * y_distance;
                    if distance_squared <= distance * distance
                        && distance_squared < closest_distance_squared
                    {
                        closest = Some(group_index);
                        closest_distance_squared = distance_squared;
                    }
                }
            }
        }

        if let Some(index) = closest {
            groups[index].add(point.point);
        } else {
            let index = groups.len();
            groups.push(ProjectedGroup::new(point));
            groups_by_cell.entry(cell).or_default().push(index);
        }
    }
}

#[derive(Clone, Copy)]
struct ProjectedPoint {
    point: MapPoint,
    x: f64,
    y: f64,
}

struct ProjectedGroup {
    item_index: u32,
    latitude: f64,
    longitude: f64,
    x: f64,
    y: f64,
    item_count: u32,
    north: f64,
    south: f64,
    east: f64,
    west: f64,
}

impl ProjectedGroup {
    fn new(point: ProjectedPoint) -> Self {
        Self {
            item_index: point.point.item_index,
            latitude: point.point.latitude,
            longitude: point.point.longitude,
            x: point.x,
            y: point.y,
            item_count: 1,
            north: point.point.latitude,
            south: point.point.latitude,
            east: point.point.longitude,
            west: point.point.longitude,
        }
    }

    fn add(&mut self, point: MapPoint) {
        self.item_count += 1;
        self.north = self.north.max(point.latitude);
        self.south = self.south.min(point.latitude);
        let longitude = unwrap_longitude(point.longitude, self.longitude);
        self.east = self.east.max(longitude);
        self.west = self.west.min(longitude);
    }

    fn finish(self) -> MapMarkerGroup {
        MapMarkerGroup {
            item_index: self.item_index,
            latitude: self.latitude,
            longitude: self.longitude,
            item_count: self.item_count,
            north: self.north,
            south: self.south,
            east: normalize_longitude(self.east),
            west: normalize_longitude(self.west),
        }
    }
}

fn unwrap_longitude(longitude: f64, origin: f64) -> f64 {
    origin + (longitude - origin + 180.0).rem_euclid(360.0) - 180.0
}

fn normalize_longitude(longitude: f64) -> f64 {
    (longitude + 180.0).rem_euclid(360.0) - 180.0
}

fn longitude_is_visible(longitude: f64, west: f64, east: f64) -> bool {
    if west <= east {
        (west..=east).contains(&longitude)
    } else {
        longitude >= west || longitude <= east
    }
}

#[cfg(test)]
mod tests {
    use super::{GeoBounds, MapClusterer, MapPoint, MapViewport, PixelBounds};
    use crate::Coordinate;

    #[test]
    fn clusters_visible_points_across_the_antimeridian() {
        let clusterer = MapClusterer::new(
            vec![
                point(1, 0.0, 179.9),
                point(2, 0.0, -179.9),
                point(3, 0.0, 0.0),
            ],
            10.0,
        )
        .unwrap();
        let viewport = viewport(
            [10.0, -10.0, -170.0, 170.0],
            2.0,
            [0.0, 0.0, 2048.0, 1024.0],
        );

        let result = clusterer.cluster(viewport, &[]);

        assert_eq!(result.visible_item_indices, [1, 2]);
        assert_eq!(result.marker_groups[0].item_index, 1);
        assert_eq!(result.marker_groups[0].item_count, 2);
        assert!(result.marker_groups[0].west > result.marker_groups[0].east);

        for (longitude, cover) in [(175.0, 1), (-175.0, 2)] {
            let from = Coordinate::new(0.0, longitude);
            let nearest = clusterer.nearest_group(from, 2.0).unwrap().unwrap();
            let group = nearest.group;
            assert_eq!((group.item_index, group.item_count), (cover, 2));
            assert!(group.west > group.east);
            assert_eq!(
                nearest.distance_km,
                from.distance_km(Coordinate::new(group.latitude, group.longitude))
            );
        }
    }

    #[test]
    fn a_pan_on_a_single_world_keeps_the_cover_at_the_visible_edge() {
        let clusterer =
            MapClusterer::new(vec![point(1, 0.0, 179.0), point(2, 0.0, -179.0)], 10.0).unwrap();
        let west = viewport([10.0, -10.0, 177.0, -180.0], 0.0, [-1.0, 0.0, 255.0, 256.0]);
        let east = viewport([10.0, -10.0, 180.0, -177.0], 0.0, [1.0, 0.0, 257.0, 256.0]);
        for (from, to, visible) in [(west, east, 1), (east, west, 2)] {
            let previous = clusterer
                .cluster(from.with_single_world(true), &[])
                .marker_groups[0];
            let to = to.with_single_world(true);
            let panned = clusterer.cluster(to, &[previous.item_index]);
            assert_eq!(panned, clusterer.cluster(to, &[]));
            assert_eq!(panned.visible_item_indices, [visible]);
            assert_eq!(panned.marker_groups[0].item_index, visible);
            assert_eq!(panned.marker_groups[0].item_count, 2);
        }
    }

    #[test]
    fn a_point_outside_the_rotated_view_cannot_lead_a_visible_point() {
        let clusterer = MapClusterer::new(
            vec![
                MapPoint {
                    preferred: true,
                    ..point(1, -10.0, 40.0)
                },
                point(2, 10.0, 40.0),
            ],
            16.0,
        )
        .unwrap();
        let view = viewport([52.0, -52.0, 60.0, -60.0], 0.0, [0.0, 0.0, 256.0, 256.0])
            .with_rotation(80.0, 40.0, std::f64::consts::FRAC_PI_4)
            .unwrap();

        let result = clusterer.cluster(view, &[]);

        assert_eq!(result.visible_item_indices, [2]);
        assert_eq!(result.marker_groups[0].item_index, 2);
        assert_eq!(result.marker_groups[0].item_count, 2);
    }

    #[test]
    fn a_previous_marker_keeps_its_place_when_zooming_in() {
        let clusterer = MapClusterer::new(
            vec![point(1, 0.0, 0.0), point(2, 0.0, 10.0), point(3, 0.0, 16.0)],
            10.0,
        )
        .unwrap();
        let leaders = |zoom, anchors: &[u32]| {
            let size = 256.0 * 2.0_f64.powf(zoom);
            clusterer
                .cluster(
                    viewport([10.0, -10.0, 20.0, -20.0], zoom, [0.0, 0.0, size, size]),
                    anchors,
                )
                .marker_groups
                .iter()
                .map(|group| group.item_index)
                .collect::<Vec<_>>()
        };

        assert_eq!(leaders(0.0, &[]), [1, 3]);
        assert_eq!(leaders(1.0, &[]), [1, 2]);
        assert_eq!(leaders(1.0, &[1, 3]), [1, 3]);
    }

    #[test]
    fn a_previous_marker_keeps_its_place_just_outside_the_view() {
        let clusterer =
            MapClusterer::new(vec![point(1, 0.0, 0.0), point(2, 0.0, 5.0)], 10.0).unwrap();
        let leader = |anchors: &[u32]| {
            clusterer
                .cluster(
                    viewport([10.0, -10.0, 20.0, 2.0], 0.0, [0.0, 0.0, 256.0, 256.0]),
                    anchors,
                )
                .marker_groups[0]
                .item_index
        };

        assert_eq!(leader(&[]), 2);
        assert_eq!(leader(&[1]), 1);
        assert_eq!(leader(&[1, 2]), 2);
    }

    #[test]
    fn a_preferred_point_leads_its_group_without_reordering_visible_items() {
        let clusterer = MapClusterer::new(
            vec![
                point(1, 0.0, 0.0),
                MapPoint {
                    preferred: true,
                    ..point(2, 0.0, 1.0)
                },
                point(3, 0.0, 40.0),
            ],
            10.0,
        )
        .unwrap();

        let result = clusterer.cluster(
            viewport([10.0, -10.0, 60.0, -20.0], 0.0, [0.0, 0.0, 256.0, 256.0]),
            &[],
        );

        assert_eq!(result.visible_item_indices, [1, 2, 3]);
        assert_eq!(
            result
                .marker_groups
                .iter()
                .map(|group| (group.item_index, group.item_count))
                .collect::<Vec<_>>(),
            [(2, 2), (3, 1)]
        );
    }

    #[test]
    fn the_nearest_group_is_measured_from_the_point_that_leads_it() {
        let clusterer = MapClusterer::new(
            vec![
                point(1, 0.0, 10.0),
                point(2, 0.0, 9.0),
                point(3, 0.0, -30.0),
            ],
            10.0,
        )
        .unwrap();

        let nearest = clusterer
            .nearest_group(Coordinate::new(0.0, 0.0), 0.0)
            .unwrap()
            .unwrap();

        assert_eq!((nearest.group.item_index, nearest.group.item_count), (1, 2));
        assert!((nearest.distance_km - 1111.95).abs() < 0.01);
        for (longitude, zoom, expected_cover) in [(-30.0, 0.0, 3), (9.0, 8.0, 2), (9.0, 0.0, 1)] {
            let nearest = clusterer
                .nearest_group(Coordinate::new(0.0, longitude), zoom)
                .unwrap()
                .unwrap();
            assert_eq!(nearest.group.item_index, expected_cover);
        }
        for from in [Coordinate::new(f64::NAN, 0.0), Coordinate::new(0.0, 181.0)] {
            assert!(matches!(
                clusterer.nearest_group(from, 0.0),
                Err(crate::Error::InvalidCoordinate)
            ));
        }
        assert!(
            clusterer
                .nearest_group(Coordinate::new(0.0, 0.0), f64::NAN)
                .is_err()
        );
        assert_eq!(
            MapClusterer::new(Vec::new(), 10.0)
                .unwrap()
                .nearest_group(Coordinate::new(0.0, 0.0), 0.0)
                .unwrap(),
            None
        );
    }

    #[test]
    fn the_nearest_group_includes_photos_at_the_poles() {
        let clusterer =
            MapClusterer::new(vec![point(1, 90.0, 0.0), point(2, -90.0, 0.0)], 10.0).unwrap();

        for (latitude, item_index) in [(80.0, 1), (-80.0, 2)] {
            let nearest = clusterer
                .nearest_group(Coordinate::new(latitude, 0.0), 0.0)
                .unwrap()
                .unwrap();
            assert_eq!(nearest.group.item_index, item_index);
        }
    }

    fn point(item_index: u32, latitude: f64, longitude: f64) -> MapPoint {
        MapPoint {
            item_index,
            latitude,
            longitude,
            preferred: false,
        }
    }

    fn viewport(bounds: [f64; 4], zoom: f64, markers: [f64; 4]) -> MapViewport {
        MapViewport::new(
            GeoBounds::new(bounds[0], bounds[1], bounds[2], bounds[3]).unwrap(),
            zoom,
            PixelBounds::new(markers[0], markers[1], markers[2], markers[3]).unwrap(),
        )
        .unwrap()
    }
}
