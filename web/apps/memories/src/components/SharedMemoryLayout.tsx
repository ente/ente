import { styled, Typography, useMediaQuery } from "@mui/material";
import type { MouseEventHandler, ReactNode } from "react";
import { ProgressIndicator } from "./PublicMemoryControls";
import {
    BrandLink,
    ENTE_BRAND_TAG_IMAGE_PATH,
    EnteBrandTagImage,
    JoinNowButton,
    MOBILE_LAYOUT_BREAKPOINT_PX,
    PhotoContainer,
    ViewerFooterBar,
    ViewerRoot,
} from "./PublicMemoryViewerShared";
const SHARE_COMPACT_LAYOUT_BREAKPOINT_PX = 960;
const tabletQuery = `(min-width: ${MOBILE_LAYOUT_BREAKPOINT_PX + 1}px) and (max-width: ${SHARE_COMPACT_LAYOUT_BREAKPOINT_PX - 1}px)`;
const SHARE_TABLET_MEDIA_QUERY = `@media ${tabletQuery}`;
export const DESKTOP_MEDIA_MAX_WIDTH_PX = 1360;
const DESKTOP_BACKGROUND_IMAGE_PATH = "/images/memory-lane-bg-desktop.svg";
const MOBILE_BACKGROUND_IMAGE_PATH = "/images/memory-lane-bg-mobile.svg";
const shareHeaderJoinNowButtonSx = {
    borderRadius: "999px",
    fontSize: "16px",
    fontWeight: 700,
    lineHeight: "14px",
    paddingBlock: "18px",
    paddingInline: "32px",
};
const compactShareHeaderJoinNowButtonSx = {
    ...shareHeaderJoinNowButtonSx,
    fontSize: "15px",
    paddingBlock: "13px",
    paddingInline: "24px",
};

interface SharedMemoryHeaderProps {
    title: string;
    date?: string;
    fills?: number[];
    total: number;
    current: number;
    paused: boolean;
    duration: number;
    onComplete?: () => void;
    isVideo?: boolean;
}

export function SharedMemoryHeader({
    title,
    date,
    fills,
    total,
    current,
    paused,
    duration,
    onComplete,
    isVideo,
}: SharedMemoryHeaderProps) {
    const progressIndicator = (
        <ProgressIndicator
            fills={fills}
            total={total}
            current={current}
            paused={paused}
            duration={duration}
            onComplete={onComplete}
            isVideo={isVideo}
            minimal
        />
    );

    return (
        <HeaderSection>
            <HeaderMeta>
                <MemoryTitle variant="h6">{title}</MemoryTitle>
                {!!date && <MemoryDate variant="body">{date}</MemoryDate>}
            </HeaderMeta>
            {progressIndicator}
        </HeaderSection>
    );
}

export function SharedMemoryLayout({
    children,
    header,
    onClick,
    compactLandscape = false,
}: {
    children: ReactNode;
    header: ReactNode;
    onClick?: MouseEventHandler<HTMLDivElement>;
    compactLandscape?: boolean;
}) {
    const short = useMediaQuery("(max-height: 520px)") && compactLandscape;
    const isMobileLayout = useMediaQuery(
        `(max-width: ${MOBILE_LAYOUT_BREAKPOINT_PX}px)`,
    );
    const isTabletShareLayout = useMediaQuery(tabletQuery);
    const joinEnteButton = (
        <JoinNowButton
            variant="contained"
            color="accent"
            disableElevation
            href="https://ente.com/try"
            target="_blank"
            rel="noopener"
            sx={
                isTabletShareLayout
                    ? compactShareHeaderJoinNowButtonSx
                    : shareHeaderJoinNowButtonSx
            }
        >
            Join Ente
        </JoinNowButton>
    );

    return (
        <ViewerRoot onClick={onClick}>
            <BackgroundPattern />
            <ContentContainer
                sx={
                    short
                        ? {
                              "&&": { padding: "8px 12px 10px", gap: "8px" },
                              "& header": {
                                  minHeight: "44px",
                                  paddingInline: "min(24vw, 114px)",
                              },
                              "& header > div:first-of-type": {
                                  padding: 0,
                                  gap: "6px",
                              },
                              "& header h6": {
                                  fontSize: "clamp(15px, 4vw, 22px)",
                                  whiteSpace: "nowrap",
                                  textOverflow: "ellipsis",
                                  overflow: "hidden",
                              },
                              "& header a": { paddingBlock: "4px" },
                              "& header a:last-child": {
                                  paddingInline: "min(3vw,16px)",
                                  fontSize: "clamp(12px, 3vw, 15px)",
                                  minWidth: 0,
                              },
                              "& img[alt='Ente Photos']": { width: "60px" },
                          }
                        : undefined
                }
                style={
                    isMobileLayout && !short
                        ? {
                              maxWidth: "100%",
                              padding:
                                  "24px 0 calc(18px + env(safe-area-inset-bottom, 0px))",
                              gap: "14px",
                          }
                        : undefined
                }
            >
                {isMobileLayout && !short ? (
                    header
                ) : (
                    <TopControls as="header">
                        <TopLeftBrandLink
                            href="https://ente.com"
                            target="_blank"
                            rel="noopener"
                            data-memory-control="true"
                        >
                            <EnteBrandTagImage
                                src={ENTE_BRAND_TAG_IMAGE_PATH}
                                alt="Ente Photos"
                            />
                        </TopLeftBrandLink>

                        {header}

                        <TopRightActions>{joinEnteButton}</TopRightActions>
                    </TopControls>
                )}

                <PhotoContainer
                    onContextMenu={(event) => event.preventDefault()}
                    onDragStart={(event) => event.preventDefault()}
                >
                    {children}
                </PhotoContainer>

                {isMobileLayout && !short && (
                    <ViewerFooterBar style={{ gap: "24px" }}>
                        <BrandLink
                            href="https://ente.com"
                            target="_blank"
                            rel="noopener"
                            data-memory-control="true"
                        >
                            <EnteBrandTagImage
                                src={ENTE_BRAND_TAG_IMAGE_PATH}
                                alt="Ente Photos"
                            />
                        </BrandLink>
                        {joinEnteButton}
                    </ViewerFooterBar>
                )}
            </ContentContainer>
        </ViewerRoot>
    );
}
const BackgroundPattern = styled("div")({
    position: "fixed",
    inset: 0,
    backgroundColor: "#1f1f1f",
    backgroundImage: `url(${DESKTOP_BACKGROUND_IMAGE_PATH})`,
    backgroundRepeat: "no-repeat",
    backgroundSize: "cover",
    backgroundPosition: "center",
    zIndex: 1,
    "&::after": {
        content: '""',
        position: "absolute",
        inset: 0,
        backgroundColor: "rgba(18, 18, 18, 0.72)",
    },
    [`@media (max-width: ${MOBILE_LAYOUT_BREAKPOINT_PX}px)`]: {
        backgroundImage: `url(${MOBILE_BACKGROUND_IMAGE_PATH})`,
        backgroundRepeat: "no-repeat",
        backgroundSize: "cover",
        backgroundPosition: "center",
    },
});

