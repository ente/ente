import { expect, test } from "vitest";
import { matchesItemSearch, type LockerItem } from "../src/types";

test("finds items by their readable details and skips the password field", () => {
    const common = { collectionID: 1, collectionIDs: [1] };
    const items: LockerItem[] = [
        {
            ...common,
            id: 1,
            type: "accountCredential",
            data: {
                name: "Library",
                username: "Casey",
                password: "Garden gate",
                notes: "City branch",
            },
        },
        {
            ...common,
            id: 2,
            type: "note",
            data: { title: "Directions", content: "Meet at the Garden gate" },
        },
        {
            ...common,
            id: 3,
            type: "physicalRecord",
            data: { name: "Passport", location: "Top shelf" },
        },
        {
            ...common,
            id: 4,
            type: "emergencyContact",
            data: { name: "Help desk", contactDetails: "555-0101" },
        },
        { ...common, id: 5, type: "file", data: { name: "Itinerary.pdf" } },
    ];
    const results = (query: string) =>
        items.filter((item) => matchesItemSearch(item, query)).map((i) => i.id);
    expect(results("garden")).toEqual([2]);
    expect(results("asey")).toEqual([1]);
    expect(results("branch")).toEqual([1]);
    expect(results("shelf")).toEqual([3]);
    expect(results("0101")).toEqual([4]);
    expect(results("itinerary")).toEqual([5]);
});
