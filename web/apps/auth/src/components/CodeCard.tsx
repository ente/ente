import { generateOTPs, type Code } from "@/services/code";
import { prettyFormatCode } from "@/utils/format";
import { Tick02Icon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import {
    Box,
    ButtonBase,
    Snackbar,
    Stack,
    Typography,
    type SxProps,
    type Theme,
} from "@mui/material";
import { FocusVisibleButton } from "ente-base/components/mui/FocusVisibleButton";
import log from "ente-base/log";
import { t } from "i18next";
import React, { useCallback, useEffect, useState } from "react";
import {
    islandControlDark,
    islandControlLight,
    islandSurfaceLight,
} from "./AuthLayout";

const pinnedBackgroundLight = "#f9ecff";
const pinnedBackgroundDark = "#390c4f";
const pinnedCardShadow =
    "0 7px 2px #00000008, 0 4px 2px #00000017, 0 1px 1px #00000029, 0 0 1px #0000002e";
const progressColor = "#722ed1";
const progressWarningColor = "#ffa500";

const avatarColors = [
    "#f0364c",
    "#6aa82b",
    "#d94fb6",
    "#5048d8",
    "#8b3ff2",
    "#2f7ff2",
    "#16b0c4",
    "#2ea053",
    "#f07a2a",
    "#d9a21b",
];

interface CodeCardProps {
    code: Code;
    timeOffset: number;
}

export const CodeCard: React.FC<CodeCardProps> = ({ code, timeOffset }) => {
    const [otp, setOTP] = useState("");
    const [nextOTP, setNextOTP] = useState("");
    const [errorMessage, setErrorMessage] = useState("");
    const [isCopied, setIsCopied] = useState(false);

    const regen = useCallback(() => {
        try {
            const [m, n] = generateOTPs(code, timeOffset);
            setOTP(m);
            setNextOTP(n);
        } catch (e) {
            setErrorMessage(e instanceof Error ? e.message : String(e));
        }
    }, [code, timeOffset]);

    useEffect(() => {
        regen();

        const periodMs = code.period * 1000;
        const timeToNextCode =
            periodMs - ((Date.now() + timeOffset) % periodMs);

        let interval: ReturnType<typeof setInterval> | undefined;
        const timeout = setTimeout(() => {
            regen();
            interval = setInterval(regen, periodMs);
        }, timeToNextCode);

        return () => {
            clearTimeout(timeout);
            if (interval) clearInterval(interval);
        };
    }, [code, timeOffset, regen]);

    useEffect(() => {
        if (!isCopied) return;
        const timeout = setTimeout(() => setIsCopied(false), 1500);
        return () => clearTimeout(timeout);
    }, [isCopied]);

    const copyCode = () =>
        void navigator.clipboard
            .writeText(otp)
            .then(() => setIsCopied(true))
            .catch((e: unknown) => log.error("Failed to copy code", e));

    if (errorMessage) {
        return <UnparseableCodeCard {...{ code, errorMessage }} />;
    }

    const isPinned = !!code.codeDisplay?.pinned;

    return (
        <ButtonBase
            onClick={copyCode}
            sx={cardSurfaceSx(isPinned, true)}
            aria-label={[code.issuer, code.account, prettyFormatCode(otp)]
                .filter((s) => !!s)
                .join(", ")}
        >
            {isPinned && <PinnedBadge />}
            <Box
                sx={{
                    position: "relative",
                    zIndex: 1,
                    height: "3px",
                    width: "100%",
                }}
            >
                <CodeValidityBar {...{ code, timeOffset }} />
            </Box>
            <Stack sx={{ width: "100%", pt: 1.75, pb: 1.75, px: 2 }}>
                <Stack direction="row" sx={{ gap: 1.5, alignItems: "center" }}>
                    <Stack sx={{ flex: 1, minWidth: 0 }}>
                        <Typography
                            noWrap
                            sx={{
                                fontSize: 14,
                                fontWeight: 600,
                                lineHeight: "20px",
                                letterSpacing: "-0.011em",
                            }}
                        >
                            {code.issuer.trim()}
                        </Typography>
                        <Typography
                            noWrap
                            sx={{
                                fontSize: 12,
                                fontWeight: 500,
                                lineHeight: "16px",
                                color: "text.muted",
                                minHeight: "16px",
                            }}
                        >
                            {code.account?.trim() ?? ""}
                        </Typography>
                    </Stack>
                    <IssuerAvatar issuer={code.issuer} />
                </Stack>
                <Stack
                    direction="row"
                    sx={{
                        mt: 1.25,
                        gap: 1,
                        flexWrap: "wrap",
                        alignItems: "flex-end",
                        justifyContent: "space-between",
                    }}
                >
                    <Typography
                        sx={{
                            whiteSpace: "nowrap",
                            fontFamily: '"Outfit Variable", Outfit, sans-serif',
                            fontSize: 26,
                            fontWeight: 700,
                            lineHeight: "32px",
                            fontVariantNumeric: "tabular-nums",
                            letterSpacing: "0.02em",
                        }}
                    >
                        {prettyFormatCode(otp)}
                    </Typography>
                    {isCopied ? (
                        <Stack
                            direction="row"
                            sx={{
                                gap: 0.5,
                                alignItems: "center",
                                color: progressColor,
                                fontSize: 13,
                                fontWeight: 600,
                                pb: "3px",
                            }}
                        >
                            <HugeiconsIcon
                                icon={Tick02Icon}
                                size={16}
                                strokeWidth={2.5}
                            />
                            {t("copied")}
                        </Stack>
                    ) : (
                        <Stack sx={{ ml: "auto", alignItems: "flex-end" }}>
                            <Typography
                                sx={{
                                    fontSize: 11,
                                    fontWeight: 500,
                                    lineHeight: "14px",
                                    color: "text.faint",
                                }}
                            >
                                {t("auth_next")}
                            </Typography>
                            <Typography
                                noWrap
                                sx={{
                                    fontSize: 12,
                                    fontWeight: 500,
                                    color: "text.faint",
                                    lineHeight: "16px",
                                    fontVariantNumeric: "tabular-nums",
                                }}
                            >
                                {prettyFormatCode(nextOTP)}
                            </Typography>
                        </Stack>
                    )}
                </Stack>
            </Stack>
        </ButtonBase>
    );
};

const cardSurfaceSx =
    (isPinned: boolean, isClickable: boolean): SxProps<Theme> =>
    (theme) => ({
        position: "relative",
        width: "100%",
        display: "flex",
        flexDirection: "column",
        alignItems: "stretch",
        justifyContent: "flex-start",
        textAlign: "left",
        font: "inherit",
        color: "text.base",
        borderRadius: "16px",
        overflow: "hidden",
        backgroundColor: islandSurfaceLight,
        boxShadow: isPinned ? pinnedCardShadow : "none",
        transition:
            "background-color 150ms ease-in-out, box-shadow 150ms ease-in-out",
        "&.Mui-focusVisible": {
            outline: `2px solid ${progressColor}`,
            outlineOffset: "2px",
        },
        ...(isClickable && { "&:hover": { backgroundColor: "#fafafa" } }),
        [theme.breakpoints.up("sm")]: {
            backgroundColor: islandControlLight,
            ...(isClickable && { "&:hover": { backgroundColor: "#ececec" } }),
        },
        ...theme.applyStyles("dark", {
            backgroundColor: "#212121",
            ...(isClickable && { "&:hover": { backgroundColor: "#282828" } }),
            [theme.breakpoints.up("sm")]: {
                backgroundColor: islandControlDark,
                ...(isClickable && {
                    "&:hover": { backgroundColor: "#1b1b1b" },
                }),
            },
        }),
    });

const PinnedBadge: React.FC = () => (
    <>
        <Box
            sx={(theme) => ({
                position: "absolute",
                top: 0,
                right: 0,
                width: 39,
                height: 39,
                clipPath: "polygon(0 0, 100% 0, 100% 100%)",
                backgroundColor: pinnedBackgroundLight,
                ...theme.applyStyles("dark", {
                    backgroundColor: pinnedBackgroundDark,
                }),
            })}
        />
        <Box
            component="img"
            src="/images/pin-card.svg"
            alt=""
            draggable={false}
            sx={{
                position: "absolute",
                top: 6,
                right: 6,
                zIndex: 2,
                width: 12,
                height: 12,
                pointerEvents: "none",
            }}
        />
    </>
);

const IssuerAvatar: React.FC<{ issuer: string }> = ({ issuer }) => {
    const title = issuer.trim();
    if (!title) return null;

    let hash = 0;
    for (let i = 0; i < title.length; i++)
        hash = (hash * 31 + title.charCodeAt(i)) | 0;
    const color = avatarColors[Math.abs(hash) % avatarColors.length];

    return (
        <Box
            aria-hidden
            sx={{
                flexShrink: 0,
                width: 20,
                height: 20,
                borderRadius: "50%",
                display: "flex",
                alignItems: "center",
                justifyContent: "center",
                backgroundColor: color,
                color: "#fff",
                fontSize: 11,
                fontWeight: 600,
                lineHeight: 1,
                textBox: "trim-both cap alphabetic",
            }}
        >
            {title.charAt(0).toUpperCase()}
        </Box>
    );
};

interface CodeValidityBarProps {
    code: Code;
    timeOffset: number;
}

const CodeValidityBar: React.FC<CodeValidityBarProps> = ({
    code,
    timeOffset,
}) => {
    const isCounterBased = code.type == "hotp";
    const [progress, setProgress] = useState(isCounterBased ? 1 : 0);

    useEffect(() => {
        if (isCounterBased) return;
        const periodMs = code.period * 1000;
        const advance = () => {
            const elapsed = (Date.now() + timeOffset) % periodMs;
            setProgress((periodMs - elapsed) / periodMs);
        };
        advance();
        const ticker = setInterval(advance, 16);
        return () => clearInterval(ticker);
    }, [code, timeOffset, isCounterBased]);

    return (
        <Box
            sx={{
                height: "100%",
                width: `${progress * 100}%`,
                backgroundColor:
                    progress > 0.4 ? progressColor : progressWarningColor,
            }}
        />
    );
};

interface UnparseableCodeCardProps {
    code: Code;
    errorMessage: string;
}

const UnparseableCodeCard: React.FC<UnparseableCodeCardProps> = ({
    code,
    errorMessage,
}) => {
    const [openCopied, setOpenCopied] = useState(false);

    const copyRawData = () =>
        void navigator.clipboard.writeText(code.uriString).then(() => {
            setOpenCopied(true);
            setTimeout(() => setOpenCopied(false), 2000);
        });

    return (
        <Box sx={cardSurfaceSx(false, false)}>
            <Stack sx={{ p: 2, gap: 1 }}>
                <Typography sx={{ fontSize: 15, fontWeight: 600 }}>
                    {code.issuer}
                </Typography>
                <Typography variant="small" sx={{ color: "critical.main" }}>
                    {errorMessage}
                </Typography>
                <FocusVisibleButton color="secondary" onClick={copyRawData}>
                    Copy raw data
                </FocusVisibleButton>
                <Snackbar open={openCopied} message={t("copied")} />
            </Stack>
        </Box>
    );
};
