export type {
    Frame,
    LayoutPhoto,
    PageSide,
    Variant,
} from "./pkg/ente_photobook_layout_wasm";

export const loadPhotobookLayout = () =>
    import("./pkg/ente_photobook_layout_wasm");
