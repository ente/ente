import { LockerMenuFooter, LockerMenuOption } from "@/components/ui/LockerMenu";
import { lockerMenuPaperSx } from "@/styles/dialog";
import type { LockerCollection } from "@/types";
import { Menu } from "@mui/material";
import { t } from "i18next";
import React from "react";

const countFormatter = new Intl.NumberFormat();

interface CollectionFilterMenuProps {
    anchorEl: HTMLElement | null;
    onClose: () => void;
    collections: LockerCollection[];
    selectedCollectionIDs: number[];
    onToggleCollection: (collectionID: number) => void;
    onClearSelection: () => void;
}

export const CollectionFilterMenu: React.FC<CollectionFilterMenuProps> = ({
    anchorEl,
    onClose,
    collections,
    selectedCollectionIDs,
    onToggleCollection,
    onClearSelection,
}) => (
    <Menu
        anchorEl={anchorEl}
        open={!!anchorEl}
        onClose={onClose}
        slotProps={{
            paper: { sx: [lockerMenuPaperSx, { mt: 1 }] },
            list: { disablePadding: true },
        }}
    >
        {collections.map((collection) => (
            <LockerMenuOption
                key={collection.id}
                onClick={() => onToggleCollection(collection.id)}
                selected={selectedCollectionIDs.includes(collection.id)}
                secondary={countFormatter.format(collection.items.length)}
            >
                {collection.name}
            </LockerMenuOption>
        ))}
        {selectedCollectionIDs.length > 0 && (
            <LockerMenuFooter
                onClick={() => {
                    onClearSelection();
                    onClose();
                }}
            >
                {t("clearSelection")}
            </LockerMenuFooter>
        )}
    </Menu>
);
