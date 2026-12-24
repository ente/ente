import {
    DashboardSquare01Icon,
    FavouriteIcon,
    Link04Icon,
    Location01Icon,
    User02Icon,
} from "@hugeicons/core-free-icons";
import type { HugeiconsIcon } from "@hugeicons/react";
import LinkRoundedIcon from "@mui/icons-material/LinkRounded";
import PlaceRoundedIcon from "@mui/icons-material/PlaceRounded";
import { PseudoCollectionID } from "ente-new/photos/services/collection-summary";
import { isMLSupported } from "ente-new/photos/services/ml";
import { t } from "i18next";
import type { ComponentProps, ComponentType } from "react";
import { GallerySectionLayout } from "../navigation/GallerySectionLayout";
import type {
    GalleryDestination,
    GalleryNavigationState,
} from "../navigation/navigation-state";
import type { PhotosNavigationActions } from "../navigation/PhotosNavigationContext";
import type { GalleryState } from "../reducer";
import { resolveAlbumDestination } from "./albums/album-files";
import { AlbumsSection } from "./albums/AlbumsSection";
import { DuplicatesView } from "./cleanup/DuplicatesView";
import { LargeFilesView } from "./cleanup/LargeFilesView";
import { FeedSection } from "./feed/FeedSection";
import { resolveLinksDestination } from "./links/link-selection";
import { LinksSection } from "./links/LinksSection";
import { resolvePeopleDestination } from "./people/people-files";
import { PeopleSection } from "./people/PeopleSection";
import { PlacesSection } from "./places/PlacesSection";
import { SearchSection } from "./search/SearchSection";
import type { GallerySectionProps } from "./types";

interface SectionEntry {
    navigation: GalleryNavigationState;
    mobile: boolean;
    open: () => boolean;
    openPanel: () => void;
    closeDrawer: () => void;
    togglePanel: () => void;
}
export interface GallerySectionDefinition {
    View: ComponentType<GallerySectionProps>;
    hasNavigation: boolean;
    resolve?: (
        library: GalleryState,
        destination: GalleryDestination,
    ) => GalleryDestination;
    enter?: (actions: PhotosNavigationActions) => boolean;
    rail?: {
        label: () => string;
        icon: ComponentProps<typeof HugeiconsIcon>["icon"];
        selectedIcon?: ComponentType;
        available?: () => boolean;
        select?: (entry: SectionEntry) => void;
        selected?: (
            navigation: GalleryNavigationState,
            panelOpen: boolean,
        ) => boolean;
    };
}

const albumsEntry: NonNullable<GallerySectionDefinition["enter"]> = (actions) =>
    actions.changeMode("albums");
const albumsSelection: NonNullable<
    NonNullable<GallerySectionDefinition["rail"]>["select"]
> = ({ navigation, mobile, open, openPanel, togglePanel }) => {
    const { destination, overlay } = navigation;
    const search = overlay !== undefined;
    const sameMode =
        destination.albumMode === "albums" ||
        destination.albumFilter !== undefined;
    const reopening =
        mobile &&
        (destination.albumMode === "hidden-albums" ||
            destination.albumMode === "archive-albums");
    if (
        !search &&
        destination.section === "albums" &&
        ((sameMode && destination.collectionID !== PseudoCollectionID.all) ||
            reopening)
    )
        togglePanel();
    else if (open()) openPanel();
};
const peopleEntry: NonNullable<GallerySectionDefinition["enter"]> = (actions) =>
    actions.changeMode("people");
const peopleSelection: NonNullable<
    NonNullable<GallerySectionDefinition["rail"]>["select"]
> = ({ navigation, mobile, open, closeDrawer, togglePanel, openPanel }) => {
    if (!navigation.overlay && navigation.destination.section === "people") {
        togglePanel();
    } else if (!mobile) {
        closeDrawer();
        open();
    } else if (open()) openPanel();
};
const linksEntry: NonNullable<GallerySectionDefinition["enter"]> = (actions) =>
    actions.changeMode("links");
