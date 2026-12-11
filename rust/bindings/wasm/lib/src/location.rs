use ente_location::{CityIndex, Coordinate, CountryView, UrbanCenterIndex};
use serde::{Deserialize, Serialize};
use serde_wasm_bindgen as swb;
use tsify::Tsify;
use wasm_bindgen::prelude::*;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Location(#[from] ente_location::Error),
    #[error(transparent)]
    CountryCode(#[from] ente_location::InvalidCountryCode),
    #[error(transparent)]
    Serde(#[from] swb::Error),
}

impl From<Error> for JsValue {
    fn from(error: Error) -> Self {
        crate::js_error(&error, None)
    }
}

#[derive(Deserialize, Tsify)]
pub struct LocationCoordinate {
    latitude: f64,
    longitude: f64,
}

#[derive(Deserialize, Tsify)]
pub struct LocationQuery {
    coordinates: Vec<LocationCoordinate>,
    #[serde(default)]
    #[tsify(optional)]
    query: String,
}

#[derive(Deserialize, Tsify)]
pub struct LocationCountryQuery {
    coordinates: Vec<LocationCoordinate>,
    #[tsify(optional)]
    region: Option<String>,
}

#[derive(Serialize, Tsify)]
pub struct LocationCity {
    name: String,
    country: String,
    latitude: f64,
    longitude: f64,
}

#[derive(Serialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct LocationCityGroup {
    city: LocationCity,
    coordinate_indices: Vec<u32>,
}

#[derive(Serialize, Tsify)]
pub struct LocationCityGroups {
    groups: Vec<LocationCityGroup>,
}

#[derive(Serialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct LocationCountryGroup {
    code: String,
    coordinate_indices: Vec<u32>,
}

#[derive(Serialize, Tsify)]
pub struct LocationCountryGroups {
    groups: Vec<LocationCountryGroup>,
}

fn core_coordinates(coordinates: Vec<LocationCoordinate>) -> Vec<Coordinate> {
    coordinates
        .into_iter()
        .map(|coordinate| Coordinate::new(coordinate.latitude, coordinate.longitude))
        .collect()
}

#[wasm_bindgen(js_name = locationIsWithinRadiusKm)]
pub fn is_within_radius_km(
    latitude: f64,
    longitude: f64,
    center_latitude: f64,
    center_longitude: f64,
    radius_km: f64,
) -> bool {
    Coordinate::new(latitude, longitude).is_within_radius_km(
        Coordinate::new(center_latitude, center_longitude),
        radius_km,
    )
}

#[wasm_bindgen]
pub struct LocationIndex {
    cities: CityIndex,
    urban_centers: UrbanCenterIndex,
}

#[wasm_bindgen]
impl LocationIndex {
    #[wasm_bindgen(constructor)]
    pub fn new(cities: &[u8], urban_centers: &[u8]) -> Result<LocationIndex, Error> {
        Ok(Self {
            cities: CityIndex::from_bytes(cities)?,
            urban_centers: UrbanCenterIndex::from_bytes(urban_centers)?,
        })
    }

    #[wasm_bindgen(js_name = groupCities)]
    pub fn group_cities(
        &self,
        input: <LocationQuery as Tsify>::JsType,
    ) -> Result<<LocationCityGroups as Tsify>::JsType, Error> {
        let input = LocationQuery::from_js(input)?;
        let groups = self
            .urban_centers
            .match_coordinates_with_cities(
                &self.cities,
                &core_coordinates(input.coordinates),
                &input.query,
            )
            .into_iter()
            .map(|group| LocationCityGroup {
                city: LocationCity {
                    name: group.city.name,
                    country: group.city.country_name,
                    latitude: group.city.latitude,
                    longitude: group.city.longitude,
                },
                coordinate_indices: group.coordinate_indices,
            })
            .collect();
        LocationCityGroups { groups }.into_js().map_err(Into::into)
    }
}

#[wasm_bindgen]
pub struct CountryIndex(ente_location::CountryIndex);

#[wasm_bindgen]
impl CountryIndex {
    #[wasm_bindgen(constructor)]
    pub fn new(countries: &[u8], disputes: &[u8]) -> Result<CountryIndex, Error> {
        Ok(Self(ente_location::CountryIndex::from_bytes(
            countries, disputes,
        )?))
    }

    #[wasm_bindgen(js_name = groupCountries)]
    pub fn group_countries(
        &self,
        input: <LocationCountryQuery as Tsify>::JsType,
    ) -> Result<<LocationCountryGroups as Tsify>::JsType, Error> {
        let input = LocationCountryQuery::from_js(input)?;
        let view = match input.region {
            Some(region) => CountryView::Region(region.parse()?),
            None => CountryView::SourceDefault,
        };
        let groups = self
            .0
            .group(&core_coordinates(input.coordinates), view)?
            .countries
            .into_iter()
            .map(|group| LocationCountryGroup {
                code: group.country.to_string(),
                coordinate_indices: group.coordinate_indices,
            })
            .collect();
        LocationCountryGroups { groups }
            .into_js()
            .map_err(Into::into)
    }
}
