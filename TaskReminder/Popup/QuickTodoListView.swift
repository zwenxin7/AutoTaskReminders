import SwiftUI

struct QuickTodoListView: View {
    @ObservedObject private var store = QuickTodoStore.shared
    @ObservedObject private var settings = SettingsManager.shared.settings
    let onClose: () -> Void

    @State private var newTitle = ""
    @FocusState private var addFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            quickAddRow
            reminderControls

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: Spacing.xs) {
                    if store.items.isEmpty {
                        emptyState
                    } else {
                        ForEach(store.incompleteItems) { item in
                            QuickTodoRow(
                                item: item,
                                onToggle: { store.setCompleted(item, completed: true) },
                                onRename: { store.rename(item, to: $0) },
                                onDelete: { store.delete(item) }
                            )
                        }

                        if store.incompleteItems.isEmpty {
                            allDoneState
                        }

                        if !store.completedTodayItems.isEmpty {
                            Divider()
                                .padding(.vertical, Spacing.sm)

                            Text("DONE TODAY")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.textSecondary)
                                .padding(.horizontal, Spacing.xs)

                            ForEach(store.completedTodayItems) { item in
                                QuickTodoRow(
                                    item: item,
                                    onToggle: { store.setCompleted(item, completed: false) },
                                    onRename: { store.rename(item, to: $0) },
                                    onDelete: { store.delete(item) }
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, Spacing.xl)
                .padding(.vertical, Spacing.lg)
            }
        }
        .frame(width: 410, height: 360)
        .solidPanelStyle(cornerRadius: CornerRadius.window, borderWidth: 1.5)
        .onAppear {
            DispatchQueue.main.async { addFieldFocused = true }
        }
    }

    private var header: some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: "checklist")
                .font(.system(size: 20))
                .foregroundColor(.primaryBlue)

            VStack(alignment: .leading, spacing: 2) {
                Text("Small To-Dos").titleStyle()
                Text(remainingText)
                    .captionStyle()
            }

            Spacer()

            calendarSyncIndicator

            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundColor(.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close Small To-Dos")
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.lg)
    }

    @ViewBuilder
    private var calendarSyncIndicator: some View {
        switch store.calendarSyncStatus {
        case .idle:
            Image(systemName: "calendar")
                .foregroundColor(.textSecondary)
                .help("Apple Calendar sync starts when the list contains an item")
        case .syncing:
            ProgressView()
                .controlSize(.small)
                .help("Syncing Small To-Dos with Apple Calendar")
        case .synced:
            Image(systemName: "calendar.badge.checkmark")
                .foregroundColor(.primaryGreen)
                .help("Small To-Dos are synced with Apple Calendar")
        case .failed(let message):
            Image(systemName: "calendar.badge.exclamationmark")
                .foregroundColor(.primaryRed)
                .help(message)
        }
    }

    private var quickAddRow: some View {
        HStack(spacing: Spacing.sm) {
            TextField("Add a quick task...", text: $newTitle)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier(TextInputIdentifier.quickTodoAdd.rawValue)
                .font(.system(size: 14))
                .focused($addFieldFocused)
                .onSubmit(addTodo)

            Button(action: addTodo) {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 28)
                    .background(Color.primaryBlue)
                    .cornerRadius(CornerRadius.input)
            }
            .buttonStyle(.plain)
            .disabled(trimmedNewTitle.isEmpty)
            .opacity(trimmedNewTitle.isEmpty ? 0.5 : 1.0)
            .help("Add to-do")
            .accessibilityLabel("Add Small To-Do")
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.bottom, Spacing.lg)
    }

    private var reminderControls: some View {
        HStack(spacing: Spacing.md) {
            Toggle("Remind me", isOn: $settings.quickTodoRemindersEnabled)
                .toggleStyle(.switch)
                .onChange(of: settings.quickTodoRemindersEnabled) { enabled in
                    QuickTodoScheduler.shared.settingsDidChange(enabled: enabled)
                }

            Spacer()

            Picker("Every", selection: $settings.quickTodoReminderIntervalMinutes) {
                ForEach(QuickTodoReminderPolicy.supportedIntervalMinutes, id: \.self) { minutes in
                    Text(intervalLabel(minutes)).tag(minutes)
                }
            }
            .pickerStyle(.menu)
            .disabled(!settings.quickTodoRemindersEnabled)
            .onChange(of: settings.quickTodoReminderIntervalMinutes) { _ in
                QuickTodoScheduler.shared.intervalDidChange()
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, Spacing.xl)
        .padding(.bottom, Spacing.md)
    }

    private var emptyState: some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 34))
                .foregroundColor(.primaryGreen)
            Text("Nothing here yet").subtitleStyle()
            Text("Add a small thing above when it comes to mind.")
                .captionStyle()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.xxl)
    }

    private var allDoneState: some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.primaryGreen)
            Text("All small things are done for today.")
                .bodyStyle()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.md)
    }

    private var trimmedNewTitle: String {
        newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var remainingText: String {
        let count = store.incompleteItems.count
        return count == 1 ? "1 item remaining" : "\(count) items remaining"
    }

    private func addTodo() {
        guard store.add(title: newTitle) != nil else { return }
        newTitle = ""
        addFieldFocused = true
    }

    private func intervalLabel(_ minutes: Int) -> String {
        switch minutes {
        case 60: return "1 hour"
        case 90: return "90 minutes"
        case 120: return "2 hours"
        case 180: return "3 hours"
        case 240: return "4 hours"
        default: return "\(minutes) minutes"
        }
    }
}

private struct QuickTodoRow: View {
    let item: QuickTodoItem
    let onToggle: () -> Void
    let onRename: (String) -> Void
    let onDelete: () -> Void

    @State private var draftTitle: String
    @FocusState private var titleFocused: Bool

    init(
        item: QuickTodoItem,
        onToggle: @escaping () -> Void,
        onRename: @escaping (String) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.item = item
        self.onToggle = onToggle
        self.onRename = onRename
        self.onDelete = onDelete
        _draftTitle = State(initialValue: item.title)
    }

    var body: some View {
        HStack(spacing: Spacing.md) {
            Button(action: onToggle) {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundColor(item.isCompleted ? .primaryGreen : .textSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help(item.isCompleted ? "Mark as not done" : "Mark as done")
            .accessibilityLabel(item.isCompleted ? "Mark \(item.title) as not done" : "Mark \(item.title) as done")

            TextField("To-do title", text: $draftTitle)
                .textFieldStyle(.plain)
                .accessibilityIdentifier(TextInputIdentifier.quickTodoTitle.rawValue)
                .font(.system(size: 14, weight: item.isCompleted ? .regular : .medium))
                .foregroundColor(item.isCompleted ? .textSecondary : .textPrimary)
                .strikethrough(item.isCompleted, color: .textSecondary)
                .focused($titleFocused)
                .onSubmit(commitRename)
                .onChange(of: titleFocused) { focused in
                    if !focused { commitRename() }
                }
                .onChange(of: item.title) { title in
                    if !titleFocused { draftTitle = title }
                }

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 13))
                    .foregroundColor(.primaryRed)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Delete")
            .accessibilityLabel("Delete \(item.title)")
        }
        .padding(.vertical, Spacing.xs)
        .padding(.horizontal, Spacing.xs)
        .contentShape(Rectangle())
    }

    private func commitRename() {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            draftTitle = item.title
            return
        }
        if trimmed != item.title {
            draftTitle = trimmed
            onRename(trimmed)
        }
    }
}
