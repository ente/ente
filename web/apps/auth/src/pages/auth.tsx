import { AuthLayout, groundDark, groundLight } from "@/components/AuthLayout";
import { CodeCard } from "@/components/CodeCard";
import { EmptyState } from "@/components/EmptyState";
import { GetAppPrompt } from "@/components/GetAppPrompt";
import { masterKeyFromSession } from "@/services/account-keys";
import type { Code } from "@/services/code";
import { issuerIcon, loadIssuerIcons, type IssuerIcon } from "@/services/icons";
import { getAuthCodesAndTimeOffset } from "@/services/remote";
import { Box, Stack, Typography } from "@mui/material";
import { sessionExpiredDialogAttributes } from "ente-accounts/components/utils/dialog";
import { stashRedirect } from "ente-accounts/services/redirect";
import { LoadingIndicator } from "ente-base/components/loaders";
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
    const [icons, setIcons] = useState<Map<string, IssuerIcon>>();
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

    useEffect(() => {
        if (codes.length && !icons)
            void loadIssuerIcons()
                .then(setIcons)
                .catch((e: unknown) =>
                    log.error("Failed to load issuer icons", e),
                );
    }, [codes, icons]);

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
                    sx={{ flex: 1, px: { xs: 2, sm: 3 }, pt: { xs: 1, sm: 3 } }}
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
                                "--gap": { xs: "12px", sm: "20px" },
                                gridTemplateColumns:
                                    "repeat(auto-fill, minmax(min(100%, max(340px, (100% - 3 * var(--gap)) / 4)), 1fr))",
                                gap: "var(--gap)",
                            }}
                        >
                            {filteredCodes.map((code) => (
                                <CodeCard
                                    key={code.id}
                                    icon={icons && issuerIcon(icons, code)}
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
    <Box
        sx={(theme) => ({
            mt: "auto",
            pt: 6,
            pb: { xs: 2, sm: 3 },
            [theme.breakpoints.down("sm")]: {
                position: "sticky",
                bottom: 0,
                zIndex: 3,
                mx: -2,
                pt: 6,
                background: `linear-gradient(to bottom, transparent, ${groundLight} 32px)`,
                ...theme.applyStyles("dark", {
                    background: `linear-gradient(to bottom, transparent, ${groundDark} 32px)`,
                }),
            },
        })}
    >
        <GetAppPrompt />
    </Box>
);
