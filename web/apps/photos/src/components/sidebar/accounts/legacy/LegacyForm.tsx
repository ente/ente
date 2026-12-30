import {
    InputBase,
    Stack,
    Typography,
    type InputBaseProps,
} from "@mui/material";
import {
    v2CancelButtonSx,
    v2HelperSx,
    v2InputSx,
    v2LabelSx,
    v2SubmitButtonSx,
} from "ente-base/components/SingleInput.styles";
import { LoadingButton } from "ente-base/components/mui/LoadingButton";
import { useId } from "react";

export function LegacyField({
    label,
    errorMessage,
    ...props
}: InputBaseProps & { label: string; errorMessage?: string }) {
    const id = useId();
    return (
        <Stack sx={{ gap: 1 }}>
            <Typography component="label" htmlFor={id} sx={v2LabelSx}>
                {label}
            </Typography>
            <InputBase
                {...props}
                id={id}
                error={!!errorMessage}
                inputProps={{
                    ...props.inputProps,
                    "aria-describedby": errorMessage
                        ? id + "-error"
                        : undefined,
                }}
                sx={[
                    v2InputSx,
                    { boxSizing: "border-box", bgcolor: "background.default" },
                    (theme) =>
                        theme.applyStyles("dark", { bgcolor: "#282828" }),
                ]}
            />
            {errorMessage && (
                <Typography
                    role="alert"
                    id={id + "-error"}
                    sx={v2HelperSx(true)}
                >
                    {errorMessage}
                </Typography>
            )}
        </Stack>
    );
}

export function LegacySubmit({
    title,
    color = "accent",
    alignSelf = "flex-end",
    loading,
    disabled,
}: {
    title: string;
    color?: "accent" | "secondary";
    alignSelf?: "flex-start" | "flex-end";
    loading: boolean;
    disabled?: boolean;
}) {
    return (
        <LoadingButton
            type="submit"
            color={color}
            loading={loading}
            disabled={disabled}
            sx={[
                color === "secondary" ? v2CancelButtonSx : v2SubmitButtonSx,
                color === "secondary" && {
                    "&.Mui-disabled": {
                        bgcolor: "fill.faint",
                        color: "text.muted",
                    },
                },
                { alignSelf, flex: "none", minWidth: 100 },
            ]}
        >
            {title}
        </LoadingButton>
    );
}
