import { Stack } from "@mui/material";
import {
    TitledNestedSidebarDrawer,
    type NestedSidebarDrawerVisibilityProps,
} from "ente-base/components/mui/SidebarDrawer";
import { t } from "i18next";
import React from "react";
import { LegacyDrawerContent } from "./LegacyDrawerContent";

export const LegacySettings: React.FC<NestedSidebarDrawerVisibilityProps> = ({
    open,
    onClose,
    onRootClose,
}) => (
    <TitledNestedSidebarDrawer
        {...{ open, onClose, onRootClose }}
        titleInline
        title={t("legacy")}
        maxWidth="440px"
    >
        <Stack sx={{ px: 2, py: 1 }}>
            <LegacyDrawerContent onRootClose={onRootClose} />
        </Stack>
    </TitledNestedSidebarDrawer>
);
