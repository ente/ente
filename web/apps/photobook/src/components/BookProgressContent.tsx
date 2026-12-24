import { accentGreen } from "@/theme/buttons";
import {
    dialogDescriptionSx,
    dialogHeaderSx,
    dialogTitleSx,
} from "@/theme/dialogs";
import { Box, LinearProgress, Typography } from "@mui/material";
import { useEffect, useRef } from "react";
import type { BookIcon } from "./icons";

export default function BookProgressContent({
    id,
    Icon,
    title,
    description,
    percent,
    progressLabel,
    showPercentage = true,
}: {
    id: string;
    Icon: typeof BookIcon;
    title: string;
    description: string;
    percent: number;
    progressLabel: string;
    showPercentage?: boolean;
}) {
    const titleRef = useRef<HTMLHeadingElement>(null);
    useEffect(() => {
        titleRef.current?.focus({ preventScroll: true });
    }, []);

    return (
        <Box
            sx={{
                gridArea: "1 / 1",
                alignSelf: "center",
                width: "100%",
                minHeight: 300,
                display: "flex",
                flexDirection: "column",
                alignItems: "center",
                p: "34px 16px 16px",
                "@media (prefers-reduced-motion: no-preference)": {
                    animation: "book-progress-in 150ms ease-out 70ms backwards",
                    "@keyframes book-progress-in": {
                        from: { opacity: 0 },
                        to: { opacity: 1 },
                    },
                },
            }}
        >
            <Icon aria-hidden strokeWidth={1.65} sx={{ fontSize: 56 }} />
            <Box sx={{ ...dialogHeaderSx, mt: "22px" }} aria-live="polite">
                <Typography
                    component="h2"
                    ref={titleRef}
                    tabIndex={-1}
                    id={`${id}-title`}
                    sx={{ ...dialogTitleSx, outline: "none" }}
                >
                    {title}
                </Typography>
                <Typography
                    id={`${id}-description`}
                    sx={{ ...dialogDescriptionSx, maxWidth: 306 }}
                >
                    {description}
                </Typography>
            </Box>
            <Box
                sx={{
                    width: "100%",
                    mt: "auto",
                    display: "flex",
                    alignItems: "center",
                    gap: "12px",
                    minHeight: 56,
                    px: "17px",
                    borderRadius: "20px",
                    bgcolor: "#2c2c2c",
                }}
            >
                <LinearProgress
                    aria-label={progressLabel}
                    variant="determinate"
                    value={percent}
                    sx={{
                        flex: 1,
                        height: 6,
                        borderRadius: "3px",
                        bgcolor: "#454545",
                        "& .MuiLinearProgress-bar": {
                            bgcolor: accentGreen,
                            borderRadius: "inherit",
                        },
                    }}
                />
                {showPercentage && (
                    <Typography
                        component="span"
                        aria-hidden
                        sx={{
                            minWidth: "4ch",
                            textAlign: "right",
                            color: "white",
                            fontSize: 14,
                            fontWeight: 500,
                            fontVariantNumeric: "tabular-nums",
                        }}
                    >
                        {percent}%
                    </Typography>
                )}
            </Box>
        </Box>
    );
}
