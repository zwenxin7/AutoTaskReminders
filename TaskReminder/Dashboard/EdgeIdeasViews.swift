import SwiftUI

/// Ideas shown above the bar when things are quiet.
struct EdgeIdeaPicksView: View {
    @ObservedObject var ideas: EdgeIdeasModel

    var body: some View {
        if !ideas.picks.isEmpty {
            VStack(spacing: 0) {
                Divider()
                ForEach(ideas.picks) { EdgeIdeaRow(idea: $0, ideas: ideas, isPick: true) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Ideas for this week")
            .accessibilityIdentifier("edge-idea-picks")
        }
    }
}

struct EdgeIdeasListView: View {
    @ObservedObject var ideas: EdgeIdeasModel
    @FocusState private var isFocused: Bool

    var body: some View {
        let rows = ideas.rows
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                TextField("Add an idea…", text: $ideas.draft)
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .focused($isFocused)
                    .onSubmit { Task { await ideas.submit(); isFocused = ideas.isPresented && ideas.prompt == nil } }
                    .onExitCommand { _ = ideas.handleEscape() }
                    .accessibilityLabel("Add an idea")
                    .accessibilityIdentifier(TextInputIdentifier.ideaAdd.rawValue)
                if ideas.isWorking { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 12).frame(height: 34)
            .background(Color.primary.opacity(0.025))
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
            if ideas.store.isListMissing {
                HStack(spacing: 5) {
                    Text("Your Ideas list couldn't be found.").foregroundColor(.primaryRed)
                    Spacer(minLength: 2)
                    Button("Choose list…") { ideas.show(.setup) }
                        .buttonStyle(EdgePlanningButtonStyle())
                        .accessibilityIdentifier("edge-ideas-choose-list")
                }
                .font(.system(size: 10)).padding(.horizontal, 12).padding(.vertical, 5)
            }
            Divider()
            if rows.isEmpty {
                Text("Save things you'd like to do someday.")
                    .font(.system(size: 10.5)).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) { ForEach(rows) { EdgeIdeaRow(idea: $0, ideas: ideas) } }
                }
                .frame(height: min(CGFloat(rows.count), 6) * EdgeDeadlineLayout.rowHeight)
                .accessibilityIdentifier("edge-ideas-list")
            }
        }
        .onChange(of: isFocused) { focused in
            let value = focused && ideas.isPresented
            if ideas.isTyping != value { ideas.isTyping = value }
        }
        .onChange(of: ideas.isTyping) { typing in if isFocused != typing { isFocused = typing } }
        .onDisappear { if ideas.isTyping { ideas.isTyping = false } }
    }
}

private struct EdgeIdeaRow: View {
    let idea: Idea
    @ObservedObject var ideas: EdgeIdeasModel
    var isPick = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var title: String { idea.title.isEmpty ? "Untitled idea" : idea.title }
    private var id: String { (isPick ? "edge-idea-pick-" : "edge-idea-") + idea.id }

