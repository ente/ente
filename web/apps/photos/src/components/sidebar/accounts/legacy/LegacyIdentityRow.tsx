import { Avatar, Typography } from "@mui/material";
import { MenuComponent } from "ente-base/components/v2/MenuComponent";
import { useResolvedContactAvatar } from "ente-contacts";
import React from "react";

interface LegacyIdentityRowProps {
    email: string;
    userID?: number;
    status?: string;
    onClick: () => void;
    action?: React.ReactNode;
}

export const LegacyIdentityRow: React.FC<LegacyIdentityRowProps> = ({
    email,
    userID,
    status,
    onClick,
    action,
}) => {
    const { avatarURL, initial, primaryLabel } = useResolvedContactAvatar({
        email,
        userID,
    });
    const label = primaryLabel || email;
    return (
        <MenuComponent
            title={label}
            onClick={onClick}
            startIcon={
                <Avatar
                    src={avatarURL}
                    sx={{
                        width: 32,
                        height: 32,
                        fontSize: 14,
                        bgcolor: "fill.faintHover",
                        color: "text.base",
                    }}
                >
                    {initial}
                </Avatar>
            }
            description={
                <>
                    {label.toLowerCase() !== email.toLowerCase() && (
                        <Typography
                            variant="small"
                            sx={{
                                color: "text.muted",
                                overflowWrap: "anywhere",
                            }}
                        >
                            {email}
                        </Typography>
                    )}
                    {status && (
                        <Typography
                            variant="small"
                            sx={{ color: "text.muted" }}
                        >
                            {status}
                        </Typography>
                    )}
                </>
            }
            endIcon={action}
        />
    );
};
