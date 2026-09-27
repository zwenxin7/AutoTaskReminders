import AppKit
import SwiftUI

struct HoverWheelOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String

    var id: Value { value }
}

enum HoverWheelRules {
    static let expansionDelay: TimeInterval = 0.3
    static let collapseDelay: TimeInterval = 0.18
    static let visibleRowOffsets = Array(-2...2)

    static func wrappedIndex(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index % count) + count) % count
    }

    static func steppedIndex(currentIndex: Int, delta: Int, count: Int) -> Int {
        wrappedIndex(currentIndex + delta, count: count)
    }

    static func normalizedMinutesSinceMidnight(_ minutes: Int) -> Int {
        wrappedIndex(minutes, count: 24 * 60)
    }
}

/// A compact value field that opens into an Apple Clock-style wheel after a
/// deliberate hover. Scrolling works immediately once the wheel is visible;
/// clicking remains available as a keyboard/accessibility-friendly fallback.
struct CompactHoverWheelPicker<Value: Hashable>: View {
    @Binding private var selection: Value

    private let options: [HoverWheelOption<Value>]
    private let compactWidth: CGFloat
    private let panelWidth: CGFloat
    private let accessibilityLabel: String

    @State private var isExpanded = false
    @State private var expansionWorkItem: DispatchWorkItem?
    @State private var collapseWorkItem: DispatchWorkItem?
    @State private var wheelOffset: CGFloat = 0

    init(
        selection: Binding<Value>,
        options: [HoverWheelOption<Value>],
        compactWidth: CGFloat = 126,
        panelWidth: CGFloat? = nil,
        accessibilityLabel: String
    ) {
        self._selection = selection
        self.options = options
        self.compactWidth = compactWidth
        self.panelWidth = panelWidth ?? max(compactWidth, 148)
        self.accessibilityLabel = accessibilityLabel
    }

    var body: some View {
        Button {
            setExpanded(!isExpanded)
        } label: {
            HStack(spacing: 6) {
                Text(selectedTitle)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.textSecondary)
            }
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundColor(.textPrimary)
            .frame(width: compactWidth, height: 30)
            .background(Color.textSecondary.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.borderColor, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .overlay {
            if isExpanded {
                wheelPanel
                    .transition(
                        .opacity.combined(
                            with: .scale(scale: 0.88, anchor: .center)
                        )
                    )
                    .zIndex(200)
            }
        }
        .frame(width: compactWidth, height: 30)
        .zIndex(isExpanded ? 200 : 0)
        .onHover(perform: handleHover)
        .onDisappear(perform: cancelScheduledChanges)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(selectedTitle)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }

    private var wheelPanel: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.textSecondary.opacity(0.13))
                .frame(height: 30)
                .padding(.horizontal, 8)

            VStack(spacing: 0) {
                ForEach(HoverWheelRules.visibleRowOffsets, id: \.self) { offset in
                    Text(title(at: offset))
                        .font(.system(
                            size: offset == 0 ? 16 : 13,
                            weight: offset == 0 ? .semibold : .medium,
                            design: .rounded
                        ))
                        .monospacedDigit()
                        .foregroundColor(.textPrimary)
                        .opacity(opacity(for: offset))
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                }
            }
            .offset(y: wheelOffset)

