import AppKit
import SwiftUI
import XCTest
@testable import TaskReminder

final class FocusModeTests: XCTestCase {
    private func item(elapsed: TimeInterval = 120, paused: Bool = false, timer: FocusTimerState? = nil,
                      scheduled: Int? = nil) -> MiniProgressItem {
        MiniProgressItem(id: "focus-task", title: "Draft the Q1 budget", progress: 0.4, elapsedTime: elapsed,
                         isPaused: paused, estimatedMinutes: 30, notes: "",
                         sessions: [ProgressSession(startTime: Date(), endTime: nil, startProgress: 0.4, endProgress: nil, note: "")],
                         type: .task, focusTimer: timer, scheduledWorkMinutes: scheduled)
    }

    private func pomodoro(minutes: Int = 45, after seconds: TimeInterval) -> FocusTimerState {
        let start = Date(timeIntervalSince1970: 1_000)
        var clock = FocusTimerState(settings: FocusTimerSettings(mode: .pomodoro, workMinutes: minutes, breakMinutes: 5), at: start)
        clock.advance(to: start.addingTimeInterval(seconds), paused: false)
        return clock
    }

    // MARK: Theme

    func testThemeDefaultsToDarkFlipAndIsSavedOnceForEveryTask() throws {
        let suite = "FocusModeTheme.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(FocusModeTheme.load(defaults), FocusModeTheme(appearance: .dark, style: .flip))

        let state = FocusModeState(defaults: defaults)
        state.theme.style = .tide
        state.theme.appearance = .matchMac
        XCTAssertEqual(FocusModeTheme.load(defaults), FocusModeTheme(appearance: .matchMac, style: .tide))
        XCTAssertEqual(FocusModeState(defaults: defaults).theme.style, .tide, "A new focus mode keeps the chosen theme")
    }

    func testAppearanceFollowsTheMacOnlyWhenAsked() {
        XCTAssertTrue(FocusModeAppearance.dark.isDark(macIsDark: false))
        XCTAssertFalse(FocusModeAppearance.light.isDark(macIsDark: true))
        XCTAssertTrue(FocusModeAppearance.matchMac.isDark(macIsDark: true))
        XCTAssertFalse(FocusModeAppearance.matchMac.isDark(macIsDark: false))
        XCTAssertEqual(FocusModeStyle.allCases.count, 7)
        XCTAssertEqual(FocusModeStyle.allCases.filter(\.showsProgressBar), [.flip, .words])
    }

    // MARK: Reading the session

    func testPomodoroReadingCountsDownTheCurrentPhase() {
        let reading = FocusModeReading(item: item(timer: pomodoro(after: 15 * 60)))
        XCTAssertEqual(reading.kind, .work)
        XCTAssertTrue(reading.isCountdown)
        XCTAssertEqual(reading.shownTime, 30 * 60, accuracy: 0.5)
        XCTAssertEqual(reading.remainingFraction, 2.0 / 3, accuracy: 0.001)
        XCTAssertEqual(reading.clockText, "30:00")
        XCTAssertTrue(reading.isRunning)
    }

    func testPausedAndFinishedPhasesReadAsTheirOwnStates() {
        XCTAssertEqual(FocusModeReading(item: item(paused: true, timer: pomodoro(after: 60))).kind, .paused)
        XCTAssertFalse(FocusModeReading(item: item(paused: true, timer: pomodoro(after: 60))).isRunning)

        let done = FocusModeReading(item: item(timer: pomodoro(minutes: 1, after: 90)))
        XCTAssertEqual(done.kind, .alert)
        XCTAssertEqual(done.phase, .workComplete)
        XCTAssertEqual(done.remainingFraction, 0)
        XCTAssertEqual(done.clockText, "00:00")

        var rest = pomodoro(minutes: 1, after: 90)
        rest.startBreak(at: Date(timeIntervalSince1970: 2_000))
        XCTAssertEqual(FocusModeReading(item: item(timer: rest)).kind, .rest)
    }

    func testSimpleTimerCountsUpAgainstThePlannedLength() {
        let planned = FocusModeReading(item: item(elapsed: 15 * 60, scheduled: 45))
        XCTAssertFalse(planned.isCountdown)
        XCTAssertEqual(planned.shownTime, 15 * 60)
        XCTAssertEqual(planned.remainingFraction, 2.0 / 3, accuracy: 0.001)

        let estimated = FocusModeReading(item: item(elapsed: 15 * 60))
        XCTAssertEqual(estimated.remainingFraction, 0.5, accuracy: 0.001, "Without a plan, the task's estimate is the length")
        XCTAssertEqual(FocusModeReading(item: item(elapsed: 50 * 60)).remainingFraction, 0)
    }

