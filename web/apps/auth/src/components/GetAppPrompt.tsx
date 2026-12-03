import { openMobileAppDownload } from "@/utils/mobile-app";
import { SmartPhone01Icon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import { Box, Stack, Typography } from "@mui/material";
import { FocusVisibleButton } from "ente-base/components/mui/FocusVisibleButton";
import { t } from "i18next";
import React from "react";

export const GetAppPrompt: React.FC = () => (
    <Stack sx={{ gap: 1.5, alignItems: "center", textAlign: "center" }}>
        <Typography sx={{ fontSize: 13, fontWeight: 500, color: "text.muted" }}>
            {t("auth_edit_in_mobile_app")}
        </Typography>
        <FocusVisibleButton
            onClick={openMobileAppDownload}
            startIcon={
                <Box
                    component="span"
                    sx={{ display: "flex", color: "accent.main" }}
                >
                    <HugeiconsIcon
                        icon={SmartPhone01Icon}
                        size={16}
                        strokeWidth={2}
                    />
                </Box>
            }
            sx={(theme) => ({
                minWidth: 0,
                height: 40,
                px: 2,
                borderRadius: "12px",
                fontSize: 13,
                fontWeight: 700,
                color: "text.base",
                backgroundColor: "rgba(0, 0, 0, 0.05)",
                "&:hover": { backgroundColor: "rgba(0, 0, 0, 0.09)" },
                "& .MuiButton-startIcon": { mr: 1 },
                ...theme.applyStyles("dark", {
                    backgroundColor: "rgba(255, 255, 255, 0.08)",
                    "&:hover": { backgroundColor: "rgba(255, 255, 255, 0.12)" },
                }),
            })}
        >
            {t("auth_get_the_app")}
        </FocusVisibleButton>
    </Stack>
);
