import { AuthLayout, groundDark, groundLight } from "@/components/AuthLayout";
import { AuthShell } from "@/components/AuthShell";
import { CodeCard } from "@/components/CodeCard";
import { EmptyState } from "@/components/EmptyState";
import { GetAppPrompt } from "@/components/GetAppPrompt";
import { masterKeyFromSession } from "@/services/account-keys";
import type { Code } from "@/services/code";
import {
    closeExtensionSignIn,
    finishExtensionSignIn,
    isExtensionPopup,
    openExtensionSignIn,
} from "@/services/extension";
import { popupCodes } from "@/services/extension-cache";
import {
    getAuthCodesAndTimeOffset,
    getAuthenticatorKey,
} from "@/services/remote";
import OpenInNewIcon from "@mui/icons-material/OpenInNew";
import { Box, Button, Stack, Typography } from "@mui/material";
import { Button as AuthButton } from "ente-accounts/components/auth/Button";
import { ScreenHeader } from "ente-accounts/components/auth/ScreenHeader";
import { sessionExpiredDialogAttributes } from "ente-accounts/components/utils/dialog";
import { savedLocalUser } from "ente-accounts/services/accounts-db";
import { stashRedirect } from "ente-accounts/services/redirect";
import { isExtension } from "ente-base/app";
import { LoadingIndicator } from "ente-base/components/loaders";
import { useBaseContext } from "ente-base/context";
import { isHTTP401Error } from "ente-base/http";
import log from "ente-base/log";
import { t } from "i18next";
import dynamic from "next/dynamic";
import { useRouter } from "next/router";
import React, { useCallback, useEffect, useState } from "react";

const ExtensionUnlock = dynamic(() => import("@/components/ExtensionUnlock"), {
    loading: () => <LoadingIndicator />,
});

const Page: React.FC = () => {
    const { logout, showMiniDialog, onGenericError } = useBaseContext();

    const router = useRouter();
    const [userEmail, setUserEmail] = useState<string>();
    const [codes, setCodes] = useState<Code[]>([]);
    const [timeOffset, setTimeOffset] = useState(0);
    const [searchTerm, setSearchTerm] = useState("");
    const [view, setView] = useState<
        | "loading"
        | "login"
        | "unlock"
        | "signed-in"
        | "expired"
        | "error"
        | "codes"
    >("loading");

    const fetchCodes = useCallback(async () => {
        setView("loading");
        try {
            setUserEmail(savedLocalUser()?.email);
            let result;
            if (isExtensionPopup()) {
                result = await popupCodes(({ codes, timeOffset }) => {
                    setCodes(codes);
                    setTimeOffset(timeOffset ?? 0);
                    setView("codes");
                });
                if (typeof result === "string") {
                    setCodes([]);
                    setView(result);
                    return;
                }
            } else {
                const masterKey = await masterKeyFromSession();
                if (!masterKey) {
                    stashRedirect("/auth");
                    void router.push("/");
                    return;
                }
                if (isExtension) {
                    const signedIn = await finishExtensionSignIn(masterKey);
                    setView(signedIn ? "signed-in" : "expired");
                    return;
                }
                const authenticatorKey = await getAuthenticatorKey(masterKey);
                result = await getAuthCodesAndTimeOffset(authenticatorKey);
            }
            setCodes(result.codes);
            setTimeOffset(result.timeOffset ?? 0);
        } catch (e) {
            log.error("Failed to fetch codes", e);
            if (isHTTP401Error(e)) {
                if (isExtensionPopup()) {
                    setCodes([]);
                    setView("login");
                }
                showMiniDialog(sessionExpiredDialogAttributes(logout));
                return;
            }
            if (isExtension) {
                setView("error");
                return;
            }
        }
        setView("codes");
    }, [router, logout, showMiniDialog]);

    useEffect(() => void fetchCodes(), [fetchCodes]);

    if (view === "loading") return <LoadingIndicator />;

    const isPopup = isExtensionPopup();
    if (view === "signed-in" || view === "expired") {
        const expired = view === "expired";
        return (
            <AuthShell>
                <ScreenHeader
                    title={
                        expired
                            ? t("auth_extension_sign_in_expired")
                            : t("auth_extension_signed_in")
                    }
                    subtitle={
                        expired
                            ? t("auth_extension_restart_sign_in")
                            : t("auth_extension_open_codes")
                    }
                />
                <AuthButton
                    fullWidth
                    onClick={() =>
                        void closeExtensionSignIn().catch(onGenericError)
                    }
                >
                    {expired ? t("close") : t("done")}
                </AuthButton>
            </AuthShell>
        );
    }

    if (view === "unlock") {
        return (
            <Box sx={{ width: 400 }}>
                <ExtensionUnlock onUnlock={() => void fetchCodes()} />
            </Box>
        );
    }

    if (view === "login") {
        return (
            <Box sx={{ width: 400 }}>
                <AuthShell viewportHeight="auto">
                    <AuthButton
                        fullWidth
                        onClick={() =>
                            void openExtensionSignIn().catch(onGenericError)
                        }
                    >
                        {t("login")}
                        <OpenInNewIcon
                            sx={{
                                ml: 1,
                                fontSize: 18,
                                verticalAlign: "middle",
                            }}
                        />
                    </AuthButton>
                </AuthShell>
            </Box>
        );
    }

    if (view === "error" && !isPopup) {
        return (
            <AuthShell>
                <Typography role="alert">{t("generic_error_retry")}</Typography>
                <AuthButton fullWidth onClick={() => void fetchCodes()}>
                    {t("retry")}
                </AuthButton>
            </AuthShell>
        );
    }

    const lcSearch = searchTerm.toLowerCase();
    const filteredCodes = codes.filter(
        (code) =>
            code.issuer.toLowerCase().includes(lcSearch) ||
            code.account?.toLowerCase().includes(lcSearch) ||
            code.codeDisplay?.note?.toLowerCase().includes(lcSearch),
    );

    const layout = (
        <AuthLayout
            userEmail={userEmail}
            searchTerm={searchTerm}
            onSearchTermChange={setSearchTerm}
        >
            {view === "error" ? (
                <Stack
                    sx={{
                        flex: 1,
                        alignItems: "center",
                        justifyContent: "center",
                        gap: 2,
                        p: 3,
                    }}
                >
                    <Typography role="alert" variant="h6">
                        {t("auth_load_codes_failed")}
                    </Typography>
                    <Button
                        variant="contained"
                        onClick={() => void fetchCodes()}
                    >
                        {t("retry")}
                    </Button>
                </Stack>
            ) : codes.length == 0 ? (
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
                                    {...{ code, timeOffset }}
                                />
                            ))}
                        </Box>
                    )}
                    {!isPopup && <Footer />}
                </Stack>
            )}
        </AuthLayout>
    );
    return isPopup ? (
        <Box sx={{ width: 400, height: 600 }}>{layout}</Box>
    ) : (
        layout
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