const ContentContainer = styled("div")({
    position: "relative",
    zIndex: 2,
    display: "flex",
    flexDirection: "column",
    alignItems: "center",
    gap: "32px",
    width: "100%",
    maxWidth: `${DESKTOP_MEDIA_MAX_WIDTH_PX}px`,
    minHeight: "100svh",
    height: "100dvh",
    padding: "42px 24px 24px",
    boxSizing: "border-box",
});

const TopControls = styled("div")({
    position: "relative",
    display: "flex",
    alignItems: "center",
    justifyContent: "center",
    minHeight: "64px",
    width: `${DESKTOP_MEDIA_MAX_WIDTH_PX}px`,
    maxWidth: "100%",
    boxSizing: "border-box",
    "@media (max-width: 900px)": { minHeight: "56px" },
    [SHARE_TABLET_MEDIA_QUERY]: { minHeight: "56px", paddingInline: "124px" },
});

const HeaderSection = styled("div")({
    width: "min(100%, 392px)",
    minWidth: 0,
    display: "flex",
    flexDirection: "column",
    alignItems: "center",
    gap: "18px",
    boxSizing: "border-box",
    "@media (max-width: 900px)": { width: "min(100%, 344px)", gap: "14px" },
    [SHARE_TABLET_MEDIA_QUERY]: { width: "min(100%, 296px)", gap: "12px" },
    [`@media (max-width: ${MOBILE_LAYOUT_BREAKPOINT_PX}px)`]: {
        width: "100%",
        gap: "18px",
        padding: "8px 24px",
    },
});

const HeaderMeta = styled("div")({
    display: "flex",
    flexDirection: "column",
    alignItems: "center",
    gap: "6px",
    width: "100%",
    [`@media (max-width: ${MOBILE_LAYOUT_BREAKPOINT_PX}px)`]: { gap: "5px" },
});

const MemoryDate = styled(Typography)({
    color: "rgba(255, 255, 255, 0.72)",
    fontWeight: 500,
    fontSize: "15px",
    lineHeight: 1.2,
    letterSpacing: "0.01em",
    textAlign: "center",
    whiteSpace: "nowrap",
    maxWidth: "100%",
    overflow: "hidden",
    textOverflow: "ellipsis",
    "@media (max-width: 700px)": { fontSize: "14px" },
    [`@media (max-width: ${MOBILE_LAYOUT_BREAKPOINT_PX}px)`]: {
        lineHeight: 1.18,
    },
});

const MemoryTitle = styled(Typography)({
    color: "#fff",
    fontFamily: "'Outfit Variable', sans-serif",
    fontWeight: 800,
    fontSize: "28px",
    lineHeight: 1.15,
    textAlign: "center",
    whiteSpace: "normal",
    overflowWrap: "anywhere",
    maxWidth: "100%",
    "@media (max-width: 900px)": { fontSize: "24px" },
    "@media (max-width: 700px)": { fontSize: "20px", lineHeight: 1.2 },
    [`@media (max-width: ${MOBILE_LAYOUT_BREAKPOINT_PX}px)`]: {
        fontSize: "28px",
        lineHeight: 1.08,
        whiteSpace: "nowrap",
        overflow: "hidden",
        textOverflow: "ellipsis",
    },
});

const TopLeftBrandLink = styled(BrandLink)({
    position: "absolute",
    left: 0,
    top: "50%",
    transform: "translateY(-50%)",
    "& img": { width: "98px" },
    "@media (max-width: 900px)": { "& img": { width: "84px" } },
    [SHARE_TABLET_MEDIA_QUERY]: { "& img": { width: "72px" } },
});

const TopRightActions = styled("div")({
    position: "absolute",
    right: 0,
    top: "50%",
    transform: "translateY(-50%)",
    display: "flex",
    alignItems: "center",
    gap: "16px",
    "@media (max-width: 900px)": { gap: "10px" },
    [SHARE_TABLET_MEDIA_QUERY]: { gap: "8px" },
});
