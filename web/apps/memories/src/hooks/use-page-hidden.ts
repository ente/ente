import { useEffect, useState } from "react";
export function usePageHidden() {
    const [hidden, setHidden] = useState(document.hidden);
    useEffect(() => {
        const update = () => setHidden(document.hidden);
        document.addEventListener("visibilitychange", update);
        return () => document.removeEventListener("visibilitychange", update);
    }, []);
    return hidden;
}
