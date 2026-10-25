import SwiftUI

struct ProgressNotesHistoryView: View {
    let notes: [ProgressSegment]
    var maximumCount = 3
    var showEmptyState = true
    var compact = false
    var maximumNoteLines: Int? = 3

    private var visibleNotes: [ProgressSegment] {
        Array(notes.sorted { $0.timestamp < $1.timestamp }.suffix(maximumCount).reversed())
    }

    var body: some View {
        if visibleNotes.isEmpty && !showEmptyState {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: compact ? 3 : Spacing.xs) {
                Label("Progress Notes", systemImage: "note.text")
                    .font(.system(size: compact ? 10 : 12, weight: .semibold))
                    .foregroundColor(.textSecondary)

                if visibleNotes.isEmpty {
                    Text("No progress notes yet")
                        .font(.system(size: 11))
                        .foregroundColor(.textSecondary)
                } else {
                    ForEach(visibleNotes) { note in
                        HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                            Text("\(Int(note.progress * 100))%")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(.primaryGreen)
                                .frame(width: 34, alignment: .leading)
                            Text(note.note)
                                .font(.system(size: compact ? 10 : 11))
                                .foregroundColor(.textPrimary)
                                .lineLimit(compact ? 1 : maximumNoteLines)
                            Spacer(minLength: 4)
                            Text(note.timestamp.formatted(date: compact ? .omitted : .abbreviated, time: .shortened))
                                .font(.system(size: 9))
                                .foregroundColor(.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }
}
