import SwiftUI

struct PriorityMapView: View {
    enum Presentation { case classification, compact, reminder }
    @Binding var assessment: PriorityAssessment?
    var presentation: Presentation = .classification
    @Environment(\.listTheme) private var theme
    @State private var preview: PriorityAssessment?
    @GestureState private var dragPreview: PriorityAssessment?
    @State private var isDragCancelled = false
    @FocusState private var hasKeyboardFocus: Bool

    private var accent: Color { theme?.accent ?? .primaryBlue }
    private var isCompact: Bool { presentation != .classification }
    private var displayed: PriorityAssessment? {
        if dragPreview != nil, isDragCancelled { return assessment }
        return dragPreview ?? preview ?? assessment
    }

    var body: some View {
        if isCompact {
            VStack(spacing: 3) {
                plot.frame(width: 180, height: presentation == .reminder ? 88 : 84)
                HStack {
                    Text("Urgency ↑")
                    Spacer()
                    Text("Importance →")
                }
                .font(.system(size: presentation == .reminder ? 11 : 8)).foregroundColor(.textSecondary)
            }
            .frame(width: 180)
        } else {
            VStack(alignment: .leading, spacing: Spacing.md) {
                Text("How important and urgent does it feel?")
                    .font(.system(size: 15, weight: .semibold))
                Text("More important to the right. More urgent toward the top.")
                    .font(.system(size: 11))
                    .foregroundColor(.textSecondary)
    
                Text("↑ Further delay could have consequences")
                    .font(.system(size: 10))
                    .foregroundColor(.textSecondary)
                    .frame(maxWidth: .infinity)
                HStack(spacing: 8) {
                    Text("Urgency")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(-90))
                        .fixedSize()
                        .frame(width: 16)
                    plot
                }
                HStack {
                    Text("Small impact")
                    Spacer()
                    Text("Importance →").fontWeight(.semibold)
                    Spacer()
                    Text("Core goal / large impact")
                }
                .font(.system(size: 10))
                .foregroundColor(.textSecondary)
                .padding(.leading, 24)
    
                VStack(alignment: .leading, spacing: 4) {
                    Text(displayed?.summary ?? "Place a point based on your own judgment")
                        .font(.system(size: 12, weight: .semibold))
                    Text(displayed?.explanation ?? "Click to choose. Drag to refine. No numeric score needed.")
                        .font(.system(size: 11))
                        .foregroundColor(.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(10)
                .listThemeSurface(.inner, radius: 8, borderWidth: 0.5)
    
                if hasKeyboardFocus, let preview {
                    Button("Use this position") {
                        assessment = preview
                        self.preview = nil
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.return, modifiers: [])
                }
            }
            .padding(14)
            .listThemeSurface(.inner, radius: 12)
        }
    }

    private var plot: some View {
        GeometryReader { geometry in
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.textSecondary.opacity(0.035))
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        quadrant("Handle soon", alignment: .topLeading)
                        quadrant("Prioritize", alignment: .topTrailing)
                    }
                    HStack(spacing: 0) {
                        quadrant("Can wait", alignment: .bottomLeading)
                        quadrant("Make time", alignment: .bottomTrailing)
                    }
                }
                Path { path in
                    path.move(to: CGPoint(x: 0, y: geometry.size.height / 2))
                    path.addLine(to: CGPoint(x: geometry.size.width, y: geometry.size.height / 2))
                    path.move(to: CGPoint(x: geometry.size.width / 2, y: 0))
                    path.addLine(to: CGPoint(x: geometry.size.width / 2, y: geometry.size.height))
                }
                .stroke(theme?.accent.opacity(0.25) ?? Color.borderColor,
                        style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                if let displayed {
                    Circle()
                        .fill(preview == nil ? accent : accent.opacity(0.3))
                        .frame(width: isCompact ? 8 : 16, height: isCompact ? 8 : 16)
                        .overlay(Circle().stroke(accent, lineWidth: 2))
                        .background(Circle().fill(accent.opacity(0.12)).frame(width: isCompact ? 18 : 30, height: isCompact ? 18 : 30))
                        .position(
                            x: min(max(CGFloat(displayed.importance) * geometry.size.width, 9), geometry.size.width - 9),
                            y: min(max(CGFloat(1 - displayed.urgency) * geometry.size.height, 9), geometry.size.height - 9)
                        )
                        .allowsHitTesting(false)
                } else {
                    Text(isCompact ? "Not mapped" : "Place a point")
                        .font(.system(size: isCompact ? 9 : 11))
                        .foregroundColor(.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.cardBackground)
                        .cornerRadius(6)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme?.accent.opacity(0.35) ?? .borderColor))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("priority-map"))
                    .updating($dragPreview) { value, state, _ in
                        state = point(at: value.location, in: geometry.size)
                    }
                    .onEnded {
                        guard !isDragCancelled else { return }
                        assessment = point(at: $0.location, in: geometry.size)
                        preview = nil
                    }
            )
            .coordinateSpace(name: "priority-map")
            .onContinuousHover { phase in
                guard !isCompact, dragPreview == nil else { return }
                switch phase {
                case .active(let location): preview = point(at: location, in: geometry.size)
                case .ended: preview = nil
                }
            }
        }
        .frame(height: isCompact ? (presentation == .reminder ? 88 : 84) : 220)
        .focusable()
        .focused($hasKeyboardFocus)
        .onMoveCommand { direction in move(direction) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Perceived importance and urgency")
        .accessibilityValue(displayed?.summary ?? "Not yet assessed")
        .accessibilityHint(isCompact ? "Click, drag or use arrow keys to adjust priority." : "Use the arrow keys to move, then Return to choose this position.")
        .onChange(of: dragPreview != nil) { if $0 { isDragCancelled = false } }
        .onChange(of: hasKeyboardFocus) {
            if !$0 { preview = nil; if dragPreview != nil { isDragCancelled = true } }
        }
        .onExitCommand { preview = nil; if dragPreview != nil { isDragCancelled = true } }
        .accessibilityAction(named: "Increase importance") { move(.right) }
        .accessibilityAction(named: "Decrease importance") { move(.left) }
        .accessibilityAction(named: "Increase urgency") { move(.up) }
        .accessibilityAction(named: "Decrease urgency") { move(.down) }
        .accessibilityAction(named: "Use this position") {
            if let preview { assessment = preview; self.preview = nil }
        }
    }

    private func quadrant(_ title: String, alignment: Alignment) -> some View {
        Text(title)
            .font(.system(size: presentation == .reminder ? 10 : isCompact ? 9 : 11, weight: .medium))
            .foregroundColor(.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .padding(isCompact ? 6 : 12)
            .allowsHitTesting(false)
    }

    private func point(at location: CGPoint, in size: CGSize) -> PriorityAssessment {
        PriorityAssessment(
            importance: Double(location.x / max(size.width, 1)),
            urgency: Double(1 - location.y / max(size.height, 1))
        )
    }

    private func move(_ direction: MoveCommandDirection) {
        let point = displayed ?? PriorityAssessment(importance: 0.5, urgency: 0.5)
        let dx = direction == .right ? 0.08 : direction == .left ? -0.08 : 0
        let dy = direction == .up ? 0.08 : direction == .down ? -0.08 : 0
        guard dx != 0 || dy != 0 else { return }
        let adjusted = PriorityAssessment(importance: point.importance + dx, urgency: point.urgency + dy)
        if isCompact { assessment = adjusted } else { preview = adjusted }
    }
}
