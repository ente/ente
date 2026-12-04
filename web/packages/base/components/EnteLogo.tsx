import React from "react";
import { enteWordmarkPaths, enteWordmarkViewBox } from "./ente-wordmark";

interface EnteLogoProps {
    height?: number;
}

export const EnteLogo: React.FC<EnteLogoProps> = ({ height }) => (
    <svg
        height={height ?? 18}
        viewBox={enteWordmarkViewBox}
        xmlns="http://www.w3.org/2000/svg"
    >
        {enteWordmarkPaths.map((d, index) => (
            <path key={index} d={d} fill="currentColor" />
        ))}
    </svg>
);