    func testMinuteDotsSpendOneDotPerMinute() {
        let dots = FocusMinuteDot.dots(phaseDuration: 45 * 60, elapsed: 2.25 * 60)
        XCTAssertEqual(dots.count, 45)
        XCTAssertEqual(dots[0], .spent)
        XCTAssertEqual(dots[1], .spent)
        XCTAssertEqual(dots[2], .current(remaining: 0.75))
        XCTAssertEqual(dots[3], .left)
        XCTAssertEqual(FocusMinuteDot.dots(phaseDuration: 5 * 60, elapsed: 5 * 60), Array(repeating: .spent, count: 5))
    }

    func testWordsSayTheTimeLeft() {
        func sentence(_ reading: FocusModeReading) -> String {
            let parts = FocusModeWords.sentence(for: reading)
            return parts.lead + parts.accent + parts.trail
        }
        XCTAssertEqual(sentence(FocusModeReading(item: item(timer: pomodoro(after: 20)))), "Forty-five minutes left")
        XCTAssertEqual(sentence(FocusModeReading(item: item(timer: pomodoro(after: 22 * 60 + 30)))), "Twenty-three minutes left")
        XCTAssertEqual(sentence(FocusModeReading(item: item(timer: pomodoro(minutes: 1, after: 30)))), "Under a minute left")
        XCTAssertEqual(sentence(FocusModeReading(item: item(timer: pomodoro(minutes: 1, after: 90)))), "Time for a break")
        XCTAssertEqual(sentence(FocusModeReading(item: item(elapsed: 12 * 60))), "Twelve minutes in")
        XCTAssertEqual(sentence(FocusModeReading(item: item(elapsed: 20))), "Just started")
        XCTAssertEqual(FocusModeWords.minutes(61), "an hour and one minute")
        XCTAssertEqual(FocusModeWords.minutes(150), "two hours and thirty minutes")
        XCTAssertEqual(FocusModeWords.number(40), "forty")
        XCTAssertEqual(FocusModeView.workedText(30), "Under a minute worked this session")
        XCTAssertEqual(FocusModeView.workedText(75 * 60), "1h 15m worked this session")
    }

    // MARK: The window

    @MainActor
    func testFocusModeFollowsTheSessionAndOnlyKeepsTheDisplayAwakeWhileRunning() throws {
        _ = NSApplication.shared
        let suite = "FocusModeWindow.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = FocusModeState(defaults: defaults)
        state.hidePointer = {}
        let focus = FocusModeController(state: state)
        focus.touchesSystem = false
        let model = MiniProgressViewModel(item: item(timer: pomodoro(after: 60)))
        var pauses = 0
        focus.open(id: "focus-task", model: model, actions: FocusModeActions(
            pauseResume: { pauses += 1; return true }, timerAction: { _ in true }, openDetails: {}
        ), on: NSScreen.main)
        defer { focus.close() }

        XCTAssertTrue(focus.isOpen)
        XCTAssertEqual(focus.sessionID, "focus-task")
        XCTAssertTrue(focus.keepsDisplayAwake, "A running timer keeps the display on")
        model.item.isPaused = true
        XCTAssertFalse(focus.keepsDisplayAwake, "A paused timer lets the display sleep")
        model.item.isPaused = false
        XCTAssertTrue(focus.keepsDisplayAwake)

        focus.sessionEnded(id: "another-task")
        XCTAssertTrue(focus.isOpen, "Another session ending leaves focus mode open")
        focus.sessionEnded(id: "focus-task")
        XCTAssertFalse(focus.isOpen, "Focus mode never shows a closed session")
        XCTAssertFalse(focus.keepsDisplayAwake)
    }

