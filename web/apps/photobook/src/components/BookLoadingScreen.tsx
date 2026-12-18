import { Box, useMediaQuery } from "@mui/material";
import { LoadingSpinner } from "ente-base/components/LoadingSpinner";
import { MOBILE_QUERY } from "ente-photobook/viewerStyles";

export default function BookLoadingScreen() {
    const mobile = useMediaQuery(MOBILE_QUERY, { noSsr: true });
    return (
        <Box sx={{ minHeight: "100vh", display: "grid", placeItems: "center" }}>
            <LoadingSpinner size={mobile ? 24 : undefined} />
        </Box>
    );
}
