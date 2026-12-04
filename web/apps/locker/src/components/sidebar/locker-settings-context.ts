import { createContext } from "react";

export const LockerSettingsPanelContext = createContext<
    (() => HTMLElement | null) | undefined
>(undefined);

export const LockerSettingsDepthContext = createContext(0);