            ScrollWheelCaptureView(onStep: step)
                .contentShape(Rectangle())
        }
        .frame(width: panelWidth, height: 148)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.borderColor, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 14, x: 0, y: 8)
        .mask(
            LinearGradient(
                colors: [.clear, .black, .black, .black, .clear],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .onHover(perform: handleHover)
    }

    private var selectedIndex: Int {
        options.firstIndex(where: { $0.value == selection }) ?? 0
    }

    private var selectedTitle: String {
        options.first(where: { $0.value == selection })?.title
            ?? options.first?.title
            ?? "—"
    }

    private func title(at offset: Int) -> String {
        guard !options.isEmpty else { return "—" }
        let index = HoverWheelRules.wrappedIndex(
            selectedIndex + offset,
            count: options.count
        )
        return options[index].title
    }

    private func opacity(for offset: Int) -> Double {
        switch abs(offset) {
        case 0: return 1
        case 1: return 0.58
        default: return 0.24
        }
    }

    private func step(_ delta: Int) {
        guard !options.isEmpty, delta != 0 else { return }
        let nextIndex = HoverWheelRules.steppedIndex(
            currentIndex: selectedIndex,
            delta: delta,
            count: options.count
        )
        let startingOffset: CGFloat = delta > 0 ? 16 : -16
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            selection = options[nextIndex].value
            wheelOffset = startingOffset
        }
        withAnimation(.easeOut(duration: 0.14)) {
            wheelOffset = 0
        }
    }

    private func handleHover(_ hovering: Bool) {
        if hovering {
            collapseWorkItem?.cancel()
            guard !isExpanded else { return }
            expansionWorkItem?.cancel()
            let workItem = DispatchWorkItem { setExpanded(true) }
            expansionWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + HoverWheelRules.expansionDelay,
                execute: workItem
            )
        } else {
            expansionWorkItem?.cancel()
            guard isExpanded else { return }
            collapseWorkItem?.cancel()
            let workItem = DispatchWorkItem { setExpanded(false) }
            collapseWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + HoverWheelRules.collapseDelay,
                execute: workItem
            )
        }
    }

    private func setExpanded(_ expanded: Bool) {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            isExpanded = expanded
        }
    }

    private func cancelScheduledChanges() {
        expansionWorkItem?.cancel()
        collapseWorkItem?.cancel()
    }
}

struct CompactHoverTimeWheel: View {
    @Binding private var minutesSinceMidnight: Int

    private let compactWidth: CGFloat
    private let accessibilityLabel: String

    @State private var isExpanded = false
    @State private var expansionWorkItem: DispatchWorkItem?
    @State private var collapseWorkItem: DispatchWorkItem?
    @State private var hourOffset: CGFloat = 0
    @State private var minuteOffset: CGFloat = 0

    init(
        minutesSinceMidnight: Binding<Int>,
        compactWidth: CGFloat = 96,
        accessibilityLabel: String
    ) {
        self._minutesSinceMidnight = minutesSinceMidnight
        self.compactWidth = compactWidth
        self.accessibilityLabel = accessibilityLabel
    }

