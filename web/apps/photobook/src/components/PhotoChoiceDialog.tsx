import { accentGreen } from "@/theme/buttons";
import { uiColors } from "@/theme/colors";
import {
    dialogActionSx,
    dialogCancelButtonSx,
    dialogCloseButtonSx,
    dialogDescriptionSx,
    dialogHeaderSx,
    dialogPaperSx,
    dialogTitleSx,
} from "@/theme/dialogs";
import { Box, Button, Dialog, IconButton, Typography } from "@mui/material";
import { useId, type ReactNode } from "react";
import {
    AddPhotosIcon,
    BookIcon,
    CloseIcon,
    LockIcon,
    WarningIcon,
} from "./icons";

export default function PhotoChoiceDialog({
    open,
    title,
    description,
    fileNames,
    primary,
    secondary,
    onClose,
    onExited,
    children,
    icon = "photos",
}: {
    open: boolean;
    title: string;
    description: string;
    fileNames?: string[];
    primary: { label: string; onClick: () => void; disabled?: boolean };
    secondary?: { label: string; onClick?: () => void; href?: string };
    onClose?: () => void;
    onExited?: () => void;
    children?: ReactNode;
    icon?: "photos" | "warning" | "lock" | "book";
}) {
    const id = useId();
    const showFiles = !!fileNames?.length;
    const Icon = {
        photos: AddPhotosIcon,
        warning: WarningIcon,
        lock: LockIcon,
        book: BookIcon,
    }[icon];
    return (
        <Dialog
            open={open}
            onClose={onClose}
            maxWidth={false}
            aria-labelledby={id + "-title"}
            aria-describedby={id + "-description"}
            slotProps={{
                paper: { sx: dialogPaperSx },
                backdrop: { sx: { bgcolor: "rgba(0,0,0,0.5)" } },
                transition: { onExited },
            }}
        >
            <Box
                sx={{
                    position: "relative",
                    display: "grid",
                    justifyItems: "center",
                    gap: 1.5,
                    p: "48px 16px 16px",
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
                <Icon
                    aria-hidden
                    sx={{
                        fontSize: 72,
                        my: showFiles ? 1 : 3,
                        color: icon === "photos" ? accentGreen : uiColors.muted,
                    }}
                />
                <Box sx={{ ...dialogHeaderSx, ...(showFiles && { mb: 0 }) }}>
                    <Typography
                        component="h2"
                        id={id + "-title"}
                        sx={dialogTitleSx}
                    >
                        {title}
                    </Typography>
                    <Typography
                        id={id + "-description"}
                        sx={dialogDescriptionSx}
                    >
                        {description}
                    </Typography>
                </Box>
                {showFiles && (
                    <Box
                        component="ul"
                        aria-label="Photo filenames"
                        sx={{
                            display: "flex",
                            flexWrap: "wrap",
                            gap: 0.75,
                            width: "100%",
                            maxHeight: "min(142px, 24dvh)",
                            overflowY: "auto",
                            listStyle: "none",
                            m: 0,
                            mb: 1,
                            p: 1.25,
                            bgcolor: "rgba(0,0,0,0.24)",
                            borderRadius: "16px",
                            "& li": {
                                px: 1.25,
                                py: 0.5,
                                borderRadius: "8px",
                                bgcolor: "rgba(255,255,255,0.12)",
                                color: uiColors.text,
                                fontSize: 13,
                                lineHeight: "18px",
                                overflowWrap: "anywhere",
                            },
                        }}
                    >
                        {fileNames.map((name, index) => (
                            <li key={index} dir="auto">
                                {name}
                            </li>
                        ))}
                    </Box>
                )}
                {children}
                <Button
                    variant="contained"
                    fullWidth
                    onClick={primary.onClick}
                    disabled={primary.disabled}
                    sx={dialogActionSx}
                >
                    {primary.label}
                </Button>
                {secondary && (
                    <Button
                        variant="outlined"
                        fullWidth
                        href={secondary.href}
                        onClick={secondary.onClick}
                        sx={dialogCancelButtonSx}
                    >
                        {secondary.label}
                    </Button>
                )}
            </Box>
        </Dialog>
    );
}
