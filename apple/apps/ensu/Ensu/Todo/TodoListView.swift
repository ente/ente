import SwiftUI

struct TodoListView: View {
    @ObservedObject var store: TodoStore

    @Environment(\.dismiss) private var dismiss
    @State private var editor: TodoEditorSelection?
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SheetScrollView {
                    VStack(spacing: EnsuSpacing.sm) {
                        if store.todos.isEmpty {
                            Text("No tasks yet. You can also add tasks in chat.")
                                .font(EnsuTypography.small)
                                .foregroundStyle(EnsuColor.textMuted)
                                .frame(maxWidth: .infinity)
                        } else {
                            ForEach(store.todos) { todo in
                                row(todo)
                            }
                        }
                    }
                    .padding(EnsuSpacing.lg)
                }
                PrimaryButton(text: "Add a task") {
                    editor = TodoEditorSelection(todo: nil)
                }
                .padding(.horizontal, EnsuSpacing.lg)
                .padding(.bottom, EnsuSpacing.md)
                .measuredSheetContent()
            }
            .background(EnsuColor.backgroundBase)
            .sheetPage()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("To Do")
                        .font(EnsuTypography.large)
                        .foregroundStyle(EnsuColor.textPrimary)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Close") { dismiss() }
                }
            }
            .sheet(item: $editor) { selection in
                TodoEditorSheet(todo: selection.todo) { title, due in
                    let saved: Bool
                    if let todo = selection.todo {
                        saved = store.update(todo, title: title, due: due)
                    } else {
                        saved = store.add(title: title, due: due)
                    }
                    if saved { return nil }
                    defer { store.errorMessage = nil }
                    return store.errorMessage ?? "Couldn’t save"
                }
            }
            .overlay(alignment: .bottom) {
                if let toastMessage {
                    ToastView(message: toastMessage)
                        .padding(.bottom, EnsuSpacing.xl)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .contentSizedSheet()
        .onAppear { store.reload() }
        .onChange(of: store.errorMessage) { message in
            guard let message else { return }
            store.errorMessage = nil
            toastTask?.cancel()
            toastTask = presentToast(message, setToastMessage: { toastMessage = $0 }, duration: 2)
        }
    }

    private func row(_ todo: TodoItem) -> some View {
        HStack(spacing: EnsuSpacing.md) {
            Button {
                hapticTap()
                store.setCompleted(todo, !todo.isDone)
            } label: {
                Image(systemName: todo.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(todo.isDone ? EnsuColor.action : EnsuColor.textMuted)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(todo.isDone ? "Mark as not done" : "Mark as done")

            VStack(alignment: .leading, spacing: 2) {
                Text(todo.title)
                    .font(EnsuTypography.body)
                    .strikethrough(todo.isDone)
                    .foregroundStyle(todo.isDone ? EnsuColor.textMuted : EnsuColor.textPrimary)
                if let dueDate = todo.dueDate {
                    Text(formatDue(dueDate))
                        .font(EnsuTypography.small)
                        .foregroundStyle(
                            !todo.isDone && dueDate < Date() ? EnsuColor.error : EnsuColor.textMuted
                        )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                hapticTap()
                editor = TodoEditorSelection(todo: todo)
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Edit")

            ActionButton(icon: "Delete01Icon", tooltip: "Delete", color: EnsuColor.textMuted) {
                store.delete(todo)
            }
        }
        .padding(.vertical, EnsuSpacing.sm)
        .padding(.horizontal, EnsuSpacing.sm)
        .background(EnsuColor.fillFaint)
        .clipShape(RoundedRectangle(cornerRadius: EnsuCornerRadius.card, style: .continuous))
    }

    private func formatDue(_ date: Date) -> String {
        let format = Date.FormatStyle.dateTime
            .weekday(.abbreviated).day().month(.abbreviated).hour().minute()
        let thisYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        return date.formatted(thisYear ? format : format.year())
    }
}

private struct TodoEditorSelection: Identifiable {
    let id = UUID()
    let todo: TodoItem?
}

private struct TodoDueField: View {
    @Binding var due: Date?

    var body: some View {
        Toggle(
            "Set a due date",
            isOn: Binding(
                get: { due != nil },
                set: { due = $0 ? Self.nextHour() : nil }
            ))
        if let value = due {
            DatePicker(
                "Due",
                selection: Binding(get: { value }, set: { due = $0 }),
                displayedComponents: [.date, .hourAndMinute]
            )
        }
    }

    private static func nextHour() -> Date {
        let calendar = Calendar.current
        let now = Date()
        let hour = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        return calendar.date(byAdding: .hour, value: 1, to: hour) ?? now
    }
}

private struct TodoEditorSheet: View {
    let todo: TodoItem?
    let onSave: (String, Date?) -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var due: Date?
    @State private var error: String?

    @FocusState private var titleFocused: Bool

    init(todo: TodoItem?, onSave: @escaping (String, Date?) -> String?) {
        self.todo = todo
        self.onSave = onSave
        _title = State(initialValue: todo?.title ?? "")
        _due = State(initialValue: todo?.dueDate)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SheetScrollView {
                    VStack(alignment: .leading, spacing: EnsuSpacing.md) {
                        EnsuCard(spacing: EnsuSpacing.md) {
                            TextField("Task name", text: $title)
                                .focused($titleFocused)
                                .submitLabel(.done)
                                .onSubmit(save)
                            Divider()
                            TodoDueField(due: $due)
                        }
                        if let error {
                            Text(error)
                                .font(EnsuTypography.small)
                                .foregroundStyle(EnsuColor.error)
                        }
                    }
                    .padding(EnsuSpacing.lg)
                }
                PrimaryButton(
                    text: todo == nil ? "Add a task" : "Save", isEnabled: !trimmedTitle.isEmpty,
                    action: save
                )
                .padding(.horizontal, EnsuSpacing.lg)
                .padding(.bottom, EnsuSpacing.md)
                .measuredSheetContent()
            }
            .background(EnsuColor.backgroundBase)
            .sheetPage()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(todo == nil ? "Add a task" : "Edit task")
                        .font(EnsuTypography.large)
                        .foregroundStyle(EnsuColor.textPrimary)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .onAppear { titleFocused = true }
        .contentSizedSheet()
        .presentationDragIndicator(.visible)
    }

    private func save() {
        guard !trimmedTitle.isEmpty else { return }
        error = onSave(trimmedTitle, due)
        if error == nil {
            dismiss()
        }
    }
}
