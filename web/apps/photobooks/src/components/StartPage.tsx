import { usePhotoImport } from "@/hooks/usePhotoImport";
import { useRouter } from "next/router";
import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { AddPhotosIcon } from "./icons";
import LandingContent from "./landing/LandingContent";
import styles from "./landing/LandingPage.module.css";
import { initializeLandingAnimations } from "./landing/animations";
import { bookScenes } from "./landing/bookScenes";

export default function StartPage() {
    const router = useRouter();
    const rootRef = useRef<HTMLDivElement>(null);
    const [fontsReady, setFontsReady] = useState(false);
    const { dragOver, handleDrop, handleDragOver, handleDragLeave } =
        usePhotoImport();

    useEffect(() => {
        void router.prefetch("/app");
    }, [router]);

    useEffect(() => {
        let mounted = true;
        void document.fonts.ready.then(() => {
            if (mounted) setFontsReady(true);
        });
        return () => {
            mounted = false;
        };
    }, []);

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
        <div
            ref={rootRef}
            className={styles.landing}
            data-fonts-ready={fontsReady}
            onDrop={handleDrop}
            onDragOver={handleDragOver}
            onDragLeave={handleDragLeave}
        >
            <LandingContent />
            {dragOver && (
                <div className={`${styles.dropOverlay} green-bg`} role="status">
                    <AddPhotosIcon
                        aria-hidden="true"
                        strokeWidth={1.5}
                        sx={{ fontSize: 80 }}
                    />
                    <span>Drop your photos here</span>
                </div>
            )}
        </div>
    );
}