    @MainActor
    func testKeysPauseOpenTheThemeAndLeaveInThatOrder() throws {
        _ = NSApplication.shared
        let suite = "FocusModeKeys.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = FocusModeState(defaults: defaults)
        state.hidePointer = {}
        let focus = FocusModeController(state: state)
        focus.touchesSystem = false
        var pauses = 0
        focus.open(id: "focus-task", model: MiniProgressViewModel(item: item(timer: pomodoro(after: 60))),
                   actions: FocusModeActions(pauseResume: { pauses += 1; return true }, timerAction: { _ in true }, openDetails: {}),
                   on: NSScreen.main)
        defer { focus.close() }

        func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                             context: nil, characters: characters, charactersIgnoringModifiers: characters,
                             isARepeat: false, keyCode: code)!
        }
        XCTAssertTrue(focus.handleKey(key(49, " ")))
        XCTAssertEqual(pauses, 1, "Space pauses or resumes")
        XCTAssertTrue(focus.handleKey(key(17, "t")))
        XCTAssertTrue(state.isPicking, "T opens the theme picker")
        XCTAssertTrue(focus.handleKey(key(53, "\u{1b}")))
        XCTAssertFalse(state.isPicking, "The first Esc closes the picker")
        XCTAssertTrue(focus.isOpen)
        XCTAssertFalse(focus.handleKey(key(17, "t", .command)), "Shortcuts with ⌘ are left alone")
        XCTAssertTrue(focus.handleKey(key(53, "\u{1b}")))
        XCTAssertFalse(focus.isOpen, "The next Esc leaves focus mode")
    }

    @MainActor
    func testControlsFadeWhenIdleButNotWhileChoosingATheme() throws {
        let suite = "FocusModeIdle.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = FocusModeState(defaults: defaults)
        var hidden = 0
        state.hidePointer = { hidden += 1 }
        state.becomeIdle()
        XCTAssertFalse(state.controlsVisible)
        XCTAssertEqual(hidden, 1, "The pointer hides with the controls")
        state.noteActivity()
        XCTAssertTrue(state.controlsVisible)
        state.isPicking = true
        state.becomeIdle()
        XCTAssertTrue(state.controlsVisible, "The theme picker never fades away under the pointer")
    }

    @MainActor
    func testTimerStripOpensFocusModeAndEndingTheSessionClosesIt() throws {
        _ = NSApplication.shared
        let suite = "FocusModeStrip.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let state = FocusModeState(defaults: defaults)
        state.hidePointer = {}
        let focus = FocusModeController(state: state)
        focus.touchesSystem = false
        let controller = MiniProgressController(defaults: defaults)
        controller.focusMode = focus
        defer { focus.close(); controller.closeAll(); defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(controller.show(title: "Focus", id: "strip", progress: 0.2, estimatedMinutes: 25, type: .task))
        let model = try XCTUnwrap(controller.viewModelForTesting(id: "strip"))
        model.draftNote = "Keep this"

        controller.enterFocusMode()
        XCTAssertEqual(focus.sessionID, "strip", "With no session named, the one just started is shown")
        controller.enterFocusMode(id: "strip")
        XCTAssertTrue(focus.isOpen)
        XCTAssertEqual(model.draftNote, "Keep this", "Focus mode leaves drafts alone")

        XCTAssertTrue(controller.finishSession(id: "strip", progress: 0.3))
        XCTAssertFalse(focus.isOpen, "Finishing the session also leaves focus mode")
    }

    // MARK: Drawing

    /// Renders every style in both appearances. Set FOCUS_MODE_SNAPSHOT_DIR to keep the images.
    @MainActor
    func testEveryStyleRendersInBothAppearances() throws {
        let suite = "FocusModeRender.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = ProcessInfo.processInfo.environment["FOCUS_MODE_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
        let model = MiniProgressViewModel(item: item(elapsed: 18 * 60, timer: pomodoro(after: 18 * 60 + 4)))
        for style in FocusModeStyle.allCases {
            for appearance in [FocusModeAppearance.dark, .light] {
                let state = FocusModeState(defaults: defaults)
                state.hidePointer = {}
                state.theme = FocusModeTheme(appearance: appearance, style: style)
                let view = FocusModeView(model: model, state: state,
                                         actions: FocusModeActions(pauseResume: { true }, timerAction: { _ in true }, openDetails: {}),
                                         onLeave: {})
                    .frame(width: 1710, height: 1107)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                let image = try XCTUnwrap(renderer.nsImage, "\(style) \(appearance) renders")
                XCTAssertEqual(image.size.width, 1710)
                if let folder, let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try png.write(to: folder.appendingPathComponent("\(style.rawValue)-\(appearance.rawValue).png"))
                }
            }
        }
        let picker = FocusModeState(defaults: defaults)
        picker.isPicking = true
        let pickerView = FocusModeView(model: model, state: picker,
                                       actions: FocusModeActions(pauseResume: { true }, timerAction: { _ in true }, openDetails: {}),
                                       onLeave: {}).frame(width: 1710, height: 1107)
        let renderer = ImageRenderer(content: pickerView)
        XCTAssertNotNil(renderer.nsImage)
        if let folder, let tiff = renderer.nsImage?.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try png.write(to: folder.appendingPathComponent("picker.png"))
        }
    }
}
