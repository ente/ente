import type { ContextMenuPosition } from "@/components/FileContextMenu";
import { useWrapAsyncOperation } from "@/components/utils/use-wrap-async";
import {
    Add01Icon,
    Cancel01Icon,
    CancelCircleIcon,
    CheckListIcon,
    Edit02Icon,
    PinIcon,
    PinOffIcon,
    UserBlock01Icon,
} from "@hugeicons/core-free-icons";
import { HugeiconsIcon, type IconSvgElement } from "@hugeicons/react";
import { ListItemIcon, ListItemText } from "@mui/material";
import { ContextMenu, ContextMenuItem } from "ente-base/components/ContextMenu";
import { SingleInputDialog } from "ente-base/components/SingleInputDialog";
import { useModalVisibility } from "ente-base/components/utils/modal";
import { useBaseContext } from "ente-base/context";
import {
    deleteCGroup,
    ignoreCGroup,
    ignoreCluster,
    ignorePeople,
    pinCGroup,
    renameCGroup,
    unpinCGroup,
} from "ente-new/photos/services/ml";
import type { Person } from "ente-new/photos/services/ml/people";
import { t } from "i18next";
import React from "react";
import { AddPersonDialog, SuggestionsDialog } from "./PeopleHeader";

interface PersonContextMenuProps {
    open: boolean;
    person: Person | undefined;
    anchorPosition: ContextMenuPosition | undefined;
    onClose: () => void;
    people: Person[];
    selectedPeople?: Person[];
    onClearSelection?: () => void;
}

interface MenuAction {
    label: string;
    icon: IconSvgElement;
    destructive?: boolean;
    onClick: () => void;
}

export const PersonContextMenu: React.FC<PersonContextMenuProps> = ({
    open,
    person,
    anchorPosition,
    onClose,
    people,
    selectedPeople = [],
    onClearSelection,
}) => {
    const { showMiniDialog } = useBaseContext();

    const { show: showNameInput, props: nameInputVisibilityProps } =
        useModalVisibility();
    const { show: showSuggestions, props: suggestionsVisibilityProps } =
        useModalVisibility();
    const { show: showAddPerson, props: addPersonVisibilityProps } =
        useModalVisibility();

    const cgroup = person?.type == "cgroup" ? person.cgroup : undefined;

    const handlePin = useWrapAsyncOperation(async () => {
        if (cgroup) await pinCGroup(cgroup);
    });
    const handleUnpin = useWrapAsyncOperation(async () => {
        if (cgroup) await unpinCGroup(cgroup);
    });

    if (!person) return null;

    const actions: MenuAction[] = [];
    if (selectedPeople.length > 1) {
        const count = selectedPeople.length;
        actions.push(
            {
                label: t("ignore_people_count", { count }),
                icon: UserBlock01Icon,
                onClick: () =>
                    showMiniDialog({
                        title: t("ignore_people_confirm", { count }),
                        message: t("ignore_people_confirm_message"),
                        continue: {
                            text: t("ignore"),
                            color: "primary",
                            action: async () => {
                                await ignorePeople(selectedPeople);
                                onClearSelection?.();
                            },
                        },
                    }),
            },
            {
                label: t("deselect_all"),
                icon: CancelCircleIcon,
                onClick: () => onClearSelection?.(),
            },
        );
    } else if (person.type == "cgroup") {
        const cgroup = person.cgroup;
        actions.push(
            {
                label: t("review_suggestions"),
                icon: CheckListIcon,
                onClick: showSuggestions,
            },
            { label: t("rename"), icon: Edit02Icon, onClick: showNameInput },
            {
                label: person.isPinned ? t("unpin_person") : t("pin_person"),
                icon: person.isPinned ? PinOffIcon : PinIcon,
                onClick: () =>
                    void (person.isPinned ? handleUnpin : handlePin)(),
            },
            {
                label: t("ignore"),
                icon: UserBlock01Icon,
                onClick: () =>
                    showMiniDialog({
                        title: t("ignore_person_confirm"),
                        message: t("ignore_person_confirm_message"),
                        continue: {
                            text: t("ignore"),
                            color: "primary",
                            action: () => ignoreCGroup(cgroup),
                        },
                    }),
            },
            {
                label: t("reset"),
                icon: Cancel01Icon,
                destructive: true,
                onClick: () =>
                    showMiniDialog({
                        title: t("reset_person_confirm"),
                        message: t("reset_person_confirm_message"),
                        continue: {
                            text: t("reset"),
                            color: "primary",
                            action: () => deleteCGroup(cgroup),
                        },
                    }),
            },
        );
    } else {
        const cluster = person.cluster;
        actions.push(
            { label: t("add_a_name"), icon: Add01Icon, onClick: showAddPerson },
            {
                label: t("ignore"),
                icon: UserBlock01Icon,
                onClick: () =>
                    showMiniDialog({
                        title: t("ignore_person_confirm"),
                        message: t("ignore_person_confirm_message"),
                        continue: {
                            text: t("ignore"),
                            color: "primary",
                            action: () => ignoreCluster(cluster),
                        },
                    }),
            },
        );
    }

    const name =
        person.name?.trim() ||
        (person.type == "cgroup" ? person.cgroup.data.name?.trim() : "") ||
        t("unnamed_person");

    return (
        <>
            <ContextMenu
                open={open}
                onClose={onClose}
                disableAutoFocusItem
                anchorReference="anchorPosition"
                anchorPosition={anchorPosition}
                slotProps={{
                    root: {
                        onContextMenu: (e: React.MouseEvent) =>
                            e.preventDefault(),
                    },
                }}
            >
                {actions.map(({ label, icon, destructive, onClick }) => (
                    <ContextMenuItem
                        key={label}
                        destructive={destructive}
                        onClick={() => {
                            onClose();
                            onClick();
                        }}
                    >
                        <ListItemIcon>
                            <HugeiconsIcon icon={icon} size={20} />
                        </ListItemIcon>
                        <ListItemText>{label}</ListItemText>
                    </ContextMenuItem>
                ))}
            </ContextMenu>

            {person.type == "cgroup" ? (
                <>
                    <SingleInputDialog
                        {...nameInputVisibilityProps}
                        title={t("rename_person")}
                        label={t("name")}
                        placeholder={t("enter_name")}
                        autoComplete="name"
                        initialValue={name}
                        submitButtonTitle={t("rename")}
                        onSubmit={(name) => renameCGroup(person.cgroup, name)}
                    />
                    <SuggestionsDialog
                        {...suggestionsVisibilityProps}
                        person={person}
                    />
                </>
            ) : (
                <AddPersonDialog
                    {...addPersonVisibilityProps}
                    people={people}
                    cluster={person.cluster}
                />
            )}
        </>
    );
};
