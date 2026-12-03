import { SmartPhone01Icon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import { Box, Paper, Skeleton, Stack, styled, Typography } from "@mui/material";
import { EnteLogo } from "ente-base/components/EnteLogo";
import { FocusVisibleButton } from "ente-base/components/mui/FocusVisibleButton";
import { t } from "i18next";
import React from "react";
import { Trans } from "react-i18next";

export const EmptyState: React.FC = () => (
    <Stack
        sx={{
            flex: 1,
            position: "relative",
            minHeight: 0,
            alignItems: "center",
            justifyContent: "center",
            overflow: "hidden",
            px: { xs: 2, md: 3 },
        }}
    >
        <SkeletonBackdrop />
        <Paper
            elevation={0}
            sx={(theme) => ({
                position: "relative",
                display: "flex",
                flexDirection: "column",
                alignItems: "center",
                width: "min(600px, 100%)",
                flexShrink: 0,
                mt: { xs: "120px", sm: "150px" },
                px: { xs: 2.5, sm: 4 },
                pt: { xs: "150px", sm: "180px" },
                pb: { xs: "32px", sm: "44px" },
                borderRadius: { xs: "30px", sm: "42px" },
                bgcolor: "#f4f4f4",
                boxShadow: "0 12px 24px -18px rgba(0 0 0 / 0.08)",
                ...theme.applyStyles("dark", { bgcolor: "#2b2b2b" }),
            })}
        >
            <Illustration alt="" src="/images/auth-ducky.svg" />
            <Stack
                sx={{
                    alignItems: "center",
                    gap: "28px",
                    textAlign: "center",
                    userSelect: "none",
                }}
            >
                <Typography
                    variant="h3"
                    sx={{
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "center",
                        gap: { xs: "6px", sm: "8px" },
                        color: "text.base",
                        fontFamily: "'Outfit Variable', sans-serif",
                        fontSize: { xs: "28px", sm: "36px" },
                        lineHeight: { xs: "22px", sm: "28px" },
                        fontWeight: 700,
                        svg: {
                            color: "text.base",
                            height: { xs: 19, sm: 24 },
                            width: { xs: 64, sm: 80 },
                            flexShrink: 0,
                            transform: {
                                xs: "translateY(1px)",
                                sm: "translateY(2px)",
                            },
                        },
                    }}
                >
                    <Trans
                        i18nKey="welcome_to_ente_title"
                        components={{ a: <EnteLogo /> }}
                    />
                </Typography>
                <Typography
                    variant="h6"
                    sx={{
                        color: "text.base",
                        fontFamily: "'Inter Variable', 'Inter', sans-serif",
                        fontSize: { xs: "16px", sm: "20px" },
                        lineHeight: { xs: "22px", sm: "26px" },
                        fontWeight: 600,
                    }}
                >
                    {t("auth_download_mobile_app")}
                </Typography>
            </Stack>
            <Stack sx={{ mt: "40px", width: 334, maxWidth: "100%" }}>
                <EmptyStateButton
                    color="accent"
                    onClick={() =>
                        window.open(
                            "https://ente.com/auth/#download-auth",
                            "_blank",
                            "noopener",
                        )
                    }
                    startIcon={
                        <HugeiconsIcon
                            icon={SmartPhone01Icon}
                            size={20}
                            strokeWidth={2}
                        />
                    }
                >
                    {t("download")}
                </EmptyStateButton>
            </Stack>
        </Paper>
    </Stack>
);

const SkeletonBackdrop: React.FC = () => (
    <Box
        aria-hidden
        sx={{
            position: "absolute",
            inset: 0,
            px: { xs: 2, md: 3 },
            pointerEvents: "none",
            opacity: 0.3,
            maskImage: "linear-gradient(#000 10%, transparent 95%)",
            display: "grid",
            gridTemplateColumns:
                "repeat(auto-fill, minmax(min(100%, 340px), 1fr))",
            gridAutoRows: 132,
            gap: 2,
            alignContent: "start",
            "& .MuiSkeleton-root": { bgcolor: "fill.faint", height: "100%" },
        }}
    >
        {Array.from({ length: 18 }, (_, i) => (
            <Skeleton
                key={i}
                variant="rounded"
                animation={false}
                sx={{ borderRadius: "16px" }}
            />
        ))}
    </Box>
);

const EmptyStateButton = styled(FocusVisibleButton)(({ theme }) => ({
    height: 52,
    borderRadius: 20,
    paddingBlock: 14,
    paddingInline: 24,
    fontSize: theme.typography.small.fontSize,
    lineHeight: "20px",
    fontWeight: 500,
    "& .MuiButton-startIcon": { marginRight: 14 },
}));

const Illustration = styled("img")(({ theme }) => ({
    position: "absolute",
    top: -110,
    width: 230,
    height: "auto",
    aspectRatio: "2682 / 2825",
    pointerEvents: "none",
    userSelect: "none",
    [theme.breakpoints.down("sm")]: { top: -96, width: 196 },
}));
