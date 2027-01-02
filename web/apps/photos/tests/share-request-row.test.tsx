import type { MiniDialogAttributes } from "ente-base/components/MiniDialog";
import translation from "ente-base/locales/en-US/translation.json";
import type { EnteFile } from "ente-media/file";
import { respondToCollectionShareRequest } from "ente-new/photos/services/collection";
import i18n from "i18next";
import type { PropsWithChildren } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { initReactI18next } from "react-i18next";
import { beforeAll, beforeEach, expect, test, vi } from "vitest";
import { FeedItemRow } from "../src/components/gallery/sections/feed/FeedItemRow";
import { ShareRequestRow } from "../src/components/gallery/sections/feed/ShareRequestRow";

const showMiniDialog = vi.fn<(dialog: MiniDialogAttributes) => void>();
let open: () => void;
let toggle: (event: unknown, checked: boolean) => void;

vi.mock("@/services/feed", () => import("../src/services/feed"));
vi.mock("ente-new/photos/components/Tiles", () => ({
    BaseTileButton: "button",
    ItemCard: () => null,
}));
vi.mock("ente-base/context", () => ({
    useBaseContext: () => ({ showMiniDialog }),
}));
vi.mock("ente-contacts", () => ({
    useResolvedContactAvatar: () => ({ primaryLabel: "Ivy", initial: "I" }),
}));
vi.mock("ente-new/photos/services/collection", () => ({
    respondToCollectionShareRequest: vi.fn(),
}));
vi.mock("@mui/material", async (original) => ({
    ...(await original<typeof import("@mui/material")>()),
    ButtonBase: ({
        onClick,
        children,
    }: PropsWithChildren<{ onClick: typeof open }>) => {
        open = onClick;
        return <button>{children}</button>;
    },
    Checkbox: ({ onChange }: { onChange: typeof toggle }) => {
        toggle = onChange;
        return null;
    },
}));

const share = {
    collectionID: 7,
    albumName: "2025 <3 Paris<br/></strong>",
    isFavorites: false,
    invitedBy: { id: 2, email: "ivy@example.org" },
};
const onResponded = vi.fn();
const onRemoteFilesPull = vi.fn(() => Promise.resolve());

beforeAll(async () => {
    await i18n
        .use(initReactI18next)
        .init({
            lng: "en-US",
            resources: { "en-US": { translation } },
            interpolation: { escapeValue: false },
        });
});

beforeEach(() => {
    vi.clearAllMocks();
});

const renderRow = (albumName = share.albumName) =>
    renderToStaticMarkup(
        <ShareRequestRow
            share={{ ...share, albumName }}
            onResponded={onResponded}
            onRemoteFilesPull={onRemoteFilesPull}
        />,
    );

const review = () => {
    renderRow();
    open();
    const dialog = showMiniDialog.mock.calls[0]![0];
    expect(renderToStaticMarkup(dialog.message)).toContain(
        share.invitedBy.email,
    );
    return dialog;
};

test("Feed shows a contact name and treats the album name as literal text", () => {
    const html = renderRow();
    expect(html).toContain("Ivy");
    expect(html).toContain(
        "<strong>“2025 &lt;3 Paris&lt;br/&gt;&lt;/strong&gt;”</strong>",
    );
});

test.each(["", "   "])("Feed and review show Untitled for %j", (name) => {
    expect(renderRow(name)).toContain("<strong>“Untitled”</strong>");
    open();
    const dialog = showMiniDialog.mock.calls[0]![0];
    expect(renderToStaticMarkup(dialog.message)).toContain(
        "ivy@example.org wants to share the album “Untitled”.",
    );
});

test("approval defaults to this album only", async () => {
    await review().continue!.action!();
    expect(respondToCollectionShareRequest).toHaveBeenCalledExactlyOnceWith(
        share,
        "accept",
        false,
    );
    expect(onResponded).toHaveBeenCalledOnce();
    expect(onRemoteFilesPull).toHaveBeenCalledOnce();
});

test("a failed approval keeps the invitation and opt-in for retry", async () => {
    const approve = review().continue!.action!;
    toggle(null, true);
    vi.mocked(respondToCollectionShareRequest).mockRejectedValueOnce(
        new Error("offline"),
    );
    await expect(approve()).rejects.toThrow("offline");
    expect(onResponded).not.toHaveBeenCalled();
    expect(onRemoteFilesPull).not.toHaveBeenCalled();
    await approve();
    expect(respondToCollectionShareRequest).toHaveBeenLastCalledWith(
        share,
        "accept",
        true,
    );
    expect(onResponded).toHaveBeenCalledOnce();
    expect(onRemoteFilesPull).toHaveBeenCalledOnce();
});

test("a failed refresh does not turn a successful approval into a retry", async () => {
    onRemoteFilesPull.mockRejectedValueOnce(new Error("offline"));
    await review().continue!.action!();
    expect(onResponded).toHaveBeenCalledOnce();
    expect(onRemoteFilesPull).toHaveBeenCalledOnce();
});

test("reject ignores the future albums checkbox", async () => {
    const dialog = review();
    toggle(null, true);
    await dialog.secondary!.action!();
    expect(respondToCollectionShareRequest).toHaveBeenCalledExactlyOnceWith(
        share,
        "decline",
        false,
    );
    expect(onResponded).toHaveBeenCalledOnce();
    expect(onRemoteFilesPull).not.toHaveBeenCalled();
});

test.each([
    [0, "shared", " with you"],
    [1, "added a memory to", ""],
    [2, "added 2 memories to", ""],
] as const)(
    "Feed keeps the album name literal with %i new photos",
    (count, action, suffix) => {
        const html = renderToStaticMarkup(
            <FeedItemRow
                item={{
                    id: "activity",
                    type: count ? "sharedPhoto" : "sharedCollection",
                    collectionID: share.collectionID,
                    collectionName: share.albumName,
                    actors: [{ userID: share.invitedBy.id }],
                    createdAt: 1,
                    isOwnedByCurrentUser: false,
                    isVideo: false,
                    files: Array.from(
                        { length: count },
                        (_, id) =>
                            ({ id, metadata: { title: "Photo" } }) as EnteFile,
                    ),
                }}
                emailByUserID={new Map()}
                anonNames={{}}
                onOpen={vi.fn()}
                onOpenAlbum={vi.fn()}
            />,
        );
        expect(html).toContain(
            `${action} <strong>2025 &lt;3 Paris&lt;br/&gt;&lt;/strong&gt;</strong>${suffix}`,
        );
    },
);
