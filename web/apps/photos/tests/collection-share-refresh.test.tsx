import type { Collection } from "ente-media/collection";
import type { EffectCallback } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, expect, test, vi } from "vitest";

const effects = vi.hoisted(() => [] as EffectCallback[]);
const refresh = vi.hoisted(() => vi.fn());
const participantUpdates = vi.hoisted(
    () =>
        [] as {
            collectionID: number;
            source: string;
            sharees: Collection["sharees"];
        }[],
);
vi.mock("@/components/Avatar", () => ({ default: () => null }));
vi.mock("@/components/share/PublicLinkField", () => ({
    PublicLinkField: () => null,
}));
vi.mock("@/components/sidebar/theme", () => ({
    sidebarStyles: {},
    sidebarTheme: {},
}));
vi.mock("@/components/utils/use-public-link-url", () => ({
    usePublicLinkURL: () => ({
        resolvedURL: undefined,
        isLoading: false,
        error: undefined,
    }),
}));
vi.mock("ente-new/photos/components/utils/use-snapshot", () => ({
    useSettingsSnapshot: () => ({}),
}));
vi.mock("ente-base/components/RowButton", () => ({
    RowButtonGroup: () => null,
    RowButton: () => null,
    RowButtonDivider: () => null,
    RowButtonEndActivityIndicator: () => null,
    RowButtonGroupHint: () => null,
    RowButtonGroupTitle: () => null,
    RowLabel: () => null,
    RowSwitch: () => null,
}));
vi.mock("@/services/avatar", () => ({ avatarTextColor: vi.fn() }));
vi.mock("react", async (original) => {
    const react = await original<typeof import("react")>();
    return {
        ...react,
        useState: <T,>(initial: T | (() => T)) => {
            const [value, setValue] = react.useState(initial);
            if (value !== undefined) return [value, setValue] as const;
            return [
                value,
                (update: unknown) => {
                    if (
                        typeof update === "object" &&
                        update &&
                        "collectionID" in update &&
                        "sharees" in update
                    ) {
                        participantUpdates.push(
                            update as (typeof participantUpdates)[number],
                        );
                    }
                },
            ] as const;
        },
        useEffect: (effect: EffectCallback) => effects.push(effect),
        useEffectEvent: (callback: (...args: never[]) => unknown) => callback,
    };
});
vi.mock("ente-base/components/mui/SidebarDrawer", () => ({
    SidebarDrawer: ({ children }: { children: React.ReactNode }) => children,
    NestedSidebarDrawer: () => null,
    TitledNestedSidebarDrawer: () => null,
    SidebarDrawerTitlebar: () => null,
}));
vi.mock("ente-base/context", () => ({
    useBaseContext: () => ({ onGenericError: vi.fn() }),
}));
vi.mock("ente-new/photos/types/context", () => ({
    usePhotosAppContext: () => ({
        showLoadingBar: vi.fn(),
        hideLoadingBar: vi.fn(),
    }),
}));
vi.mock("ente-new/photos/services/collection", () => ({
    getCollectionByID: refresh,
}));

import { CollectionShare } from "../src/components/collections/CollectionShare";

beforeEach(() => {
    effects.length = 0;
    participantUpdates.length = 0;
    refresh.mockReset().mockResolvedValue(undefined);
});

const renderSharing = (
    userID: number,
    onRemotePull = () => Promise.resolve(),
    open = true,
    sharees: Collection["sharees"] = [{ id: 2, role: "VIEWER" }],
    type: Collection["type"] = "album",
) => {
    const collection = {
        id: 42,
        type,
        owner: { id: 1 },
        sharees,
        publicURLs: [],
        key: "key",
        name: "Album",
        updationTime: 1,
    } satisfies Collection;
    return renderToStaticMarkup(
        <CollectionShare
            open={open}
            onClose={vi.fn()}
            user={{ id: userID } as never}
            collection={collection}
            collectionSummary={
                {
                    type: userID === 1 ? "owned" : "sharedIncoming",
                    attributes: new Set(),
                } as never
            }
            emailByUserID={new Map()}
            shareSuggestionEmails={[]}
            setBlockingLoad={vi.fn()}
            onRemotePull={onRemotePull}
        />,
    );
};

test("loads current participant details when sharing opens", async () => {
    const sharees = [{ id: 2, email: "new@example.com", role: "COLLABORATOR" }];
    refresh.mockResolvedValue({ owner: { id: 1 }, sharees });
    renderSharing(1);
    for (const effect of effects) effect();
    await Promise.resolve();
    expect(participantUpdates.at(-1)).toMatchObject({
        collectionID: 42,
        sharees,
    });
});

test("does not refresh while the sharing drawer is closed", () => {
    renderSharing(1, undefined, false);
    for (const effect of effects) effect();
    expect(refresh).not.toHaveBeenCalled();
});

test("refreshes participants in a shared uncategorized album", async () => {
    const onRemotePull = vi.fn(() => Promise.resolve());
    const sharees = [{ id: 2, email: "new@example.com", role: "VIEWER" }];
    refresh.mockResolvedValue({ owner: { id: 1 }, sharees, publicURLs: [{}] });
    renderSharing(2, onRemotePull, true, sharees, "uncategorized");
    for (const effect of effects) effect();
    await Promise.resolve();
    expect(participantUpdates.at(-1)).toMatchObject({
        collectionID: 42,
        sharees,
    });
    expect(refresh).toHaveBeenCalledTimes(1);
    expect(onRemotePull).not.toHaveBeenCalled();
});

test("participant ordering does not change the source snapshot", async () => {
    const sharees = [
        { id: 2, role: "VIEWER" },
        { id: 3, role: "COLLABORATOR" },
    ];
    refresh.mockResolvedValue({ owner: { id: 1 }, sharees });
    renderSharing(1, undefined, true, sharees);
    for (const effect of effects) effect();
    await Promise.resolve();
    const firstSource = participantUpdates.at(-1)?.source;
    expect(firstSource).toBeDefined();

    effects.length = 0;
    renderSharing(1, undefined, true, [...sharees].reverse());
    for (const effect of effects) effect();
    await Promise.resolve();
    expect(participantUpdates.at(-1)?.source).toBe(firstSource);
});

test("still syncs a newly discovered public link for a participant", async () => {
    const onRemotePull = vi.fn(() => Promise.resolve());
    refresh.mockResolvedValue({
        owner: { id: 1 },
        sharees: [{ id: 2, role: "VIEWER" }],
        publicURLs: [{}],
    });
    renderSharing(2, onRemotePull);
    for (const effect of effects) effect();
    await Promise.resolve();
    expect(refresh).toHaveBeenCalledTimes(1);
    expect(onRemotePull).toHaveBeenCalledWith({ silent: true });
});
