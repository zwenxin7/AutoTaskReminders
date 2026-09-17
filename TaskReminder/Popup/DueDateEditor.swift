import SwiftUI

struct DueDateEditor: View {
    @Binding var dueDate: Date?
    @State private var showsCalendar = false
    
    private var dateBinding: Binding<Date> {
        Binding(
            get: { dueDate ?? Date() },
            set: { dueDate = Calendar.current.startOfDay(for: $0) }
        )
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("Due Date").captionStyle()
            HStack(spacing: Spacing.sm) {
                DatePicker(
                    "",
                    selection: dateBinding,
                    displayedComponents: .date
                )
                .labelsHidden()
                
                Button(action: { showsCalendar.toggle() }) {
                    Image(systemName: "calendar")
                        .font(.system(size: 15, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundColor(.primaryBlue)
                .popover(isPresented: $showsCalendar, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: Spacing.md) {
                        DatePicker(
                            "Due Date",
                            selection: dateBinding,
                            displayedComponents: .date
                        )
                        .datePickerStyle(.graphical)
                        HStack {
                            Button("Clear") {
                                dueDate = nil
                                showsCalendar = false
                            }
                            .buttonStyle(SecondaryButtonStyle())
                            Spacer()
                            Button("Done") {
                                showsCalendar = false
                            }
                            .buttonStyle(PrimaryButtonStyle(color: .primaryBlue))
                        }
                    }
                    .padding()
                    .frame(width: 320)
                    .background(Color.cardBackground)
                }
                
                Button("Clear") {
                    dueDate = nil
                }
                .buttonStyle(GhostButtonStyle())
                
                Spacer()
                
                Text(dueDateLabel)
                    .captionStyle()
            }
        }
    }
    
    private var dueDateLabel: String {
        guard let dueDate else { return "No due date" }
        return dueDate.formatted(date: .abbreviated, time: .omitted)
    }
}
