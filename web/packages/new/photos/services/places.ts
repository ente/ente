import { HTTPError } from "ente-base/http";
import type { EnteFile } from "ente-media/file";
import { fileLocation } from "ente-media/file-metadata";
import { createCountryIndex, createLocationIndex } from "ente-photos-wasm";

export interface Place {
    key: string;
    name: string;
    country?: string;
    files: EnteFile[];
    places: Place[];
}

let indexes:
    | Promise<
          [
              Awaited<ReturnType<typeof createLocationIndex>>,
              Awaited<ReturnType<typeof createCountryIndex>>,
          ]
      >
    | undefined;

export const listPlaces = async (files: EnteFile[], locale: string) => {
    const locatedFiles = files.flatMap((file) => {
        const coordinate = fileLocation(file);
        return coordinate ? [{ file, coordinate }] : [];
    });
    if (!locatedFiles.length) return [];

    const [cityIndex, countryIndex] = await (indexes ??= Promise.all([
        fetchLocationData("cities.bin"),
        fetchLocationData("urban-centres.bin"),
        fetchLocationData("countries.bin"),
        fetchLocationData("disputes.bin"),
    ])
        .then(([cities, urbanCenters, countries, disputes]) =>
            Promise.all([
                createLocationIndex(cities, urbanCenters),
                createCountryIndex(countries, disputes),
            ]),
        )
        .catch((error: unknown) => {
            indexes = undefined;
            throw error;
        }));

    const coordinates = locatedFiles.map(({ coordinate }) => coordinate);
    const filesAt = (indices: number[] | Uint32Array) =>
        Array.from(indices, (index) => locatedFiles[index]!.file);
    const byCount = (a: Place, b: Place) =>
        b.files.length - a.files.length || a.name.localeCompare(b.name);

    const region = new Intl.Locale(navigator.language).region;
    const countryNames = new Intl.DisplayNames(locale, { type: "region" });
    const countries = countryIndex
        .groupCountries({
            coordinates,
            region: region && /^[A-Z]{2}$/.test(region) ? region : undefined,
        })
        .groups.map(({ code, coordinateIndices }): Place => ({
            key: code,
            name: countryNames.of(code) ?? code,
            files: filesAt(coordinateIndices),
            places: [],
        }))
        .sort(byCount);

    const countriesOf = new Map<EnteFile, Place[]>();
    for (const country of countries)
        for (const file of country.files)
            countriesOf.set(file, [...(countriesOf.get(file) ?? []), country]);

    for (const { city, coordinateIndices } of cityIndex.groupCities({
        coordinates,
    }).groups) {
        const filesByCountry = new Map<Place, EnteFile[]>();
        for (const file of filesAt(coordinateIndices))
            for (const country of countriesOf.get(file) ?? []) {
                const cityFiles = filesByCountry.get(country);
                if (cityFiles) cityFiles.push(file);
                else filesByCountry.set(country, [file]);
            }
        for (const [country, cityFiles] of filesByCountry)
            country.places.push({
                key: `${country.key}/${city.name}/${city.latitude}/${city.longitude}`,
                name: city.name,
                country: country.name,
                files: cityFiles,
                places: [],
            });
    }
    for (const country of countries) country.places.sort(byCount);
    return countries;
};

export const placeBounds = ({
    files,
}: Place): [[number, number], [number, number]] => {
    let points = files.map((file) => fileLocation(file)!);
    const longitudeSpan = (wrap: boolean) => {
        let min = Infinity;
        let max = -Infinity;
        for (const { longitude } of points) {
            const l = wrap && longitude < 0 ? longitude + 360 : longitude;
            min = Math.min(min, l);
            max = Math.max(max, l);
        }
        return max - min;
    };
    if (longitudeSpan(true) < longitudeSpan(false)) {
        const east = points.filter(({ longitude }) => longitude > 0);
        points =
            east.length * 2 >= points.length
                ? east
                : points.filter(({ longitude }) => longitude <= 0);
    }
    let south = Infinity;
    let west = Infinity;
    let north = -Infinity;
    let east = -Infinity;
    for (const { latitude, longitude } of points) {
        south = Math.min(south, latitude);
        north = Math.max(north, latitude);
        west = Math.min(west, longitude);
        east = Math.max(east, longitude);
    }
    return [
        [south, west],
        [north, east],
    ];
};

const fetchLocationData = async (name: string) => {
    const response = await fetch(`https://assets.ente.com/location/v2/${name}`);
    if (!response.ok) throw new HTTPError(response);
    return new Uint8Array(await response.arrayBuffer());
};