    var body: some View {
        HStack(spacing: 4) {
            if isPick {
                Image(systemName: "lightbulb").font(.system(size: 9.5)).foregroundColor(.secondary)
                    .frame(width: 14).accessibilityHidden(true)
            }
            Text(title).font(.system(size: 11.5)).tracking(-0.1).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(title)
            if let added = ideas.added[idea.id] {
                Text("Added").font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(EdgePlanningStyle.accent(colorScheme)).padding(.trailing, 6)
                    .accessibilityLabel("\(title), added to \(added.week)")
                    .accessibilityIdentifier(id + "-added")
            } else {
                Menu { actions } label: {
                    Image(systemName: "ellipsis").font(.system(size: 10)).frame(width: 22, height: 24)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22)
                .foregroundColor(.secondary)
                .help("More").accessibilityLabel("More for \(title)")
                .accessibilityIdentifier(id + "-menu")
                Button { Task { await ideas.add(idea, to: ideas.thisWeek) } } label: {
                    Image(systemName: "plus").font(.system(size: 10.5, weight: .medium))
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundColor(EdgePlanningStyle.accent(colorScheme))
                .help(ideas.store.target.map { "Add to This Week, in \($0.title)" } ?? "Add to This Week. You'll choose a list.")
                .accessibilityLabel("Add \(title) to This Week")
                .accessibilityIdentifier(id + "-add")
            }
        }
        .disabled(ideas.isWorking)
        .padding(.leading, isPick ? 8 : 12).padding(.trailing, 3)
        .frame(height: EdgeDeadlineLayout.rowHeight)
        .background(isHovered ? Color.primaryBlue.opacity(0.025) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.5) }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var actions: some View {
        Menu("Add to This Week in…") {
            ForEach(ideas.store.targets, id: \.calendarIdentifier) { list in
                Button(list.title) { Task { await ideas.add(idea, to: ideas.thisWeek, listID: list.calendarIdentifier) } }
            }
        }
        .disabled(ideas.store.targets.isEmpty)
        Button("Add to Next Week") { Task { await ideas.add(idea, to: ideas.nextWeek) } }
        Divider()
        Button("Delete…") { ideas.show(.delete(idea)) }
    }
}

/// Choices shown inside the panel. A separate popover would count as leaving it.
struct EdgeIdeaPromptView: View {
    let prompt: EdgeIdeasModel.Prompt
    @ObservedObject var ideas: EdgeIdeasModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch prompt {
            case .setup: setup
            case .lists(let idea, let period): lists(idea, period)
            case .delete(let idea): delete(idea)
            }
            if let error = ideas.error {
                text(error).foregroundColor(.primaryRed).accessibilityIdentifier("edge-idea-prompt-error")
            }
        }
        .disabled(ideas.isWorking)
        .buttonStyle(EdgePlanningButtonStyle())
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) { Divider() }
        .shadow(color: .black.opacity(0.12), radius: 10, y: -4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("edge-idea-prompt")
    }

    @ViewBuilder private var setup: some View {
        let lists = ideas.store.existingLists
        header(ideas.store.isListMissing ? "Choose a list for Ideas" : "You already have an Ideas list")
        if !lists.isEmpty {
            text("If you use it here, its reminders become ideas. They'll leave your tasks, and their planned sessions and timers will end.")
        }
        ForEach(lists, id: \.calendarIdentifier) { list in
            let count = ideas.taskCount(in: list.calendarIdentifier)
            Button {
                Task { await ideas.setUp(listID: list.calendarIdentifier) }
            } label: {
                Text(lists.count == 1 && !ideas.store.isListMissing ? "Use this list · \(reminders(count))"
                    : "Use “\(list.title)”" + (list.sourceTitle.map { " in \($0)" } ?? "") + " · \(reminders(count))")
            }
            .accessibilityIdentifier("edge-ideas-use-\(list.calendarIdentifier)")
        }
        if let title = ideas.store.newListTitle {
            Button("Create “\(title)”") { Task { await ideas.setUp(listID: nil) } }
                .help("With Siri, use the name \(title)")
                .accessibilityIdentifier("edge-ideas-create")
        }
    }

    @ViewBuilder private func lists(_ idea: Idea, _ period: FocusPeriod) -> some View {
        let targets = ideas.store.targets
        header("Choose a list for this task")
        text(targets.isEmpty ? "Create another list in the same Reminders account as Ideas, then try again."
            : "“\(idea.title)” will be added to \(ideas.weekName(period)). Next time, + will use this list.")
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(targets, id: \.calendarIdentifier) { list in
                    Button(list.title) { Task { await ideas.add(idea, to: period, listID: list.calendarIdentifier) } }
                        .accessibilityIdentifier("edge-idea-list-\(list.calendarIdentifier)")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: min(CGFloat(targets.count), 6) * 28)
    }

    @ViewBuilder private func delete(_ idea: Idea) -> some View {
        header("Delete this idea?")
        text("“\(idea.title)” will be permanently deleted from Reminders on all your devices. This can't be undone.")
        HStack(spacing: 6) {
            Button("Cancel") { ideas.closePrompt() }.accessibilityIdentifier("edge-idea-cancel")
            Button { Task { await ideas.delete(idea) } } label: { Text("Delete").foregroundColor(.primaryRed) }
                .accessibilityIdentifier("edge-idea-delete")
        }
    }

    private func reminders(_ count: Int) -> String { count == 1 ? "1 reminder" : "\(count) reminders" }

    private func text(_ value: String) -> Text { Text(value).font(.system(size: 10.5)) }

    private func header(_ title: String) -> some View {
        HStack(alignment: .top) {
            Text(title).font(.system(size: 12.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button { ideas.closePrompt() } label: { Image(systemName: "xmark").frame(width: 24, height: 24) }
                .buttonStyle(.plain).foregroundColor(.secondary)
                .help("Close · Escape").accessibilityLabel("Close").accessibilityIdentifier("edge-idea-prompt-close")
        }
    }
}
