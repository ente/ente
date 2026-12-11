import type { EnteFile } from "ente-media/file";
import { fileCreationPhotoDate } from "ente-media/file-metadata";
import { afterEach, describe, expect, test, vi } from "vitest";

const creationTime = 1_686_799_200_000_000;

const photo = (dateTime: string | undefined): EnteFile =>
    ({
        id: 1,
        collectionID: 10,
        metadata: { creationTime, modificationTime: creationTime },
        pubMagicMetadata:
            dateTime === undefined
                ? undefined
                : { version: 1, count: 1, data: { dateTime } },
    }) as EnteFile;

const fields = (date: Date) => [
    date.getFullYear(),
    date.getMonth(),
    date.getDate(),
    date.getHours(),
    date.getMinutes(),
    date.getSeconds(),
    date.getMilliseconds(),
];

afterEach(() => {
    vi.unstubAllEnvs();
});

describe("photo local time", () => {
    test.each([
        ["2024-01-05T19:46:12", [2024, 0, 5, 19, 46, 12, 0]],
        ["2024-01-05T19:46:12.250+05:30", [2024, 0, 5, 19, 46, 12, 250]],
        ["2024:01:05 19:46:12", [2024, 0, 5, 19, 46, 12, 0]],
    ])("shows %s as its wall clock", (dateTime, expected) => {
        expect(fields(fileCreationPhotoDate(photo(dateTime)))).toEqual(
            expected,
        );
    });

    test.each([undefined, "2024-01-05", "not a date"])(
        "shows the creation instant for %s",
        (dateTime) => {
            expect(fileCreationPhotoDate(photo(dateTime)).getTime()).toBe(
                creationTime / 1000,
            );
        },
    );

    test("keeps the calendar day of a wall clock near a daylight saving gap", () => {
        vi.stubEnv("TZ", "Atlantic/Azores");
        const date = fileCreationPhotoDate(photo("1946-04-06T12:00:00"));
        expect([date.getMonth(), date.getDate(), date.getHours()]).toEqual([
            3, 6, 12,
        ]);
    });
});
