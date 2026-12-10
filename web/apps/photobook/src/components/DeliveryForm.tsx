import { checkDelivery, type DeliveryDestination } from "@/lib/checkout";
import {
    countriesRequiringPostcode,
    deliveryCountries,
} from "@/lib/deliveryCountries";
import type { PrintBinding } from "@/lib/printProducts";
import {
    dialogActionSx,
    dialogCloseButtonSx,
    dialogDescriptionSx,
    dialogHeaderSx,
    dialogTitleSx,
} from "@/theme/dialogs";
import {
    Autocomplete,
    Box,
    Button,
    CircularProgress,
    IconButton,
    TextField,
    Typography,
} from "@mui/material";
import { useEffect, useRef, useState, type SubmitEvent } from "react";
import {
    ArrowRightIcon,
    CheckoutIcon,
    CloseIcon,
    InfoIcon,
    LocationIcon,
    SuccessIcon,
} from "./icons";

type DeliveryCheck =
    | { status: "idle" | "checking" | "available" | "unavailable" }
    | { status: "error"; message: string };

export default function DeliveryForm({
    id,
    cover,
    pages,
    title,
    description,
    onClose,
    onDestinationChange,
    onContinue,
}: {
    id: string;
    cover: PrintBinding;
    pages: number;
    title: string;
    description: string;
    onClose?: () => void;
    onDestinationChange: (destination: DeliveryDestination | null) => void;
    onContinue?: (destination: DeliveryDestination) => void;
}) {
    const request = useRef<AbortController | null>(null);
    useEffect(() => () => request.current?.abort(), []);
    const [country, setCountry] = useState<
        (typeof deliveryCountries)[number] | null
    >(null);
    const [postalCode, setPostalCode] = useState("");
    const [countryText, setCountryText] = useState("");
    const [check, setCheck] = useState<DeliveryCheck>({ status: "idle" });
    const checking = check.status === "checking";
    const available = check.status === "available";
    const requiresPostcode =
        country && countriesRequiringPostcode.has(country.code);
    const canCheck =
        countryText === country?.name &&
        (!requiresPostcode || postalCode.trim());
    const message = available
        ? "Free shipping is available to this area."
        : check.status === "unavailable"
          ? "Shipping isn’t available to this destination."
          : check.status === "error"
            ? check.message
            : "";

    const submit = async (event: SubmitEvent<HTMLFormElement>) => {
        event.preventDefault();
        if (checking || !country || !canCheck) return;
        const destination = {
            countryCode: country.code,
            postalCode: postalCode.trim(),
        };
        if (available) {
            if (onContinue) onContinue(destination);
            else onClose?.();
            return;
        }
        const controller = new AbortController();
        request.current = controller;
        setCheck({ status: "checking" });
        try {
            const delivers = await checkDelivery(
                cover,
                pages,
                destination,
                controller.signal,
            );
            if (controller.signal.aborted) return;
            setCheck({ status: delivers ? "available" : "unavailable" });
            if (delivers) onDestinationChange(destination);
        } catch (cause) {
            if (controller.signal.aborted) return;
            setCheck({
                status: "error",
                message:
                    cause instanceof Error
                        ? cause.message
                        : "Couldn’t check delivery. Please try again.",
            });
        }
    };
    return (
        <Box
            component="form"
            onSubmit={submit}
            sx={{
                position: "relative",
                display: "grid",
                gap: "16px",
                p: "48px 16px 16px",
                "& .MuiInputBase-root": { borderRadius: "16px" },
            }}
        >
            <IconButton
                aria-label="Close"
                disabled={!onClose}
                onClick={onClose}
                sx={dialogCloseButtonSx}
            >
                <CloseIcon sx={{ fontSize: 20 }} />
            </IconButton>
            <LocationIcon
                aria-hidden
                sx={{ fontSize: 72, my: 3, justifySelf: "center" }}
            />
            <Box sx={dialogHeaderSx}>
                <Typography
                    component="h2"
                    id={id + "-title"}
                    sx={dialogTitleSx}
                >
                    {title}
                </Typography>
                <Typography id={id + "-description"} sx={dialogDescriptionSx}>
                    {description}
                </Typography>
            </Box>
            <Autocomplete
                options={deliveryCountries}
                value={country}
                inputValue={countryText}
                openOnFocus
                disabled={checking || (available && !onContinue)}
                slotProps={{ paper: { sx: { borderRadius: "16px" } } }}
                getOptionLabel={(option) => option.name}
                onInputChange={(_, text, reason) => {
                    setCountryText(text);
                    if (reason === "input") {
                        setCheck({ status: "idle" });
                        onDestinationChange(null);
                    }
                }}
                onChange={(_, selected) => {
                    setCountry(selected);
                    setPostalCode("");
                    onDestinationChange(null);
                    setCheck({ status: "idle" });
                }}
                renderInput={(params) => (
                    <TextField
                        {...params}
                        label="Country or region"
                        margin="none"
                        required
                    />
                )}
            />
            {requiresPostcode && (
                <TextField
                    label="Postal code"
                    margin="none"
                    autoComplete="postal-code"
                    required
                    disabled={checking || (available && !onContinue)}
                    slotProps={{ htmlInput: { maxLength: 20 } }}
                    value={postalCode}
                    onChange={(event) => {
                        setPostalCode(event.target.value);
                        onDestinationChange(null);
                        setCheck({ status: "idle" });
                    }}
                />
            )}
            {message && (
                <Box
                    role="status"
                    sx={{
                        display: "flex",
                        alignItems: "center",
                        gap: "10px",
                        px: "14px",
                        py: "12px",
                        borderRadius: "16px",
                        bgcolor: available ? "#193524" : "#303030",
                        color: available ? "#A1E4B3" : "#E2E2E2",
                        ...(check.status === "unavailable" && {
                            bgcolor: "#3B2D18",
                            color: "#F5C478",
                        }),
                        fontSize: 14,
                        lineHeight: "20px",
                        "& svg": { fontSize: 20, flexShrink: 0 },
                    }}
                >
                    {available ? <SuccessIcon /> : <InfoIcon />}
                    {message}
                </Box>
            )}
            <Button
                type="submit"
                variant="contained"
                disabled={checking || !canCheck}
                aria-busy={checking}
                sx={dialogActionSx}
            >
                {checking && (
                    <CircularProgress size={18} color="inherit" aria-hidden />
                )}
                {available && onContinue && (
                    <CheckoutIcon aria-hidden sx={{ fontSize: 20 }} />
                )}
                {checking
                    ? "Checking delivery…"
                    : available
                      ? onContinue
                          ? "Checkout"
                          : "Continue"
                      : "Check delivery"}
                {available && !onContinue && (
                    <ArrowRightIcon aria-hidden sx={{ fontSize: 20 }} />
                )}
            </Button>
        </Box>
    );
}
