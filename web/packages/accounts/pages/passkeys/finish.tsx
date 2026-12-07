import {
    checkPasskeyVerificationStatus,
    saveCredentialsAndNavigateTo,
} from "ente-accounts/services/passkey";
import { LoadingIndicator } from "ente-base/components/loaders";
import log from "ente-base/log";
import { nullToUndefined } from "ente-utils/transform";
import { useRouter } from "next/router";
import React, { useEffect } from "react";

// The passkey finish step must run in the app that invoked the passkey flow:
// it saves the obtained credentials to local storage, which is tied to the
// origin.
const Page: React.FC = () => {
    const router = useRouter();

    useEffect(() => {
        const searchParams = new URLSearchParams(window.location.search);
        const passkeySessionID = searchParams.get("passkeySessionID");
        if (!passkeySessionID) return;

        void fetchCredentialsAndNavigateTo(passkeySessionID).then((slug) =>
            router.replace(slug),
        );
    }, [router]);

    return <LoadingIndicator />;
};

export default Page;

const fetchCredentialsAndNavigateTo = async (passkeySessionID: string) => {
    const inflightPasskeySessionID = nullToUndefined(
        sessionStorage.getItem("inflightPasskeySessionID"),
    );

    if (
        !inflightPasskeySessionID ||
        passkeySessionID != inflightPasskeySessionID
    ) {
        // This is a stale or unexpected redirect. Do not change any state;
        // just send the user back home.
        log.info(
            `Ignoring redirect for unexpected passkeySessionID ${passkeySessionID}`,
        );
        return "/";
    }

    try {
        const response = await checkPasskeyVerificationStatus(passkeySessionID);
        if (response) return await saveCredentialsAndNavigateTo(response);
    } catch (e) {
        log.error("Failed to fetch the passkey verification result", e);
    }
    return "/";
};
