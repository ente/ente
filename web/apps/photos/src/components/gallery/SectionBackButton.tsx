import ArrowBackIcon from "@mui/icons-material/ArrowBack";
import { IconButton, Tooltip } from "@mui/material";
import { t } from "i18next";
import { headerIconButtonSx } from "./header-styles";
import { usePhotosNavigation } from "./navigation/PhotosNavigationContext";

export const SectionBackButton = ({
    compact = true,
    disabled,
    onClick,
}: {
    compact?: boolean;
    disabled?: boolean;
    onClick?: () => void;
}) => {
    const { backToAlbums } = usePhotosNavigation();
    return (
        <Tooltip title={disabled ? "" : t("go_back")}>
            <IconButton
                aria-label={t("go_back")}
                disabled={disabled}
                onClick={onClick ?? backToAlbums}
                sx={
                    compact
                        ? { width: 32, height: 32, flexShrink: 0 }
                        : headerIconButtonSx
                }
            >
                <ArrowBackIcon sx={compact ? { fontSize: 20 } : undefined} />
            </IconButton>
        </Tooltip>
    );
};
