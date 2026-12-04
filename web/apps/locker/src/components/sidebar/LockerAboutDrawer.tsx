import ChevronRightIcon from "@mui/icons-material/ChevronRight";
import { t } from "i18next";
import React from "react";
import { LockerSidebarCardButton } from "./LockerSidebarCardButton";
import {
    LockerTitledNestedSidebarDrawer,
    type LockerNestedSidebarDrawerVisibilityProps,
} from "./LockerSidebarShell";

const openExternal = (url: string) => window.open(url, "_blank", "noopener");

export const LockerAboutDrawer: React.FC<
    LockerNestedSidebarDrawerVisibilityProps
> = ({ open, onClose, onRootClose }) => {
    const handleRootClose = () => {
        onClose();
        onRootClose();
    };

    return (
        <LockerTitledNestedSidebarDrawer
            {...{ open, onClose }}
            onRootClose={handleRootClose}
            title={t("about")}
        >
            <LockerSidebarCardButton
                label={t("we_are_open_source")}
                endIcon={<ChevronRightIcon />}
                onClick={() => openExternal("https://github.com/ente/ente")}
            />
            <LockerSidebarCardButton
                label={t("privacy")}
                endIcon={<ChevronRightIcon />}
                onClick={() => openExternal("https://ente.com/privacy")}
            />
            <LockerSidebarCardButton
                label={t("terms")}
                endIcon={<ChevronRightIcon />}
                onClick={() => openExternal("https://ente.com/terms")}
            />
        </LockerTitledNestedSidebarDrawer>
    );
};
