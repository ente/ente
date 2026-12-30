export interface Photo {
    id: string;
    fileName: string;
    width: number;
    height: number;
    dateTaken: number;
}

type TextStyle = "title" | "body";
type TextAlignment = "left" | "center" | "right";

export interface TextBlock {
    id: string;
    text: string;
    x: number;
    y: number;
    width: number;
    height: number;
    style: TextStyle;
    alignment: TextAlignment;
    color?: string;
    rotation?: number;
    fontSize?: number;
}

export interface PhotoSlot {
    id: string;
    photoId: string | null;
    x: number;
    y: number;
    width: number;
    height: number;
    cropX: number;
    cropY: number;
    cropZoom: number;
    rotation?: number;
    spread?: { sourcePageId: string; side: "left" | "right" };
}

export type PageMargin = "standard" | "narrow" | "edge-to-edge";

export interface BookPage {
    id: string;
    slots: PhotoSlot[];
    textBlocks: TextBlock[];
    topCaption: string;
    bottomCaption: string;
    centerText?: string;
    coverTitle?: string;
    layoutVariant?: string;
    margin?: PageMargin;
}
