import SwiftUI

struct MiniProgressView: View {
    @ObservedObject var model: MiniProgressViewModel
    let onUpdateProgress: (Double) -> Bool
    let onPauseResume: () -> Bool
    let onFinishSession: (Double) -> Bool
    let onAddNote: (String, Double) -> Bool
    let onCollapseRequested: () -> Void
    
    @State private var noteText = ""
    @State private var isExpanded = false
    @State private var draftProgress: Double?

    private var item: MiniProgressItem { model.item }
    
    private var currentProgress: Double {
        draftProgress ?? item.progress
    }
    
    var body: some View {
        expandedWindow
    }

    private var expandedWindow: some View {
        VStack(spacing: Spacing.sm) {
            HStack(spacing: Spacing.sm) {
                Text(item.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                Spacer()
                Button(action: onCollapseRequested) {
                    Image(systemName: "rectangle.compress.vertical")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.plain)
                .help("Collapse to the active task companion")
                .accessibilityLabel("Collapse mini progress")
            }
            .padding(.horizontal, Spacing.md)
            
            Text(formatTime(item.elapsedTime))
                .timerStyle()
            
            Text("\(Int(currentProgress * 100))% complete").captionStyle()
            
            HStack {
                Button(action: { draftProgress = max(0, currentProgress - 0.05) }) {
                    Image(systemName: "minus")
                }.buttonStyle(.plain)
                Slider(value: Binding(get: { currentProgress }, set: { draftProgress = $0 }), in: 0...1.0)
                    .tint(.primaryGreen)
                Button(action: { draftProgress = min(1.0, currentProgress + 0.05) }) {
                    Image(systemName: "plus")
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, Spacing.md)
            
            TextField("Add a note...", text: $noteText)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier(TextInputIdentifier.miniProgressNote.rawValue)
                .font(.system(size: 11))
                .padding(.horizontal, Spacing.md)
                .onSubmit { _ = commitDraftNote() }
            
            HStack {
                Button(item.isPaused ? "Resume" : "Pause") { _ = onPauseResume() }
                    .buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button("Update Progress") {
                    guard commitDraftNote() else { return }
                    if onUpdateProgress(currentProgress) {
                        draftProgress = nil
                    }
                }
                .buttonStyle(PrimaryButtonStyle(color: currentProgress >= 1 ? .primaryGreen : nil,
                                                fallback: .primaryBlue))
            }
            .padding(.horizontal, Spacing.md)

            Button(action: finishForNow) {
                Label("That's It for Now", systemImage: "stop.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle(color: .primaryGreen))
            .padding(.horizontal, Spacing.md)
            .disabled(currentProgress >= 1.0)
            .help(currentProgress >= 1.0 ? "Use Update Progress to complete at 100%" : "Save this session and close the mini window")
            
            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Session History").captionStyle()
                    ForEach(item.sessions) { session in
                        HStack {
                            Circle().frame(width: 6, height: 6).foregroundColor(.primaryGreen)
                            Text(session.startTime, style: .time).font(.system(size: 10))
                            if !session.note.isEmpty {
                                Text("— \(session.note)").font(.system(size: 10)).foregroundColor(.textSecondary)
                            }
                        }
                    }
                }
                .padding(.horizontal, Spacing.md)
            }
            
            Button(isExpanded ? "Hide History" : "Show History") {
                isExpanded.toggle()
            }
            .font(.system(size: 11))
            .buttonStyle(.plain)
            .foregroundColor(.accentColor)
        }
        .padding(.vertical, Spacing.sm)
        .frame(width: 340)
        .solidPanelStyle(cornerRadius: CornerRadius.card, borderWidth: 1.5)
        .listTheme(item.type == .task ? item.reminderListIdentifier : nil)
    }

    @discardableResult
    private func commitDraftNote() -> Bool {
        let trimmed = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        guard onAddNote(trimmed, currentProgress) else { return false }
        noteText = ""
        return true
    }

    private func finishForNow() {
        guard commitDraftNote() else { return }
        _ = onFinishSession(currentProgress)
    }
    
    func formatTime(_ t: TimeInterval) -> String {
        let h = Int(t) / 3600
        let m = (Int(t) % 3600) / 60
        let s = Int(t) % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
    
    var isOvertime: Bool {
        item.elapsedTime > TimeInterval(item.estimatedMinutes * 60)
    }
}

extension ProgressSession: Identifiable {
    var id: Double { startTime.timeIntervalSince1970 }
}