const placesEntry: NonNullable<GallerySectionDefinition["enter"]> = (
    actions,
) => {
    actions.showLibraryMap();
    return true;
};
const placesSelection: NonNullable<
    NonNullable<GallerySectionDefinition["rail"]>["select"]
> = ({ navigation, mobile, open, openPanel, togglePanel }) => {
    if (
        !mobile &&
        !navigation.overlay &&
        navigation.destination.section === "places"
    )
        togglePanel();
    else if (open()) openPanel();
};
const placesSelected: NonNullable<
    NonNullable<GallerySectionDefinition["rail"]>["selected"]
> = (navigation) =>
    navigation.overlay?.section !== "search" &&
    navigation.destination.section === "places";
const duplicatesView: GallerySectionDefinition["View"] = ({
    operations,
    presentation,
}) => (
    <GallerySectionLayout presentation={presentation}>
        <DuplicatesView onRemoteFilesPull={operations.onRemoteFilesPull} />
    </GallerySectionLayout>
);
const largeFilesView: GallerySectionDefinition["View"] = ({
    operations,
    presentation,
}) => (
    <GallerySectionLayout presentation={presentation}>
        <LargeFilesView onRemoteFilesPull={operations.onRemoteFilesPull} />
    </GallerySectionLayout>
);
const feedSelected: NonNullable<
    NonNullable<GallerySectionDefinition["rail"]>["selected"]
> = (navigation) =>
    !navigation.overlay && navigation.destination.section === "feed";
const feedSelection: NonNullable<
    NonNullable<GallerySectionDefinition["rail"]>["select"]
> = ({ open, closeDrawer }) => {
    closeDrawer();
    open();
};
export const gallerySections = {
    albums: {
        View: AlbumsSection,
        resolve: resolveAlbumDestination,
        hasNavigation: true,
        enter: albumsEntry,
        rail: {
            label: () => t("albums"),
            icon: DashboardSquare01Icon,
            select: albumsSelection,
        },
    },
    feed: {
        View: FeedSection,
        hasNavigation: false,
        rail: {
            label: () => t("feed"),
            icon: FavouriteIcon,
            selected: feedSelected,
            select: feedSelection,
        },
    },
    people: {
        View: PeopleSection,
        resolve: resolvePeopleDestination,
        hasNavigation: true,
        enter: peopleEntry,
        rail: {
            label: () => t("people"),
            icon: User02Icon,
            available: () => isMLSupported,
            select: peopleSelection,
        },
    },
    links: {
        View: LinksSection,
        resolve: resolveLinksDestination,
        hasNavigation: true,
        enter: linksEntry,
        rail: {
            label: () => t("links"),
            icon: Link04Icon,
            selectedIcon: () => (
                <LinkRoundedIcon sx={{ transform: "rotate(-45deg)" }} />
            ),
        },
    },
    places: {
        View: PlacesSection,
        hasNavigation: true,
        enter: placesEntry,
        rail: {
            label: () => t("map"),
            icon: Location01Icon,
            selectedIcon: PlaceRoundedIcon,
            select: placesSelection,
            selected: placesSelected,
        },
    },
    search: { View: SearchSection, hasNavigation: false },
    duplicates: { hasNavigation: false, View: duplicatesView },
    "large-files": { hasNavigation: false, View: largeFilesView },
} satisfies Record<string, GallerySectionDefinition>;

export type GallerySectionID = keyof typeof gallerySections;
export const sectionDefinition = (
    id: GallerySectionID,
): GallerySectionDefinition => gallerySections[id];

export const selectRailSection = (
    definition: GallerySectionDefinition,
    id: string,
    entry: SectionEntry,
) => {
    if (definition.rail?.select) definition.rail.select(entry);
    else if (
        !entry.navigation.overlay &&
        entry.navigation.destination.section === id
    )
        entry.togglePanel();
    else if (entry.open()) entry.openPanel();
};
