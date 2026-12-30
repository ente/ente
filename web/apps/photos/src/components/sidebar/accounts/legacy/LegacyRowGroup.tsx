import { styled } from "@mui/material";
import { RowButtonGroup } from "ente-base/components/RowButton";

export const LegacyRowGroup = styled(RowButtonGroup)({
    borderRadius: "16px",
    overflow: "hidden",
    "& > button": { borderRadius: 0 },
    "& > button.Mui-focusVisible": { outlineOffset: "-2px" },
});
