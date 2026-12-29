import { Stack } from "@mui/material";
import { PasswordStrengthHint } from "ente-accounts/components/PasswordStrength";
import { estimatePasswordStrength } from "ente-accounts/utils/password";
import { ShowHidePasswordInputAdornment } from "ente-base/components/mui/PasswordInputAdornment";
import type { LegacyRecoverySession } from "ente-contacts/legacy/types";
import { t } from "i18next";
import React, { useMemo, useState } from "react";
import { LegacyField, LegacySubmit } from "./LegacyForm";
import { LegacyPageFrame } from "./LegacyPageFrame";

interface LegacyResetPasswordPageProps {
    session: LegacyRecoverySession;
    isSubmitting: boolean;
    onRootClose: () => void;
    onBack: () => void;
    onSubmit: (password: string) => Promise<void>;
}

export const LegacyResetPasswordPage: React.FC<
    LegacyResetPasswordPageProps
> = ({ session, isSubmitting, onBack, onRootClose, onSubmit }) => {
    const email = session.user.email;
    const [password, setPassword] = useState("");
    const [confirmPassword, setConfirmPassword] = useState("");
    const [showPassword, setShowPassword] = useState(false);
    const [showConfirmPassword, setShowConfirmPassword] = useState(false);
    const [errorMessage, setErrorMessage] = useState<string | undefined>();

    const passwordMismatch =
        !!confirmPassword && password !== confirmPassword
            ? t("password_mismatch")
            : undefined;
    const strength = useMemo(
        () => estimatePasswordStrength(password),
        [password],
    );

    const canSubmit =
        !!password &&
        !!confirmPassword &&
        strength !== "weak" &&
        password === confirmPassword &&
        !isSubmitting;

    const handleSubmit = async () => {
        setErrorMessage(undefined);
        try {
            await onSubmit(password);
        } catch {
            setErrorMessage(t("generic_error_retry"));
        }
    };

    return (
        <LegacyPageFrame
            title={t("legacy_reset_password")}
            caption={email}
            onRootClose={onRootClose}
            description={t("legacy_password_hint")}
            onBack={onBack}
        >
            <Stack
                component="form"
                onSubmit={(event) => {
                    event.preventDefault();
                    if (canSubmit) void handleSubmit();
                }}
                sx={{ gap: 2.5 }}
            >
                <input
                    hidden
                    name="email"
                    type="email"
                    autoComplete="username"
                    readOnly
                    value={email}
                />
                <Stack>
                    <LegacyField
                        label={t("password")}
                        type={showPassword ? "text" : "password"}
                        autoComplete="new-password"
                        value={password}
                        onChange={(event) => {
                            setPassword(event.target.value);
                            setErrorMessage(undefined);
                        }}
                        disabled={isSubmitting}
                        endAdornment={
                            <ShowHidePasswordInputAdornment
                                showPassword={showPassword}
                                onToggle={() =>
                                    setShowPassword((value) => !value)
                                }
                            />
                        }
                    />
                    {password && (
                        <PasswordStrengthHint
                            password={password}
                            strength={strength}
                        />
                    )}
                </Stack>
                <LegacyField
                    disabled={isSubmitting}
                    label={t("confirm_password")}
                    type={showConfirmPassword ? "text" : "password"}
                    autoComplete="new-password"
                    value={confirmPassword}
                    onChange={(event) => {
                        setConfirmPassword(event.target.value);
                        setErrorMessage(undefined);
                    }}
                    errorMessage={passwordMismatch ?? errorMessage}
                    endAdornment={
                        <ShowHidePasswordInputAdornment
                            showPassword={showConfirmPassword}
                            onToggle={() =>
                                setShowConfirmPassword((value) => !value)
                            }
                        />
                    }
                />
                <LegacySubmit
                    alignSelf="flex-start"
                    title={t("legacy_reset_password")}
                    loading={isSubmitting}
                    disabled={!canSubmit}
                />
            </Stack>
        </LegacyPageFrame>
    );
};
