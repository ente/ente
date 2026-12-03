import { Portal, snackbarClasses, styled } from "@mui/material";
import { Notification } from "ente-base/components/Notification";
import {
    createContext,
    useCallback,
    useContext,
    useRef,
    type ComponentProps,
    type PropsWithChildren,
} from "react";

const ToastStackContainer = createContext<(() => HTMLDivElement | null) | null>(
    null,
);

export const PhotosToastStack = ({
    children,
    notificationProps,
    hasFloatingUpload,
}: PropsWithChildren<{
    notificationProps: ComponentProps<typeof Notification>;
    hasFloatingUpload: boolean;
}>) => {
    const stackRef = useRef<HTMLDivElement>(null);
    const container = useCallback(() => stackRef.current, []);

    return (
        <ToastStackContainer value={container}>
            <ToastStack
                ref={stackRef}
                sx={
                    hasFloatingUpload
                        ? {
                              // Line up with the floating upload pill's right edge.
                              right: { sm: "35px" },
                              bottom: {
                                  xs: "calc(80px + env(safe-area-inset-bottom, 0px))",
                                  sm: "92px",
                              },
                          }
                        : undefined
                }
            >
                <Notification {...notificationProps} sx={{ order: 1 }} />
            </ToastStack>
            {children}
        </ToastStackContainer>
    );
};

export const PhotosToastStackPortal = ({ children }: PropsWithChildren) => {
    const container = useContext(ToastStackContainer);
    return <Portal container={container}>{children}</Portal>;
};

const ToastStack = styled("div")(({ theme }) => ({
    position: "fixed",
    right: 24,
    bottom: 24,
    zIndex: theme.zIndex.modal - 1,
    display: "flex",
    flexDirection: "column-reverse",
    alignItems: "flex-end",
    gap: 16,
    pointerEvents: "none",
    [theme.breakpoints.down("sm")]: {
        right: 16,
        bottom: "calc(16px + env(safe-area-inset-bottom, 0px))",
    },
    [`& > .${snackbarClasses.root}`]: {
        position: "static",
        pointerEvents: "auto",
        [theme.breakpoints.down("sm")]: { maxWidth: "calc(100vw - 72px)" },
    },
}));
