import { useAuthPageConfig } from "ente-accounts/components/auth/AuthPageProvider";
import { LoginFrame } from "ente-accounts/components/auth/LoginFrame";
import { LoginContents } from "ente-accounts/components/LoginContents";
import { savedPartialLocalUser } from "ente-accounts/services/accounts-db";
import { LoadingIndicator } from "ente-base/components/loaders";
import { customAPIHost } from "ente-base/origins";
import { useRouter } from "next/router";
import React, { useCallback, useEffect, useState } from "react";

const Page: React.FC = () => {
    const { Shell, keepLoginLoadingOnRedirect } = useAuthPageConfig();
    const [loading, setLoading] = useState(true);
    const [host, setHost] = useState<string | undefined>(undefined);

    const router = useRouter();

    const refreshHost = useCallback(
        () => void customAPIHost().then(setHost),
        [],
    );

    useEffect(() => {
        refreshHost();
        if (savedPartialLocalUser()?.email) {
            void router.replace("/verify");
            if (keepLoginLoadingOnRedirect) return;
        }
        setLoading(false);
    }, [router, refreshHost, keepLoginLoadingOnRedirect]);

    const onSignUp = useCallback(() => void router.push("/signup"), [router]);

    if (loading) return <LoadingIndicator />;

    return (
        <LoginFrame onHostChanged={refreshHost}>
            <Shell>
                <LoginContents {...{ host, onSignUp }} />
            </Shell>
        </LoginFrame>
    );
};

export default Page;
