import type { EnteFile } from "ente-media/file";
import { createCountryIndex, createLocationIndex } from "ente-photos-wasm";
import { afterEach, expect, test, vi } from "vitest";

vi.mock("ente-photos-wasm", () => ({
    createLocationIndex: vi.fn(),
    createCountryIndex: vi.fn(),
}));

afterEach(() => {
    vi.unstubAllGlobals();
    vi.clearAllMocks();
    vi.resetModules();
});

const located = (latitude: number, longitude: number) =>
    ({ metadata: { latitude, longitude } }) as EnteFile;

test("groups geotagged files into countries with nested cities, largest first, and retries a failed dataset load", async () => {
    const fetch = vi.fn().mockRejectedValue(new Error("offline"));
    vi.stubGlobal("fetch", fetch);
    const { listPlaces } = await import("ente-new/photos/services/places");
    const withoutLocation = { metadata: {} } as EnteFile;

    expect(await listPlaces([withoutLocation], "en")).toEqual([]);
    expect(fetch).not.toHaveBeenCalled();

    const kochi = {
        metadata: { latitude: 1, longitude: 2 },
        pubMagicMetadata: { data: { lat: 9.93, long: 76.27 } },
    } as EnteFile;
    await expect(listPlaces([kochi], "en")).rejects.toThrow("offline");

    fetch.mockImplementation(() =>
        Promise.resolve(new Response(new Uint8Array([1]))),
    );
    const bengaluru = located(12.97, 77.59);
    const bengaluru2 = located(12.98, 77.6);
    const paris = located(48.85, 2.35);
    const sea = located(0.1, 0.1);
    const city = (name: string, coordinateIndices: number[]) => ({
        city: { name, country: "", latitude: 1, longitude: 2 },
        coordinateIndices,
    });
    const groupCities = vi
        .fn()
        .mockReturnValue({
            groups: [
                city("Kochi", [0]),
                city("Bengaluru", [1, 2]),
                city("Paris", [3]),
                city("Atlantis", [4]),
            ],
        });
    const groupCountries = vi.fn().mockReturnValue({
        groups: [
            { code: "FR", coordinateIndices: [3] },
            { code: "IN", coordinateIndices: [0, 1, 2] },
        ],
    });
    const handle = { free: vi.fn(), [Symbol.dispose]: vi.fn() };
    vi.mocked(createLocationIndex).mockResolvedValue({
        groupCities,
        ...handle,
    });
    vi.mocked(createCountryIndex).mockResolvedValue({
        groupCountries,
        ...handle,
    });

    const files = [withoutLocation, kochi, bengaluru, bengaluru2, paris, sea];
    const countries = await listPlaces(files, "en");
    expect(
        countries.map(({ name, files, places }) => [
            name,
            files.length,
            places.map((place) => [place.name, place.country, place.files]),
        ]),
    ).toEqual([
        [
            "India",
            3,
            [
                ["Bengaluru", "India", [bengaluru, bengaluru2]],
                ["Kochi", "India", [kochi]],
            ],
        ],
        ["France", 1, [["Paris", "France", [paris]]]],
    ]);
    expect(groupCities).toHaveBeenCalledWith({
        coordinates: [
            { latitude: 9.93, longitude: 76.27 },
            { latitude: 12.97, longitude: 77.59 },
            { latitude: 12.98, longitude: 77.6 },
            { latitude: 48.85, longitude: 2.35 },
            { latitude: 0.1, longitude: 0.1 },
        ],
    });

    await listPlaces(files, "en");
    expect(createLocationIndex).toHaveBeenCalledTimes(1);
    expect(createCountryIndex).toHaveBeenCalledTimes(1);
    expect(fetch).toHaveBeenCalledTimes(8);
});

test("fits a place that straddles the antimeridian to the side with more photos", async () => {
    const { placeBounds } = await import("ente-new/photos/services/places");
    const place = (files: EnteFile[]) => ({
        key: "",
        name: "",
        files,
        places: [],
    });

    expect(placeBounds(place([located(10, 20), located(-5, 30)]))).toEqual([
        [-5, 20],
        [10, 30],
    ]);
    expect(
        placeBounds(
            place([located(-17, 179), located(-18, 178), located(-16, -179)]),
        ),
    ).toEqual([
        [-18, 178],
        [-17, 179],
    ]);
});
