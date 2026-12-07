import AccessTimeOutlinedIcon from "@mui/icons-material/AccessTimeOutlined";
import ChevronRightIcon from "@mui/icons-material/ChevronRight";
import { ButtonBase, styled, Typography } from "@mui/material";
import { t } from "i18next";

interface PendingUploadsButtonProps {
    count: number;
    isMobile: boolean;
    onClick: () => void;
}

export const PendingUploadsButton: React.FC<PendingUploadsButtonProps> = ({
    count,
    isMobile,
    onClick,
}) => (
    <PendingButton $isMobile={isMobile} onClick={onClick}>
        <AccessTimeOutlinedIcon sx={{ fontSize: 18 }} />
        <Typography variant="small" sx={{ fontWeight: "medium" }}>
            {t("pending_uploads_count", { count })}
        </Typography>
        <ChevronRightIcon sx={{ fontSize: 18 }} />
    </PendingButton>
);

const PendingButton = styled(ButtonBase, {
    shouldForwardProp: (prop) => prop !== "$isMobile",
})<{ $isMobile: boolean }>(({ $isMobile }) => ({
    position: "fixed",
    zIndex: 2000,
    display: "flex",
    alignItems: "center",
    gap: "8px",
    padding: $isMobile ? "8px 12px" : "10px 16px",
    borderRadius: "8px",
    color: "#1f2937",
    backgroundColor: "rgba(255, 255, 255, 0.9)",
    backdropFilter: "blur(10px)",
    boxShadow: "0 2px 8px rgba(0, 0, 0, 0.1)",
    transition: "background-color 0.2s",
    "&:hover": { backgroundColor: "rgba(255, 255, 255, 1)" },
    ...($isMobile
        ? {
              top: "68px",
              left: "50%",
              transform: "translateX(-50%)",
              whiteSpace: "nowrap",
          }
        : { top: "118px", right: "58px" }),
}));
