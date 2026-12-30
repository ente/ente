import { Stack } from "@mui/material";
import {
    RowButtonDivider,
    RowButtonGroupTitle,
} from "ente-base/components/RowButton";
import { MenuComponent } from "ente-base/components/v2/MenuComponent";
import { t } from "i18next";
import { Fragment } from "react";
import { LegacyRowGroup } from "./LegacyRowGroup";

interface LegacyRecoveryDayPickerProps {
    selectedDays: number;
    onChange: (days: number) => void;
    disabled?: boolean;
}

export const LegacyRecoveryDayPicker = ({
    selectedDays,
    onChange,
    disabled,
}: LegacyRecoveryDayPickerProps) => (
    <Stack role="group" aria-label={t("legacy_waiting_period")}>
        <RowButtonGroupTitle>{t("legacy_waiting_period")}</RowButtonGroupTitle>
        <LegacyRowGroup
            sx={{
                bgcolor:
                    "color-mix(in srgb, var(--mui-palette-background-paper) 75%, var(--mui-palette-fill-faint))",
                '& > button[aria-pressed="false"]:not(:hover)': {
                    color: "text.muted",
                },
                '& > button[aria-pressed="true"]': { bgcolor: "fill.faint" },
            }}
        >
            {[7, 14, 30].map((days, index) => (
                <Fragment key={days}>
                    {index > 0 && <RowButtonDivider />}
                    <MenuComponent
                        title={t("legacy_days", { count: days })}
                        selected={selectedDays === days}
                        disabled={disabled}
                        onClick={() => onChange(days)}
                    />
                </Fragment>
            ))}
        </LegacyRowGroup>
    </Stack>
);
