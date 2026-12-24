import { InformationCircleIcon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import { CircularProgress, styled, type ModalProps } from "@mui/material";
import { isExtension } from "ente-base/app";
import { ensureOk } from "ente-base/http";
import { getKVS, removeKV, setKV } from "ente-base/kv";
import log from "ente-base/log";
import { useFormik } from "formik";
import { t } from "i18next";
import React, { useEffect, useState } from "react";
import { z } from "zod";
import {
    AuthDialog,
    AuthDialogHeader,
    AuthDialogText,
    AuthDialogTitle,
} from "./AuthDialog";
import { Button } from "./Button";
import {
    authBodyTypography,
    authDialogContentLayout,
    authFocusRing,
} from "./styles";
import { TextField } from "./TextField";

interface DevSettingsDialogProps {
    open: boolean;
    onClose: () => void;
}

export function DevSettingsDialog({
    open,
    onClose,
}: DevSettingsDialogProps): React.JSX.Element {
    const handleDialogClose: ModalProps["onClose"] = (_, reason) => {
        if (reason != "backdropClick") onClose();
    };

    return (
        <AuthDialog
            open={open}
            onClose={handleDialogClose}
            ariaLabelledby="developer-settings-title"
        >
            <Contents {...{ open, onClose }} />
        </AuthDialog>
    );
}

const Contents: React.FC<DevSettingsDialogProps> = ({ open, onClose }) => {
    // This boundary reloads the stored origin on every dialog open.
    // Form stays separate because Formik cannot await initial values.
    const [initialAPIOrigin, setInitialAPIOrigin] = useState<
        string | undefined
    >();

    useEffect(() => {
        if (!open) {
            setInitialAPIOrigin(undefined);
            return;
        }

        let cancelled = false;
        void getKVS("apiOrigin").then((origin) => {
            if (!cancelled) setInitialAPIOrigin(origin ?? "");
        });
        return () => {
            cancelled = true;
        };
    }, [open]);

    if (initialAPIOrigin === undefined) return <></>;

    return <Form {...{ initialAPIOrigin, onClose }} />;
};

interface FormProps {
    initialAPIOrigin: string;
    onClose: () => void;
}

const Form: React.FC<FormProps> = ({ initialAPIOrigin, onClose }) => {
    const formik = useFormik({
        initialValues: { apiOrigin: initialAPIOrigin },
        validate: ({ apiOrigin }) => {
            if (apiOrigin && !isValidEndpoint(apiOrigin)) {
                return { apiOrigin: "Invalid endpoint" };
            }
            return {};
        },
        onSubmit: async (values, { setSubmitting, setErrors }) => {
            try {
                await updateAPIOrigin(values.apiOrigin.trim());
            } catch (e) {
                setErrors({
                    apiOrigin: e instanceof Error ? e.message : String(e),
                });
                return;
            }

            setSubmitting(false);
            onClose();
        },
    });

    const error =
        formik.touched.apiOrigin && formik.errors.apiOrigin
            ? formik.errors.apiOrigin
            : undefined;

    const isChecking = formik.isSubmitting;
    const trimmedValue = formik.values.apiOrigin.trim();
    const canSave =
        !isChecking &&
        (!trimmedValue || isValidEndpoint(trimmedValue)) &&
        !(trimmedValue == "" && initialAPIOrigin == "");

    return (
        <FormRoot onSubmit={formik.handleSubmit}>
            <AuthDialogHeader>
                <AuthDialogTitle id="developer-settings-title">
                    {t("developer_settings")}
                </AuthDialogTitle>
                <AuthDialogText>
                    {t("auth_developer_settings_subtitle")}
                </AuthDialogText>
            </AuthDialogHeader>
            <TextField
                name="apiOrigin"
                label={t("server_endpoint")}
                value={formik.values.apiOrigin}
                onChange={formik.handleChange}
                onBlur={formik.handleBlur}
                placeholder="https://api.example.org"
                autoFocus
                disabled={isChecking}
                error={Boolean(error)}
                helperText={
                    error == "Invalid endpoint"
                        ? t(
                              isExtension
                                  ? "auth_extension_endpoint_invalid_url"
                                  : "auth_endpoint_invalid_url",
                          )
                        : error
                          ? t("auth_endpoint_unreachable")
                          : undefined
                }
                trailing={
                    <InfoLink
                        href="https://ente.com/help/self-hosting/installation/post-install/#step-6-configure-apps-to-use-your-server"
                        target="_blank"
                        rel="noopener"
                        aria-label={t("more_information")}
                    >
                        <HugeiconsIcon
                            icon={InformationCircleIcon}
                            size={20}
                            strokeWidth={2}
                            aria-hidden="true"
                        />
                    </InfoLink>
                }
            />
            {isChecking && (
                <StatusPill role="status">
                    <CircularProgress
                        size={18}
                        sx={{ color: "var(--auth-ui-primary)" }}
                    />
                    <span>{t("auth_endpoint_checking")}</span>
                </StatusPill>
            )}
            <ButtonRow>
                <Button
                    type="submit"
                    variant="primary"
                    fullWidth
                    disabled={!canSave}
                >
                    {t("save")}
                </Button>
                <Button variant="secondary" fullWidth onClick={onClose}>
                    {t("cancel")}
                </Button>
            </ButtonRow>
        </FormRoot>
    );
};

const isValidEndpoint = (origin: string) => {
    try {
        const { protocol, hostname } = new URL(origin);
        if (isExtension && protocol == "http:")
            return hostname == "localhost" || hostname == "127.0.0.1";
        return protocol == "http:" || protocol == "https:";
    } catch {
        return false;
    }
};

const updateAPIOrigin = async (origin: string) => {
    if (!origin) {
        await removeKV("apiOrigin");
        return;
    }

    const res = await fetch(`${origin}/ping`);
    ensureOk(res);
    try {
        PingResponse.parse(await res.json());
    } catch (e) {
        log.error("Invalid response", e);
        throw new Error("Invalid response", { cause: e });
    }

    await setKV("apiOrigin", origin);
};

const PingResponse = z.object({ message: z.enum(["pong"]) });

const FormRoot = styled("form")(authDialogContentLayout);

const InfoLink = styled("a")({
    width: "20px",
    height: "20px",
    flex: "0 0 20px",
    display: "inline-flex",
    alignItems: "center",
    justifyContent: "center",
    borderRadius: "4px",
    color: "var(--auth-ui-text-faint)",
    "&:hover": { color: "var(--auth-ui-text-muted)" },
    "&:focus-visible": authFocusRing,
});

const StatusPill = styled("div")({
    ...authBodyTypography,
    display: "flex",
    alignItems: "center",
    gap: "10px",
    padding: "12px 14px",
    borderRadius: "20px",
    backgroundColor: "var(--auth-ui-button-secondary)",
    boxShadow: "inset 0 0 0 1px var(--auth-ui-stroke)",
    color: "var(--auth-ui-text-muted)",
    "& > svg, & > .MuiCircularProgress-root": { flexShrink: 0 },
});

const ButtonRow = styled("div")({ display: "flex", gap: "12px" });
