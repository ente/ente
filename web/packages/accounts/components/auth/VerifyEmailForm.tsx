import { styled } from "@mui/material";
import type { VerifyEmailPresentationProps } from "ente-accounts/pages/verify";
import log from "ente-base/log";
import { useFormik } from "formik";
import { t } from "i18next";
import type React from "react";
import { Trans } from "react-i18next";
import { Button } from "./Button";
import { Form } from "./Form";
import { FormFields } from "./FormFields";
import { FormFooter } from "./FormFooter";
import { Message } from "./Message";
import { OTPField } from "./OTPField";
import { ScreenHeader } from "./ScreenHeader";
import { TextLink } from "./TextLink";

const completeCodePattern = /^\d{6}$/;

export function VerifyEmailForm({
    email,
    resend,
    resendSeconds,
    resendError,
    onSubmit,
    onResend,
    onChangeEmail,
}: VerifyEmailPresentationProps): React.JSX.Element {
    const formik = useFormik({
        initialValues: { code: "" },
        onSubmit: async ({ code }, { setFieldError }) => {
            function setCodeError(message: string) {
                setFieldError("code", message);
            }

            if (!completeCodePattern.test(code)) {
                setCodeError(t("required"));
                return;
            }

            try {
                await onSubmit(code, setCodeError);
            } catch (error) {
                log.error("Failed to submit email verification code", error);
                setCodeError(t("generic_error"));
            }
        },
    });

    function handleCodeChange(code: string) {
        const shouldAutoSubmit =
            !completeCodePattern.test(formik.values.code) &&
            completeCodePattern.test(code);

        void formik.setFieldValue("code", code).then(() => {
            if (shouldAutoSubmit && !formik.isSubmitting) {
                void formik.submitForm();
            }
        });
    }

    const resendLabel =
        resend === "sending"
            ? t("status_sending")
            : resendSeconds > 0
              ? t("resend_code_in", { seconds: resendSeconds })
              : t("resend_code");

    return (
        <>
            <ScreenHeader
                title={t("auth_check_inbox")}
                subtitle={
                    <Trans
                        i18nKey="auth_verification_code_sent_to"
                        components={{ a: <Email /> }}
                        values={{ email }}
                    />
                }
            />
            <Form onSubmit={formik.handleSubmit}>
                <FormFields>
                    <OTPField
                        name="code"
                        label={t("verification_code")}
                        value={formik.values.code}
                        onChange={handleCodeChange}
                        error={Boolean(formik.errors.code)}
                        disabled={formik.isSubmitting}
                        autoFocus
                    />
                    <Message kind="error" visible={Boolean(formik.errors.code)}>
                        {formik.errors.code}
                    </Message>
                    {resendError ? (
                        <Message kind="error">{resendError}</Message>
                    ) : resend === "sent" && resendSeconds > 0 ? (
                        <Message kind="success">{t("status_sent")}</Message>
                    ) : null}
                </FormFields>
                <FormFooter>
                    <Button
                        fullWidth
                        type="submit"
                        loading={formik.isSubmitting}
                    >
                        {t("verify")}
                    </Button>
                    <FooterLinks>
                        <TextLink
                            onClick={onResend}
                            disabled={resend === "sending" || resendSeconds > 0}
                        >
                            {resendLabel}
                        </TextLink>
                        <TextLink onClick={onChangeEmail}>
                            {t("change_email")}
                        </TextLink>
                    </FooterLinks>
                </FormFooter>
            </Form>
        </>
    );
}

const Email = styled("strong")({
    color: "var(--auth-ui-text)",
    wordBreak: "break-word",
});

const FooterLinks = styled("div")({
    display: "flex",
    justifyContent: "space-between",
    gap: "16px",
});
