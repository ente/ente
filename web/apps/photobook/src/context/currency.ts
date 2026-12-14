import type { Currency } from "@/lib/pricing";
import { createContext, useContext } from "react";

export const CurrencyContext = createContext<Currency>("USD");

export const useCurrency = () => useContext(CurrencyContext);
