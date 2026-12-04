import SwiftUI

/// The full-screen timer. Sizes are in points of a 1710 × 1107 screen and scale with the display,
/// so the time reads the same from across the room on any Mac.
struct FocusModeView: View {
    @ObservedObject var model: MiniProgressViewModel
    @ObservedObject var state: FocusModeState
    @ObservedObject private var listThemes = ListThemeStore.shared
    @Environment(\.colorScheme) private var macScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let actions: FocusModeActions
    let onLeave: () -> Void
    @State private var now = Date()
    @State private var turn: Double = 0
    @State private var lastPhase: FocusTimerPhase?
    @State private var alertStart: Date?

    private var dark: Bool { state.theme.appearance.isDark(macIsDark: macScheme == .dark) }
    private var style: FocusModeStyle { state.theme.style }
    private var animate: Bool { !reduceMotion }

    private var listAccent: Color? {
        guard model.item.type == .task, let hex = listThemes.colorHex(for: model.item.reminderListIdentifier) else { return nil }
        return ListThemeTokens(colorHex: hex, colorScheme: dark ? .dark : .light).accent
    }

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / 1710, geo.size.height / 1107)
            let reading = FocusModeReading(item: model.item)
            let palette = FocusPalette.make(style, dark: dark)
            let accent = FocusPalette.accent(reading.kind, dark: dark, listAccent: listAccent)
            ZStack {
                palette.background
                backdrop(reading)
                VStack(spacing: 0) {
                    header(palette, accent, s)
                    Spacer(minLength: 0)
                    stage(reading, palette, accent, s)
                    controls(reading, palette, s).padding(.top, 34 * s)
                    if let error = model.saveError {
                        Text(error).font(.system(size: 18 * s)).foregroundColor(FocusPalette.accent(.alert, dark: dark, listAccent: nil))
                            .multilineTextAlignment(.center).frame(maxWidth: 900 * s).padding(.top, 14 * s)
                    }
                    Spacer(minLength: 0)
                    footer(reading, palette, accent, s)
                }
                alertEdge(s)
                if state.isPicking { picker(s).transition(.opacity.combined(with: .move(edge: .bottom))) }
            }
            .foregroundColor(palette.text)
            .environment(\.colorScheme, dark ? .dark : .light)
        }
        .ignoresSafeArea()
        .onContinuousHover { _ in state.noteActivity() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { now = $0 }
        .onAppear { lastPhase = model.item.focusTimer?.phase }
        .onChange(of: model.item.focusTimer?.phase) { phase in
            // The hourglass turns over when a break or the next focus starts.
            if phase?.isRunning == true, lastPhase?.isRunning == false, animate {
                var still = Transaction()
                still.disablesAnimations = true
                withTransaction(still) { turn = -180 }
                DispatchQueue.main.async { withAnimation(.timingCurve(0.6, 0, 0.3, 1, duration: 1.1)) { turn = 0 } }
            }
            lastPhase = phase
        }
        .onChange(of: model.item.focusTimer?.alertID) { id in
            guard let id else { alertStart = nil; return }
            let start = Date()
            alertStart = start
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) { if alertStart == start, id == model.item.focusTimer?.alertID { alertStart = nil } }
        }
        .animation(animate ? .easeInOut(duration: 0.35) : nil, value: state.controlsVisible)
        .animation(animate ? .easeOut(duration: 0.22) : nil, value: state.isPicking)
        .animation(animate ? .easeInOut(duration: 0.4) : nil, value: state.theme)
    }

    // MARK: Parts

    private func header(_ palette: FocusPalette, _ accent: Color, _ s: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 20 * s) {
            HStack(spacing: 14 * s) {
                Capsule().fill(accent).frame(width: 6 * s, height: 34 * s)
                Text(model.item.title).font(.system(size: 38 * s, weight: .semibold)).lineLimit(2)
            }
            Spacer(minLength: 20 * s)
            Text(now.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 30 * s)).monospacedDigit().foregroundColor(palette.muted)
        }
        .padding(.horizontal, 72 * s).padding(.top, 54 * s)
    }

    @ViewBuilder private func backdrop(_ reading: FocusModeReading) -> some View {
        switch style {
        case .tide: TideBackdrop(remaining: reading.remainingFraction, onBreak: reading.kind == .rest, dark: dark,
                                 animate: animate && reading.isRunning)
        case .sunset: SunsetBackdrop(remaining: reading.remainingFraction, dark: dark)
        default: EmptyView()
        }
    }

    @ViewBuilder private func stage(_ reading: FocusModeReading, _ palette: FocusPalette, _ accent: Color, _ s: CGFloat) -> some View {
        switch style {
        case .hourglass, .candle:
            HStack(spacing: 100 * s) {
                Group {
                    if style == .hourglass {
                        HourglassFigure(remaining: reading.remainingFraction, flowing: reading.isRunning, palette: palette, animate: animate)
                            .rotationEffect(.degrees(turn))
                    } else {
                        CandleFigure(remaining: reading.remainingFraction,
                                     flame: reading.kind == .alert ? .out : reading.kind == .paused ? .low : .lit,
                                     palette: palette, animate: animate)
                    }
                }
                .frame(height: 620 * s)
                VStack(alignment: .leading, spacing: 6 * s) {
                    phaseLabel(reading, palette, accent, s)
                    digits(reading, size: 230 * s, weight: .light)
                    whenLabel(reading, palette, s)
                }
            }
        case .flip:
            VStack(spacing: 6 * s) {
                phaseLabel(reading, palette, accent, s)
                FlipClock(text: reading.clockText, cardHeight: 296 * s, palette: palette, animate: animate)
                    .opacity(reading.kind == .paused ? 0.45 : 1)
                    .padding(.vertical, 16 * s)
                    .accessibilityElement().accessibilityLabel("Time").accessibilityValue(reading.clockText)
                whenLabel(reading, palette, s)
            }
        case .minutes:
            VStack(spacing: 6 * s) {
                phaseLabel(reading, palette, accent, s)
                digits(reading, size: 230 * s, weight: .ultraLight)
                MinuteDots(dots: FocusMinuteDot.dots(phaseDuration: reading.phaseDuration, elapsed: reading.elapsedInPhase),
                           size: 44 * s, accent: accent, empty: palette.button)
                    .padding(.top, 34 * s).padding(.bottom, 12 * s)
                whenLabel(reading, palette, s)
            }
        case .words:
            let words = FocusModeWords.sentence(for: reading)
            VStack(spacing: 6 * s) {
                phaseLabel(reading, palette, accent, s)
                (Text(words.lead) + Text(words.accent).foregroundColor(accent) + Text(words.trail))
                    .font(.system(size: 150 * s, weight: .bold))
                    .tracking(-3 * s)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: 1400 * s)
                    .opacity(reading.kind == .paused ? 0.45 : 1)
                    .padding(.top, 14 * s).padding(.bottom, 24 * s)
                whenLabel(reading, palette, s)
            }
        case .tide, .sunset:
            VStack(spacing: 6 * s) {
                phaseLabel(reading, palette, accent, s)
                digits(reading, size: (style == .sunset ? 280 : 300) * s, weight: .ultraLight)
                whenLabel(reading, palette, s)
            }
            .shadow(color: .black.opacity(style == .sunset ? 0.25 : 0.12), radius: 24 * s, y: 2 * s)
            .padding(.bottom, style == .sunset ? 150 * s : 0)
        }
    }

    private func phaseLabel(_ reading: FocusModeReading, _ palette: FocusPalette, _ accent: Color, _ s: CGFloat) -> some View {
        let title: String
        switch reading.kind {
        case .alert: title = reading.phase == .workComplete ? "Focus complete" : "Break over"
        case .paused: title = "Paused"
        case .rest: title = "Break"
        case .work: title = "Focus"
        }
        return HStack(spacing: 12 * s) {
            if reading.kind == .alert { Image(systemName: "bell.fill") }
            Text(title.uppercased()).tracking(26 * s * 0.14)
        }
        .font(.system(size: 26 * s, weight: .semibold))
        .foregroundColor(reading.kind == .work ? palette.muted : accent)
    }

    private func digits(_ reading: FocusModeReading, size: CGFloat, weight: Font.Weight) -> some View {
        Text(reading.clockText)
            .font(.system(size: size, weight: weight))
            .monospacedDigit()
            .lineLimit(1)
            .opacity(reading.kind == .paused ? 0.45 : 1)
            .accessibilityLabel("Time")
            .accessibilityValue(reading.clockText)
    }

    private func whenLabel(_ reading: FocusModeReading, _ palette: FocusPalette, _ s: CGFloat) -> some View {
        var text = whenText(reading)
        if style == .words, reading.kind != .alert { text = "\(reading.clockText) · \(text)" }
        return Text(text).font(.system(size: 28 * s)).monospacedDigit().foregroundColor(palette.muted)
    }

    private func whenText(_ reading: FocusModeReading) -> String {
        let end = now.addingTimeInterval(reading.shownTime).formatted(date: .omitted, time: .shortened)
        switch reading.kind {
        case .alert: return reading.phase == .workComplete ? "Take a break when you’re ready" : "Ready for the next round?"
        case .paused: return "Press Space to resume"
        case .rest: return "Back to work at \(end)"
        case .work:
            if reading.isCountdown { return "Ends at \(end)" }
            guard let minutes = model.item.scheduledWorkMinutes else { return "Time worked" }
            let left = Double(minutes * 60) - reading.shownTime
            return left > 0 ? "Planned until \(now.addingTimeInterval(left).formatted(date: .omitted, time: .shortened))"
                : "Past the planned \(minutes) min"
        }
    }

    @ViewBuilder private func controls(_ reading: FocusModeReading, _ palette: FocusPalette, _ s: CGFloat) -> some View {
        let pinned = reading.kind == .alert
        HStack(spacing: 14 * s) {
            if pinned, let clock = model.item.focusTimer {
                if clock.phase == .workComplete {
                    pill("Start \(clock.settings.breakMinutes)-min break", primary: true, palette, s) { _ = actions.timerAction(.startBreak) }
                    pill("Keep working", palette, s) { _ = actions.timerAction(.keepWorking) }
                } else if clock.shouldChooseNextTask {
                    pill("Choose next task", primary: true, palette, s) { onLeave(); actions.openDetails() }
                } else {
                    pill("Start next focus", primary: true, palette, s) { _ = actions.timerAction(.continueTask) }
                    pill("5 more minutes", palette, s) { _ = actions.timerAction(.continueBreak(minutes: 5)) }
                }
            } else {
                pill(model.item.isPaused ? "Resume" : "Pause", symbol: model.item.isPaused ? "play.fill" : "pause.fill",
                     key: "space", palette, s) { _ = actions.pauseResume() }
                pill("Theme", symbol: "circle.lefthalf.filled", palette, s) { state.isPicking = true }
            }
            pill("Leave", key: "esc", palette, s) { onLeave() }
        }
        .frame(minHeight: 62 * s)
        .opacity(state.isPicking ? 0 : (pinned || state.controlsVisible ? 1 : 0))
        .allowsHitTesting(!state.isPicking && (pinned || state.controlsVisible))
    }

    private func pill(_ title: String, primary: Bool = false, symbol: String? = nil, key: String? = nil,
                      _ palette: FocusPalette, _ s: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: { state.noteActivity(); action() }) {
            HStack(spacing: 10 * s) {
                if let symbol { Image(systemName: symbol).font(.system(size: 17 * s)) }
                Text(title)
                if let key { Text(key).font(.system(size: 15 * s)).opacity(0.6) }
            }
            .font(.system(size: 21 * s, weight: primary ? .semibold : .regular))
            .padding(.horizontal, 30 * s).padding(.vertical, 14 * s)
            .foregroundColor(primary ? palette.onText : palette.text)
            .background(primary ? palette.text : palette.button, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func footer(_ reading: FocusModeReading, _ palette: FocusPalette, _ accent: Color, _ s: CGFloat) -> some View {
        VStack(spacing: 14 * s) {
            Text("Move the pointer for controls · Esc to leave · The display stays on while the timer runs")
                .font(.system(size: 19 * s)).foregroundColor(palette.muted)
                .opacity(state.showsHint && !state.isPicking ? 1 : 0)
            GeometryReader { bar in
                Capsule().fill(palette.button)
                    .overlay(alignment: .leading) {
                        Capsule().fill(accent).frame(width: bar.size.width * (1 - reading.remainingFraction))
                    }
            }
            .frame(height: 8 * s)
            .opacity(style.showsProgressBar ? 1 : 0)
            .accessibilityHidden(true)
            HStack {
                Text(Self.workedText(model.item.elapsedTime))
                Spacer()
                if let clock = model.item.focusTimer { Text("Cycle \(clock.currentCycle)") }
            }
            .font(.system(size: 20 * s)).monospacedDigit().foregroundColor(palette.muted)
        }
        .padding(.horizontal, 72 * s).padding(.bottom, 40 * s)
    }

    static func workedText(_ time: TimeInterval) -> String {
        let minutes = Int(time / 60)
        guard minutes > 0 else { return "Under a minute worked this session" }
        let text = minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
        return "\(text) worked this session"
    }

    @ViewBuilder private func alertEdge(_ s: CGFloat) -> some View {
        if let alertStart, animate {
            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                let t = context.date.timeIntervalSince(alertStart)
                Rectangle()
                    .strokeBorder(FocusPalette.accent(.alert, dark: dark, listAccent: nil), lineWidth: 10 * s)
                    .opacity(t < 3.6 ? 0.5 + 0.5 * cos(2 * .pi * t / 1.2) : 0)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    // MARK: Theme picker

    private func picker(_ s: CGFloat) -> some View {
        let sheet = FocusPalette.make(.flip, dark: dark)
        return VStack(spacing: 20 * s) {
            HStack(spacing: 20 * s) {
                Text("Theme").font(.system(size: 24 * s, weight: .semibold))
                HStack(spacing: 0) {
                    ForEach(FocusModeAppearance.allCases) { option in
                        let chosen = option == state.theme.appearance
                        Button { state.theme.appearance = option } label: {
                            Text(option.title).font(.system(size: 18 * s, weight: chosen ? .semibold : .regular))
                                .padding(.horizontal, 20 * s).padding(.vertical, 8 * s)
                                .background(chosen ? sheet.sheet : .clear, in: RoundedRectangle(cornerRadius: 9 * s, style: .continuous))
                                .shadow(color: .black.opacity(chosen ? 0.2 : 0), radius: 2 * s, y: 1 * s)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
                .padding(4 * s)
                .background(sheet.button, in: RoundedRectangle(cornerRadius: 12 * s, style: .continuous))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Appearance")
                Spacer()
                Button { state.isPicking = false } label: {
                    Text("Done").font(.system(size: 18 * s, weight: .semibold))
                        .padding(.horizontal, 26 * s).padding(.vertical, 10 * s)
                        .foregroundColor(sheet.onText).background(sheet.sheetText, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            HStack(alignment: .top, spacing: 16 * s) {
                ForEach(FocusModeStyle.allCases) { option in
                    let selected = option == style
                    Button { state.theme.style = option } label: {
                        VStack(spacing: 10 * s) {
                            FocusStylePreview(style: option, dark: dark)
                                .frame(height: 104 * s)
                                .clipShape(RoundedRectangle(cornerRadius: 14 * s, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                                    .strokeBorder(Color.gray.opacity(0.3), lineWidth: 1))
                                .padding(4 * s)
                                .overlay(RoundedRectangle(cornerRadius: 18 * s, style: .continuous)
                                    .strokeBorder(Color(hex: "#0a84ff"), lineWidth: 3 * s).opacity(selected ? 1 : 0))
                            VStack(spacing: 2 * s) {
                                Text(option.title).font(.system(size: 17 * s, weight: selected ? .semibold : .regular))
                                Text(option.note).font(.system(size: 13 * s)).foregroundColor(sheet.sheetMuted)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(option.title), \(option.note)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .padding(.horizontal, 28 * s).padding(.vertical, 24 * s)
        .frame(width: 1260 * s)
        .foregroundColor(sheet.sheetText)
        .background(sheet.sheet, in: RoundedRectangle(cornerRadius: 24 * s, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 30 * s, y: 10 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 44 * s)
        .onContinuousHover { _ in state.noteActivity() }
    }
}
