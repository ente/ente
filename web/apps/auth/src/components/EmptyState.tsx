import { Box, Stack, Typography } from "@mui/material";
import { EnteLogo } from "ente-base/components/EnteLogo";
import React from "react";
import { Trans } from "react-i18next";
import { GetAppPrompt } from "./GetAppPrompt";

export const EmptyState: React.FC = () => (
    <Stack
        sx={{
            flex: 1,
            alignItems: "center",
            justifyContent: "center",
            px: 2,
            py: 4,
            gap: 2,
            textAlign: "center",
            userSelect: "none",
        }}
    >
        <Box
            sx={(theme) => ({
                position: "relative",
                width: { xs: 180, sm: 210 },
                height: { xs: 150, sm: 175 },
                display: "flex",
                justifyContent: "center",
                "&::before": {
                    content: '""',
                    position: "absolute",
                    bottom: 0,
                    left: 0,
                    right: 0,
                    aspectRatio: "1",
                    borderRadius: "50%",
                    backgroundColor: "rgba(143, 51, 214, 0.07)",
                    ...theme.applyStyles("dark", {
                        backgroundColor: "rgba(143, 51, 214, 0.16)",
                    }),
                },
            })}
        >
            <Box
                component="img"
                alt=""
                src="/images/auth-ducky.svg"
                draggable={false}
                sx={{
                    position: "absolute",
                    bottom: 0,
                    width: { xs: 140, sm: 165 },
                    height: "auto",
                    aspectRatio: "2682 / 2825",
                    pointerEvents: "none",
                }}
            />
        </Box>
        <Typography
            sx={{
                mt: 1,
                mb: 1,
                display: "flex",
                alignItems: "center",
                justifyContent: "center",
                gap: { xs: "3px", sm: "7px" },
                color: "text.base",
                fontFamily: "'Outfit Variable', sans-serif",
                fontSize: { xs: 24, sm: 30 },
                lineHeight: 1,
                fontWeight: 700,
                svg: {
                    color: "text.base",
                    height: { xs: 16, sm: 20 },
                    width: { xs: 54, sm: 66 },
                    flexShrink: 0,
                    transform: "translateY(2px)",
                },
            }}
        >
            <Trans
                i18nKey="welcome_to_ente_title"
                components={{ a: <EnteLogo /> }}
            />
        </Typography>
        <GetAppPrompt />
    </Stack>
);
