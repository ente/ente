import { useBook } from "@/context/book";
import {
    applyBookMargins,
    arrangeBookPages,
    getBookMargins,
} from "@/lib/bookLayout";
import { marginLabels, pageMargins, type PageMargin } from "@/lib/layouts";
import { MAX_PRINT_PAGES } from "@/lib/printProducts";
import type { PhotosPerPage } from "@/lib/types";
import { editorToolbarButtonSx } from "@/theme/buttons";
import { bookDropdownMenuProps } from "@/theme/menus";
import { Button, Menu, MenuItem } from "@mui/material";
import { useState, type ReactNode } from "react";
import { ArrangeIcon, CheckIcon, ChevronDownIcon, MarginsIcon } from "./icons";

export default function BookLayoutControls() {
    const { book, photos, processingPhotos, setBook } = useBook(
        "book",
        "photos",
        "processingPhotos",
        "setBook",
    );
    const density = book.photosPerPage ?? "auto";
    const { checked } = getBookMargins(book.pages, book.defaultPageMargin);

    const arrange = (next: PhotosPerPage) => {
        const { pages } = arrangeBookPages(
            book.pages,
            photos,
            next,
            book.defaultPageMargin,
        );
        if (pages === book.pages && next === density) return;
        setBook((prev) => ({
            ...prev,
            photosPerPage: next,
            pages:
                prev.pages === book.pages &&
                prev.defaultPageMargin === book.defaultPageMargin
                    ? pages
                    : arrangeBookPages(
                          prev.pages,
                          photos,
                          next,
                          prev.defaultPageMargin,
                      ).pages,
        }));
    };

    const setMargins = (next: PageMargin) => {
        const pages = applyBookMargins(book.pages, next);
        if (
            next === (book.defaultPageMargin ?? "standard") &&
            pages === book.pages
        )
            return;
        setBook((prev) => ({
            ...prev,
            defaultPageMargin: next,
            pages:
                prev.pages === book.pages
                    ? pages
                    : applyBookMargins(prev.pages, next),
        }));
    };

    return (
        <>
            <LayoutMenu
                label="Arrange"
                icon={<ArrangeIcon />}
                options={["auto", 1, 2, 3, 4] as const}
                optionLabel={(value) =>
                    value === "auto" ? "Auto" : `${value} per page`
                }
                value={density}
                disabled={
                    processingPhotos ||
                    !photos.length ||
                    !book.pages.length ||
                    book.pages.length > MAX_PRINT_PAGES
                }
                onSelect={arrange}
            />
            <LayoutMenu
                label="Margins"
                icon={<MarginsIcon />}
                options={pageMargins}
                optionLabel={(value) => marginLabels[value]}
                value={checked}
                disabled={processingPhotos || !book.pages.length}
                onSelect={setMargins}
            />
        </>
    );
}

function LayoutMenu<Value extends string | number>({
    label,
    icon,
    options,
    optionLabel,
    value,
    disabled,
    onSelect,
}: {
    label: string;
    icon: ReactNode;
    options: readonly Value[];
    optionLabel: (option: Value) => string;
    value?: Value;
    disabled: boolean;
    onSelect: (option: Value) => void;
}) {
    const [anchor, setAnchor] = useState<HTMLButtonElement | null>(null);

    return (
        <>
            <Button
                aria-haspopup="menu"
                aria-expanded={!!anchor}
                disabled={disabled}
                startIcon={icon}
                endIcon={<ChevronDownIcon />}
                sx={editorToolbarButtonSx}
                onClick={(event) => setAnchor(event.currentTarget)}
            >
                {label}
            </Button>
            <Menu
                {...bookDropdownMenuProps(160, label)}
                open={!!anchor}
                anchorEl={() =>
                    anchor && {
                        nodeType: 1,
                        getBoundingClientRect: () =>
                            new DOMRect(
                                anchor.getBoundingClientRect().right,
                                anchor.closest("nav")!.getBoundingClientRect()
                                    .bottom,
                            ),
                    }
                }
                onClose={() => setAnchor(null)}
            >
                {options.map((option) => (
                    <MenuItem
                        key={option}
                        role="menuitemradio"
                        aria-checked={option === value}
                        selected={option === value}
                        disabled={disabled}
                        disableRipple
                        onClick={() => {
                            onSelect(option);
                            setAnchor(null);
                        }}
                    >
                        {optionLabel(option)}
                        {option === value && (
                            <CheckIcon sx={{ ml: "auto", fontSize: 16 }} />
                        )}
                    </MenuItem>
                ))}
            </Menu>
        </>
    );
}
