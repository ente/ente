import { tauriCommandError } from "@/services/tauri-error";
import {
    createTodo,
    deleteTodo,
    editTodo,
    formatDue,
    isOpen,
    listTodos,
    setTodoCompleted,
    todoChanges,
    watchTodos,
    type Todo,
} from "@/services/todos";
import { Delete01Icon, PlusSignIcon } from "@hugeicons/core-free-icons";
import { HugeiconsIcon } from "@hugeicons/react";
import {
    Button,
    ButtonBase,
    Checkbox,
    Dialog,
    DialogActions,
    DialogContent,
    DialogTitle,
    FormControlLabel,
    IconButton,
    Stack,
    Switch,
    TextField,
    Typography,
} from "@mui/material";
import React, { useEffect, useLayoutEffect, useRef, useState } from "react";

interface TodoDialogProps {
    open: boolean;
    onClose: () => void;
    onError: (error: unknown) => void;
}

const toInputValue = (ms: number) => {
    const date = new Date(ms);
    const pad = (n: number) => String(n).padStart(2, "0");
    return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`;
};

const nextHourInputValue = () => {
    const date = new Date();
    return toInputValue(date.setHours(date.getHours() + 1, 0, 0, 0));
};

export const TodoDialog: React.FC<TodoDialogProps> = ({
    open,
    onClose,
    onError,
}) => {
    const [todos, setTodos] = useState<Todo[]>([]);
    const [loaded, setLoaded] = useState(false);
    const [editor, setEditor] = useState<{ todo?: Todo } | null>(null);
    const [saving, setSaving] = useState(false);
    const [changes] = useState(todoChanges);
    const reload = useRef<(() => Promise<void>) | undefined>(undefined);
    const list = useRef<HTMLDivElement>(null);
    const addButton = useRef<HTMLButtonElement>(null);
    const returnTo = useRef<{ id?: string; scrollTop: number } | null>(null);

    const openEditor = (todo?: Todo) => {
        returnTo.current = {
            id: todo?.id,
            scrollTop: list.current?.scrollTop ?? 0,
        };
        setEditor({ todo });
    };

    useLayoutEffect(() => {
        if (!open) returnTo.current = null;
        const position = returnTo.current;
        if (editor || !position || !list.current) return;

        returnTo.current = null;
        list.current.scrollTop = position.scrollTop;
        const row = position.id
            ? list.current.querySelector<HTMLButtonElement>(
                  `[data-todo-id="${CSS.escape(position.id)}"]`,
              )
            : null;
        (row ?? addButton.current)?.focus({ preventScroll: true });
        row?.scrollIntoView({ block: "nearest" });
    }, [editor, open]);

    useEffect(() => {
        if (!open) {
            setEditor(null);
            return;
        }
        const watcher = watchTodos(
            listTodos,
            (latest) => {
                setTodos(latest);
                setLoaded(true);
            },
            onError,
        );
        reload.current = watcher.refresh;
        return () => {
            watcher.dispose();
            reload.current = undefined;
        };
    }, [open, onError]);

    const run = async (action: Promise<unknown>) => {
        try {
            await action;
            return true;
        } catch (error) {
            onError(error);
            return false;
        } finally {
            await reload.current?.();
        }
    };

    const closeEditor = () =>
        setEditor((current) => (current === editor ? null : current));
    const save = async (title: string, due: number | null) => {
        if (saving || !editor) return;
        setSaving(true);
        const saved = await run(
            editor.todo
                ? editTodo(changes, editor.todo, {
                      ...(title !== editor.todo.title && { title }),
                      ...(due !== editor.todo.dueAtMs && { dueAtMs: due }),
                  }).catch((error: unknown) => {
                      if (
                          tauriCommandError(error).name ===
                          "refused.todo_changed"
                      )
                          closeEditor();
                      throw error;
                  })
                : createTodo(title, due),
        );
        setSaving(false);
        if (saved) closeEditor();
    };

    return (
        <Dialog
            open={open}
            onClose={saving ? undefined : editor ? closeEditor : onClose}
            fullWidth
            maxWidth="xs"
        >
            {editor ? (
                <TodoEditor
                    todo={editor.todo}
                    saving={saving}
                    onSave={save}
                    onCancel={closeEditor}
                />
            ) : (
                <>
                    <DialogTitle>To Do</DialogTitle>
                    <DialogContent ref={list}>
                        {loaded && todos.length === 0 && (
                            <Typography
                                component="p"
                                variant="small"
                                sx={{ color: "text.muted" }}
                            >
                                No tasks yet. You can also add tasks in chat.
                            </Typography>
                        )}
                        {todos.map((todo) => (
                            <Stack
                                key={todo.id}
                                direction="row"
                                sx={{ alignItems: "center", gap: 1 }}
                            >
                                <Checkbox
                                    checked={!isOpen(todo)}
                                    slotProps={{
                                        input: { "aria-label": todo.title },
                                    }}
                                    onChange={(event) => {
                                        const completed = event.target.checked;
                                        void run(
                                            changes.change(todo, (latest) =>
                                                setTodoCompleted(
                                                    latest,
                                                    completed,
                                                ),
                                            ),
                                        );
                                    }}
                                />
                                <ButtonBase
                                    sx={{
                                        flex: 1,
                                        minWidth: 0,
                                        flexDirection: "column",
                                        alignItems: "flex-start",
                                        textAlign: "left",
                                        overflowWrap: "anywhere",
                                        py: 1,
                                    }}
                                    aria-label={`Edit ${todo.title}`}
                                    aria-describedby={
                                        todo.dueAtMs !== null
                                            ? `todo-due-${todo.id}`
                                            : undefined
                                    }
                                    data-todo-id={todo.id}
                                    onClick={() => openEditor(todo)}
                                >
                                    <Typography
                                        component="span"
                                        sx={{
                                            textDecoration: isOpen(todo)
                                                ? "none"
                                                : "line-through",
                                        }}
                                    >
                                        {todo.title}
                                    </Typography>
                                    {todo.dueAtMs !== null && (
                                        <Typography
                                            id={`todo-due-${todo.id}`}
                                            component="span"
                                            variant="small"
                                            sx={{
                                                color:
                                                    isOpen(todo) &&
                                                    todo.dueAtMs < Date.now()
                                                        ? "critical.main"
                                                        : "text.muted",
                                            }}
                                        >
                                            {formatDue(todo.dueAtMs)}
                                        </Typography>
                                    )}
                                </ButtonBase>
                                <IconButton
                                    aria-label={`Delete ${todo.title}`}
                                    onClick={() =>
                                        void run(
                                            changes.change(todo, deleteTodo),
                                        )
                                    }
                                >
                                    <HugeiconsIcon
                                        icon={Delete01Icon}
                                        size={18}
                                    />
                                </IconButton>
                            </Stack>
                        ))}
                    </DialogContent>
                    <DialogActions>
                        <Button variant="text" onClick={onClose}>
                            Close
                        </Button>
                        <Button
                            variant="contained"
                            color="accent"
                            ref={addButton}
                            autoFocus
                            startIcon={
                                <HugeiconsIcon icon={PlusSignIcon} size={18} />
                            }
                            onClick={() => openEditor()}
                        >
                            Add a task
                        </Button>
                    </DialogActions>
                </>
            )}
        </Dialog>
    );
};

interface TodoEditorProps {
    saving: boolean;
    todo?: Todo;
    onSave: (title: string, dueAtMs: number | null) => Promise<void>;
    onCancel: () => void;
}

const TodoEditor: React.FC<TodoEditorProps> = ({
    saving,
    todo,
    onSave,
    onCancel,
}) => {
    const initialDue = todo?.dueAtMs ?? null;
    const [title, setTitle] = useState(todo?.title ?? "");
    const initialDueInput =
        initialDue === null ? null : toInputValue(initialDue);
    const [dueEnabled, setDueEnabled] = useState(initialDue !== null);
    const [draftDue, setDraftDue] = useState(initialDueInput);
    const due = dueEnabled ? draftDue : null;
    const form = useRef<HTMLFormElement>(null);
    const save = () => {
        const name = title.trim();
        if (saving || !form.current?.reportValidity() || !name) return;
        const sameDue = due === initialDueInput;
        if (name === todo?.title && sameDue) onCancel();
        else {
            const dueAtMs = due === null ? null : new Date(due).getTime();
            if (dueAtMs !== null && !Number.isFinite(dueAtMs)) return;
            void onSave(name, sameDue ? initialDue : dueAtMs);
        }
    };

    return (
        <>
            <DialogTitle>{todo ? "Edit task" : "Add a task"}</DialogTitle>
            <form ref={form} onSubmit={(event) => event.preventDefault()}>
                <DialogContent>
                    <Stack sx={{ gap: 2, pt: 1 }}>
                        <TextField
                            label="Task name"
                            value={title}
                            autoFocus
                            required
                            disabled={saving}
                            onChange={(event) => setTitle(event.target.value)}
                            onKeyDown={(event) => {
                                if (
                                    event.key === "Enter" &&
                                    !event.nativeEvent.isComposing &&
                                    Reflect.get(event, "keyCode") !== 229
                                ) {
                                    event.preventDefault();
                                    save();
                                }
                            }}
                        />
                        <FormControlLabel
                            label="Set a due date"
                            labelPlacement="start"
                            sx={{ m: 0, justifyContent: "space-between" }}
                            control={
                                <Switch
                                    color="accent"
                                    checked={dueEnabled}
                                    disabled={saving}
                                    onChange={(_, checked) => {
                                        if (checked && draftDue === null)
                                            setDraftDue(nextHourInputValue());
                                        setDueEnabled(checked);
                                    }}
                                />
                            }
                        />
                        {due !== null && (
                            <TextField
                                label="Due date"
                                type="datetime-local"
                                value={due}
                                required
                                disabled={saving}
                                slotProps={{ inputLabel: { shrink: true } }}
                                onChange={(event) =>
                                    setDraftDue(event.target.value)
                                }
                            />
                        )}
                    </Stack>
                </DialogContent>
                <DialogActions>
                    <Button variant="text" onClick={onCancel} disabled={saving}>
                        Cancel
                    </Button>
                    <Button
                        variant="contained"
                        color="accent"
                        type="button"
                        onClick={save}
                        disabled={!title.trim() || saving}
                    >
                        {todo ? "Save" : "Add a task"}
                    </Button>
                </DialogActions>
            </form>
        </>
    );
};
