import { AuthLayout } from "@/components/AuthLayout";
import { CodeCard } from "@/components/CodeCard";
import { EmptyState } from "@/components/EmptyState";
import { masterKeyFromSession } from "@/services/account-keys";
import type { Code } from "@/services/code";
import { getAuthCodesAndTimeOffset } from "@/services/remote";
import { Box, Stack, Typography } from "@mui/material";
import { sessionExpiredDialogAttributes } from "ente-accounts/components/utils/dialog";
import { stashRedirect } from "ente-accounts/services/redirect";
import { LoadingIndicator } from "ente-base/components/loaders";
import { FocusVisibleButton } from "ente-base/components/mui/FocusVisibleButton";
import { useBaseContext } from "ente-base/context";
import { isHTTP401Error } from "ente-base/http";
import log from "ente-base/log";
import { t } from "i18next";
import { useRouter } from "next/router";
import React, { useEffect, useState } from "react";

const Page: React.FC = () => {
    const { logout, showMiniDialog } = useBaseContext();

    const router = useRouter();
    const [codes, setCodes] = useState<Code[]>([]);
    const [timeOffset, setTimeOffset] = useState(0);
    const [hasFetched, setHasFetched] = useState(false);
    const [searchTerm, setSearchTerm] = useState("");

    useEffect(() => {
        const fetchCodes = async () => {
            const masterKey = await masterKeyFromSession();
            if (!masterKey) {
                stashRedirect("/auth");
                void router.push("/");
                return;
            }

            try {
                const { codes, timeOffset } =
                    await getAuthCodesAndTimeOffset(masterKey);
                setCodes(codes);
                setTimeOffset(timeOffset ?? 0);
            } catch (e) {
                log.error("Failed to fetch codes", e);
                if (isHTTP401Error(e))
                    showMiniDialog(sessionExpiredDialogAttributes(logout));
            }
            setHasFetched(true);
        };
        void fetchCodes();
    }, [router, logout, showMiniDialog]);

    const lcSearch = searchTerm.toLowerCase();
    const filteredCodes = codes.filter(
        (code) =>
            code.issuer.toLowerCase().includes(lcSearch) ||
            code.account?.toLowerCase().includes(lcSearch) ||
            code.codeDisplay?.note?.toLowerCase().includes(lcSearch),
    );

    if (!hasFetched) {
        return <LoadingIndicator />;
    }

    return (
        <AuthLayout searchTerm={searchTerm} onSearchTermChange={setSearchTerm}>
            {codes.length == 0 ? (
                <EmptyState />
            ) : (
                <Stack
                    sx={{ flex: 1, px: { xs: 2, md: 3 }, pb: { xs: 2, md: 3 } }}
                >
                    {filteredCodes.length == 0 ? (
                        <Typography
                            sx={{
                                textAlign: "center",
                                mt: 6,
                                color: "text.muted",
                            }}
                        >
                            {t("no_results")}
                        </Typography>
                    ) : (
                        <Box
                            sx={{
                                display: "grid",
                                gridTemplateColumns:
                                    "repeat(auto-fill, minmax(min(100%, 340px), 1fr))",
                                gap: 2,
                            }}
                        >
                            {filteredCodes.map((code) => (
                                <CodeCard
                                    key={code.id}
                                    {...{ code, timeOffset }}
                                />
                            ))}
                        </Box>
                    )}
                    <Footer />
                </Stack>
            )}
        </AuthLayout>
    );
};

export default Page;

const Footer: React.FC = () => (
    <Stack
        sx={{
            mt: "auto",
            pt: 6,
            gap: 1.5,
            alignItems: "center",
            textAlign: "center",
        }}
    >
        <Typography sx={{ fontSize: 14, fontWeight: 500, color: "text.muted" }}>
            {t("auth_download_mobile_app")}
        </Typography>
        <FocusVisibleButton
            color="secondary"
            onClick={() =>
                window.open(
                    "https://ente.com/auth/#download-auth",
                    "_blank",
                    "noopener",
                )
            }
            sx={{
                minWidth: 0,
                height: 36,
                px: 2,
                borderRadius: "12px",
                fontSize: 14,
                fontWeight: 600,
            }}
        >
            {t("download")}
        </FocusVisibleButton>
    </Stack>
);