    var body: some View {
        Button {
            setExpanded(!isExpanded)
        } label: {
            HStack(spacing: 6) {
                Text(formattedTime)
                    .monospacedDigit()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.textSecondary)
            }
            .font(.system(size: 14, weight: .medium, design: .rounded))
            .foregroundColor(.textPrimary)
            .frame(width: compactWidth, height: 30)
            .background(Color.textSecondary.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(Color.borderColor, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .overlay {
            if isExpanded {
                timePanel
                    .transition(
                        .opacity.combined(
                            with: .scale(scale: 0.88, anchor: .center)
                        )
                    )
                    .zIndex(200)
            }
        }
        .frame(width: compactWidth, height: 30)
        .zIndex(isExpanded ? 200 : 0)
        .onHover(perform: handleHover)
        .onDisappear(perform: cancelScheduledChanges)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(formattedTime)
    }

    private var timePanel: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.textSecondary.opacity(0.13))
                .frame(height: 30)
                .padding(.horizontal, 8)

            HStack(spacing: 0) {
                wheelColumn(
                    currentValue: hour,
                    count: 24,
                    offset: hourOffset,
                    step: stepHour
                )
                Text(":")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundColor(.textPrimary)
                    .frame(width: 14)
                wheelColumn(
                    currentValue: minute,
                    count: 60,
                    offset: minuteOffset,
                    step: stepMinute
                )
            }
        }
        .frame(width: 164, height: 148)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.borderColor, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 14, x: 0, y: 8)
        .mask(
            LinearGradient(
                colors: [.clear, .black, .black, .black, .clear],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .onHover(perform: handleHover)
    }

    private func wheelColumn(
        currentValue: Int,
        count: Int,
        offset: CGFloat,
        step: @escaping (Int) -> Void
    ) -> some View {
        ZStack {
            VStack(spacing: 0) {
                ForEach(HoverWheelRules.visibleRowOffsets, id: \.self) { rowOffset in
                    Text(String(format: "%02d", HoverWheelRules.wrappedIndex(
                        currentValue + rowOffset,
                        count: count
                    )))
                    .font(.system(
                        size: rowOffset == 0 ? 17 : 13,
                        weight: rowOffset == 0 ? .semibold : .medium,
                        design: .rounded
                    ))
                    .monospacedDigit()
                    .foregroundColor(.textPrimary)
                    .opacity(opacity(for: rowOffset))
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                }
            }
            .offset(y: offset)

            ScrollWheelCaptureView(onStep: step)
                .contentShape(Rectangle())
        }
        .frame(width: 67, height: 148)
    }

    private var normalizedMinutes: Int {
        HoverWheelRules.normalizedMinutesSinceMidnight(minutesSinceMidnight)
    }

    private var hour: Int { normalizedMinutes / 60 }
    private var minute: Int { normalizedMinutes % 60 }
    private var formattedTime: String { String(format: "%02d:%02d", hour, minute) }

    private func opacity(for offset: Int) -> Double {
        switch abs(offset) {
        case 0: return 1
        case 1: return 0.58
        default: return 0.24
        }
    }

    private func stepHour(_ delta: Int) {
        let nextHour = HoverWheelRules.wrappedIndex(hour + delta, count: 24)
        animateStep(delta: delta, wheelOffset: $hourOffset) {
            minutesSinceMidnight = nextHour * 60 + minute
        }
    }

    private func stepMinute(_ delta: Int) {
        let nextMinute = HoverWheelRules.wrappedIndex(minute + delta, count: 60)
        animateStep(delta: delta, wheelOffset: $minuteOffset) {
            minutesSinceMidnight = hour * 60 + nextMinute
        }
    }

    private func animateStep(
        delta: Int,
        wheelOffset: Binding<CGFloat>,
        update: () -> Void
    ) {
        guard delta != 0 else { return }
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            update()
            wheelOffset.wrappedValue = delta > 0 ? 16 : -16
        }
        withAnimation(.easeOut(duration: 0.14)) {
            wheelOffset.wrappedValue = 0
        }
    }

    private func handleHover(_ hovering: Bool) {
        if hovering {
            collapseWorkItem?.cancel()
            guard !isExpanded else { return }
            expansionWorkItem?.cancel()
            let workItem = DispatchWorkItem { setExpanded(true) }
            expansionWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + HoverWheelRules.expansionDelay,
                execute: workItem
            )
        } else {
            expansionWorkItem?.cancel()
            guard isExpanded else { return }
            collapseWorkItem?.cancel()
            let workItem = DispatchWorkItem { setExpanded(false) }
            collapseWorkItem = workItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + HoverWheelRules.collapseDelay,
                execute: workItem
            )
        }
    }

    private func setExpanded(_ expanded: Bool) {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            isExpanded = expanded
        }
    }

    private func cancelScheduledChanges() {
        expansionWorkItem?.cancel()
        collapseWorkItem?.cancel()
    }
}

private struct ScrollWheelCaptureView: NSViewRepresentable {
    let onStep: (Int) -> Void

    func makeNSView(context: Context) -> ScrollWheelCaptureNSView {
        let view = ScrollWheelCaptureNSView()
        view.onStep = onStep
        return view
    }

    func updateNSView(_ nsView: ScrollWheelCaptureNSView, context: Context) {
        nsView.onStep = onStep
    }
}

private final class ScrollWheelCaptureNSView: NSView {
    var onStep: ((Int) -> Void)?
    private var accumulatedDelta: CGFloat = 0

    override var acceptsFirstResponder: Bool { true }

    override func scrollWheel(with event: NSEvent) {
        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 16 : 1
        accumulatedDelta += event.scrollingDeltaY

        while abs(accumulatedDelta) >= threshold {
            let direction = accumulatedDelta > 0 ? 1 : -1
            onStep?(direction)
            accumulatedDelta -= CGFloat(direction) * threshold
        }

        if event.phase.contains(.ended) || event.momentumPhase.contains(.ended) {
            accumulatedDelta = 0
        }
    }
}
