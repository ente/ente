import { EnteLogo } from "ente-base/components/EnteLogo";

export const PhotobookWordmark = () => (
    <span className="photobook-wordmark">photobook</span>
);

export const PhotobookLogo = () => (
    <div className="photobook-logo" role="img" aria-label="Ente Photobook">
        <EnteLogo height={22} />
        <PhotobookWordmark />
    </div>
);
