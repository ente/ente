import type { EnteFile } from "ente-media/file";
import {
    fileCreationPhotoDate,
    photoWallClock,
} from "ente-media/file-metadata";
import { afterEach, describe, expect, test, vi } from "vitest";
import cases from "../../../../rust/crates/photos/tests/capture_time_cases.json";

const creationTime = 1_704_480_372_000_000;

const wallClockMicros = (dateTime: string | null) => {
    const w = photoWallClock(dateTime ?? undefined);
    if (!w) return undefined;
    const date = new Date(0);
    date.setUTCFullYear(w.year, w.month - 1, w.day);
    date.setUTCHours(w.hour, w.minute, w.second);
    return date.getTime() * 1000 + w.microsecond;
};

const photo = (dateTime: string): EnteFile =>
    ({
        id: 1,
        collectionID: 10,
        metadata: { creationTime, modificationTime: creationTime },
        pubMagicMetadata: { version: 1, count: 1, data: { dateTime } },
    }) as EnteFile;

afterEach(() => {
    vi.unstubAllEnvs();
});

describe("photo local time", () => {
    test.each(cases)("$name, like Rust photo_local_time", (c) => {
        expect(
            wallClockMicros(c.dateTime) ??
                c.creationTime + c.utcOffsetSeconds * 1_000_000,
        ).toBe(c.localTime);
    });

    test("shows dateTime as the local wall clock", () => {
        const date = fileCreationPhotoDate(photo("2024-01-05T19:46:12.250"));
        expect([
            date.getFullYear(),
            date.getMonth(),
            date.getDate(),
            date.getHours(),
            date.getMinutes(),
            date.getSeconds(),
            date.getMilliseconds(),
        ]).toEqual([2024, 0, 5, 19, 46, 12, 250]);
    });

    test("keeps the calendar day of a wall clock near a daylight saving gap", () => {
        vi.stubEnv("TZ", "Atlantic/Azores");
        const date = fileCreationPhotoDate(photo("1946-04-06T12:00:00"));
        expect([date.getMonth(), date.getDate(), date.getHours()]).toEqual([
            3, 6, 12,
        ]);
    });

    test("shows the creation instant when dateTime is unreadable", () => {
        expect(fileCreationPhotoDate(photo("2024-01-05")).getTime()).toBe(
            creationTime / 1000,
        );
    });
});
