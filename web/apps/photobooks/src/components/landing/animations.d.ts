import type { bookScenes } from "./bookScenes";

export function initializeLandingAnimations(
    root: HTMLElement,
    scenes: typeof bookScenes,
): () => void;
