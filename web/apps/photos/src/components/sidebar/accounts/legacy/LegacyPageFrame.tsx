import { Stack, Typography } from "@mui/material";
import { TitledNestedSidebarDrawer } from "ente-base/components/mui/SidebarDrawer";
import React from "react";

interface LegacyPageFrameProps {
    open?: boolean;
    title: string;
    caption?: string;
    onRootClose: () => void;
    description?: React.ReactNode;
    onBack: () => void;
    children: React.ReactNode;
}

export const LegacyPageFrame: React.FC<LegacyPageFrameProps> = ({
    open = true,
    title,
    caption,
    description,
    onBack,
    onRootClose,
    children,
}) =>
    open ? (
        <TitledNestedSidebarDrawer
            open
            maxWidth="440px"
            titleInline
            title={title}
            caption={caption}
            onClose={onBack}
            onRootClose={onRootClose}
        >
            <Stack sx={{ px: 2, py: 1, gap: 2 }}>
                {description && (
                    <Typography
                        variant="body"
                        sx={{ overflowWrap: "anywhere", color: "text.muted" }}
                    >
                        {description}
                    </Typography>
                )}
                {children}
            </Stack>
        </TitledNestedSidebarDrawer>
    ) : null;
