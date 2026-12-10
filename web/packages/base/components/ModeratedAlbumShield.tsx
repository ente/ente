import { Shield01Icon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import { IconButton, Tooltip, type SxProps, type Theme } from "@mui/material";
import { isSxArray } from "ente-base/components/utils/sx";
import { t } from "i18next";

interface ModeratedAlbumShieldProps {
    size?: number;
    sx?: SxProps<Theme>;
}

export const ModeratedAlbumShield: React.FC<ModeratedAlbumShieldProps> = ({
    size = 20,
    sx,
}) => (
    <Tooltip title={t("moderated_album")} enterTouchDelay={0}>
        <IconButton
            size="small"
            aria-label={t("moderated_album")}
            sx={[
                { ml: 0.5, flexShrink: 0, color: "inherit" },
                ...(sx ? (isSxArray(sx) ? sx : [sx]) : []),
            ]}
        >
            <HugeiconsIcon icon={Shield01Icon} size={size} strokeWidth={1.8} />
        </IconButton>
    </Tooltip>
);
