import { useRouter } from "next/router";
import { useEffect, useLayoutEffect, useRef } from "react";
import LandingContent from "./landing/LandingContent";
import styles from "./landing/LandingPage.module.css";
import { initializeLandingAnimations } from "./landing/animations";
import { bookScenes } from "./landing/bookScenes";

export default function StartPage() {
    const router = useRouter();
    const rootRef = useRef<HTMLDivElement>(null);

    useEffect(() => {
        void router.prefetch("/app");
    }, [router]);

    useLayoutEffect(() => {
        const root = rootRef.current!;
        let dispose = initializeLandingAnimations(root, bookScenes);
        const queries = [
            matchMedia("(min-width: 901px)"),
            matchMedia("(prefers-reduced-motion: reduce)"),
            matchMedia("(hover: hover) and (pointer: fine)"),
        ];
        const refresh = () => {
            dispose();
            dispose = initializeLandingAnimations(root, bookScenes);
        };
        queries.forEach((query) => query.addEventListener("change", refresh));
        return () => {
            queries.forEach((query) =>
                query.removeEventListener("change", refresh),
            );
            dispose();
        };
    }, []);

    return (
        <div ref={rootRef} className={styles.landing}>
            <LandingContent />
        </div>
    );
}
