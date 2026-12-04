import ChevronRightIcon from "@mui/icons-material/ChevronRight";
import { t } from "i18next";
import { useRouter } from "next/router";
import React, { useEffect, useState } from "react";
import { LockerAuthenticateUser } from "../auth/LockerAuthenticateUser";
import { LockerRecoveryKeyDrawer } from "./LockerRecoveryKeyDrawer";
import { LockerSidebarCardButton } from "./LockerSidebarCardButton";
import {
    LockerNestedSettingsLevel,
    LockerTitledNestedSidebarDrawer,
    type LockerNestedSidebarDrawerVisibilityProps,
} from "./LockerSidebarShell";

type AuthenticatedAccountAction =
    "recoveryKey" | "changePassword" | "changeEmail";

export const LockerAccountDrawer: React.FC<
    LockerNestedSidebarDrawerVisibilityProps & { email?: string }
> = ({ open, onClose, onRootClose, email }) => {
    const router = useRouter();
    const [isRecoveryKeyOpen, setIsRecoveryKeyOpen] = useState(false);
    const [authenticatedAction, setAuthenticatedAction] =
        useState<AuthenticatedAccountAction>();

    useEffect(() => {
        if (!open) {
            setIsRecoveryKeyOpen(false);
            setAuthenticatedAction(undefined);
        }
    }, [open]);

    const handleRootClose = () => {
        setIsRecoveryKeyOpen(false);
        setAuthenticatedAction(undefined);
        onClose();
        onRootClose();
    };

    const authenticateBefore = (action: AuthenticatedAccountAction) => {
        setAuthenticatedAction(action);
    };

    const handleNavigate = (path: string) => {
        handleRootClose();
        void router.push(path);
    };

    const handleAuthenticatedAction = () => {
        switch (authenticatedAction) {
            case "recoveryKey":
                setIsRecoveryKeyOpen(true);
                break;
            case "changePassword":
                handleNavigate("/change-password");
                break;
            case "changeEmail":
                handleNavigate("/change-email");
                break;
        }
        setAuthenticatedAction(undefined);
    };

    return (
        <>
            <LockerTitledNestedSidebarDrawer
                {...{ open, onClose }}
                onRootClose={handleRootClose}
                title={t("account")}
            >
                <LockerSidebarCardButton
                    label={t("change_email")}
                    subtitle={email}
                    endIcon={<ChevronRightIcon />}
                    onClick={() => authenticateBefore("changeEmail")}
                />
                <LockerSidebarCardButton
                    label={t("recovery_key")}
                    endIcon={<ChevronRightIcon />}
                    onClick={() => authenticateBefore("recoveryKey")}
                />
                <LockerSidebarCardButton
                    label={t("change_password")}
                    endIcon={<ChevronRightIcon />}
                    onClick={() => authenticateBefore("changePassword")}
                />
            </LockerTitledNestedSidebarDrawer>

            <LockerAuthenticateUser
                open={!!authenticatedAction}
                onClose={() => setAuthenticatedAction(undefined)}
                onAuthenticate={handleAuthenticatedAction}
            />

            <LockerNestedSettingsLevel>
                <LockerRecoveryKeyDrawer
                    open={isRecoveryKeyOpen}
                    onClose={() => setIsRecoveryKeyOpen(false)}
                    onRootClose={handleRootClose}
                />
            </LockerNestedSettingsLevel>
        </>
    );
};
