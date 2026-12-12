import { styled } from "@mui/material";
import React, { useRef, useState } from "react";
import { DevSettingsDialog } from "./DevSettingsDialog";

interface LoginFrameProps extends React.PropsWithChildren {
    /** Called after the dev settings dialog closes. */
    onHostChanged: () => void;
}

/**
 * Wraps the login / signup screens, opening dev settings after seven taps on
 * the page background.
 *
 * This is how self-hosters point the web app at their own server. It is
 * disabled on Ente's own domains.
 */
export function LoginFrame({
    children,
    onHostChanged,
}: LoginFrameProps): React.JSX.Element {
    const [showDevSettings, setShowDevSettings] = useState(false);
    const tapCount = useRef(0);

    const countDevSettingsTap = () => {
        tapCount.current += 1;
        if (tapCount.current == 7) {
            tapCount.current = 0;
            setShowDevSettings(true);
        }
    };

    const handleBackgroundClick: React.MouseEventHandler = (event) => {
        if (!shouldAllowChangingAPIOrigin()) return;
        if (showDevSettings) return;
        if (
            event.target instanceof Element &&
            event.target.closest(
                'button, a, input, textarea, select, [role="button"]',
            )
        ) {
            return;
        }
        countDevSettingsTap();
    };

    const handleClose = () => {
        setShowDevSettings(false);
        onHostChanged();
    };

    return (
        <Root onClick={handleBackgroundClick}>
            {children}
            <DevSettingsDialog open={showDevSettings} onClose={handleClose} />
        </Root>
    );
}

const Root = styled("div")({
    width: "100%",
    // Leave room for the desktop app's titlebar, which Photos renders above
    // the page with the same height (and which is 0 on the web).
    minHeight: "calc(100svh - env(titlebar-area-height, 0px))",
    display: "flex",
    flexDirection: "column",
});

const shouldAllowChangingAPIOrigin = () => {
    const hostname = new URL(window.location.origin).hostname;
    return !(
        hostname.endsWith(".ente.com") ||
        hostname.endsWith(".ente.io") ||
        hostname.endsWith(".ente.sh")
    );
};
