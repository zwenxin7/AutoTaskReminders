#if os(iOS)
import EventKit
import SwiftUI
import UserNotifications

@main
struct TaskReminderPhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var delegate
    @StateObject private var store = PhoneStore()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            PhoneWorkspace(store: store)
                .tint(.blue)
                .task {
                    delegate.attach(store)
                    await store.becomeActive()
                    PhoneAlarmRoute.deliver(to: store)
                    delegate.deliverIfReady()
                }
                .task {
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(30)) } catch { break }
                        if phase == .active { store.requestCloudSync() }
                    }
                }
                .onChange(of: phase) { _, next in
                    if next == .active { Task { await store.becomeActive(); delegate.deliverIfReady(); PhoneAlarmRoute.deliver(to: store) } }
                }
                .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
                    Task { await store.refreshReminders(); delegate.deliverIfReady() }
                }
                .onReceive(NotificationCenter.default.publisher(for: PhoneAlarmRoute.notification)) { _ in PhoneAlarmRoute.deliver(to: store) }
                .onOpenURL(perform: store.openActivityURL)
        }
    }
}

@MainActor
final class PhoneAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private weak var store: PhoneStore?
    private var pending: (id: String, date: Date)?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func attach(_ store: PhoneStore) {
        self.store = store
        deliverIfReady()
    }

    func deliverIfReady() {
        guard let store, store.remindersAccess, !store.tasks.isEmpty, let pending else { return }
        self.pending = nil
        store.openPlan(pending.id, delivery: pending.date)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        if let id = info["block"] as? String, let timestamp = info["time"] as? Double, store?.session == nil {
            store?.openPlan(id, delivery: Date(timeIntervalSinceReferenceDate: timestamp))
            if store?.route?.id == id { return [] }
        }
        return [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if let id = info["block"] as? String, let timestamp = info["time"] as? Double {
            pending = (id, Date(timeIntervalSinceReferenceDate: timestamp))
            deliverIfReady()
        } else if let value = info["focus"] as? String, UUID(uuidString: value) == store?.session?.id {
            store?.showFocus = true
        }
    }
}

struct PhoneWorkspace: View {
    @ObservedObject var store: PhoneStore
    @AppStorage("didReviewPhonePermissions.v1") private var didReviewPermissions = false
    @State private var showPermissionSetup = false

    private enum Tab { case plan, tasks, rankings }
    @State private var selectedTab = Tab.plan
    @State private var taskToSchedule: String?

    private var shouldOfferSetup: Bool {
        !didReviewPermissions && store.needsPermissionSetup && store.session == nil &&
            store.route == nil && !store.showFocus && store.errorMessage == nil
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            PhoneDayView(store: store, openPermissionSetup: openPermissionSetup, taskToSchedule: $taskToSchedule)
                .safeAreaInset(edge: .bottom, spacing: 0) { mini }
                .tabItem { Label("Plan", systemImage: "calendar") }
                .tag(Tab.plan)
            PhoneTasksView(store: store, openPermissionSetup: openPermissionSetup) { id in
                taskToSchedule = id
                selectedTab = .plan
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { mini }
            .tabItem { Label("Tasks", systemImage: "checklist") }
            .tag(Tab.tasks)
            PhoneRankingsView()
                .safeAreaInset(edge: .bottom, spacing: 0) { mini }
                .tabItem { Label("Rankings", systemImage: "trophy") }
                .tag(Tab.rankings)
        }
        .onChange(of: shouldOfferSetup, initial: true) { _, offer in
            if offer { openPermissionSetup() }
        }
        .sheet(isPresented: $showPermissionSetup) {
            NavigationStack {
                PhonePermissionGuide(store: store)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showPermissionSetup = false }
                        }
                    }
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { store.showFocus || store.route != nil },
            set: { if !$0 { store.showFocus = false; store.route = nil } }
        )) {
            PhoneFocusView(store: store)
        }
        .alert("TaskReminder", isPresented: Binding(get: { store.errorMessage != nil },
                                                     set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK", role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    private func openPermissionSetup() {
        didReviewPermissions = true
        showPermissionSetup = true
    }

    @ViewBuilder private var mini: some View {
        if let focus = store.session {
            Button { store.showFocus = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "timer").foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(focus.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(focus.status(at: context.date)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 6)
                    PhoneCountdown(session: focus).font(.title3.weight(.semibold))
                    Image(systemName: "chevron.up").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(.regularMaterial)
            .overlay(alignment: .top) { Divider() }
            .accessibilityHint("Returns to the active focus session")
        }
    }
}

extension PhoneFocusSession {
    func status(at now: Date) -> String {
        if remaining(at: now) <= 0 { return "Time’s up" }
        return isPaused ? "Paused" : "Focusing"
    }
}

struct PhoneCountdown: View {
    let session: PhoneFocusSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(Duration.seconds(Int(session.remaining(at: context.date).rounded(.up)))
                .formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2))))
                .monospacedDigit()
        }
    }
}

struct PhoneFocusView: View {
    @ObservedObject var store: PhoneStore
    @State private var confirmingComplete = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let session = store.session, store.showFocus {
                        sessionBody(session)
                    } else if let route = store.route,
                              let block = store.plans.first(where: { $0.id == route.id }), let task = store.task(for: block) {
                        reminderBody(block, task: task)
                    } else {
                        ContentUnavailableView("Plan unavailable", systemImage: "calendar.badge.exclamationmark")
                    }
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(.thinMaterial)
            .navigationTitle("TaskReminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) {
                Button("Back") { store.showFocus = false; store.route = nil }
            } }
        }
    }

    private func sessionBody(_ session: PhoneFocusSession) -> some View {
        Group {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(session.status(at: context.date)).font(.subheadline).foregroundStyle(.blue)
            }
            Text(session.title).font(.largeTitle.weight(.semibold))
            PhoneCountdown(session: session).font(.system(size: 52, weight: .semibold))
            if let block = store.plans.first(where: { $0.id == session.blockID }), let task = store.task(for: block) {
                info(block, task: task)
            }
            LabeledContent("Progress", value: Int(store.progressDraft * 100).formatted() + "%")
            Slider(value: Binding(get: { store.progressDraft }, set: { value in
                store.perform { try store.updateProgressDraft(value) }
            }), in: 0...1, step: 0.05)
            Button("Save progress and end") { store.perform { try store.finish(progress: store.progressDraft) } }
                .buttonStyle(.borderedProminent)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Button(session.isPaused ? "Resume" : "Pause") { store.perform { try store.togglePause() } }
                    .buttonStyle(.bordered)
                    .disabled(session.remaining(at: context.date) <= 0)
            }
        }
    }

    private func reminderBody(_ block: LocalPhonePlan, task: PhoneTask) -> some View {
        Group {
            Text("Planned focus").font(.subheadline).foregroundStyle(.blue)
            Text(task.title).font(.largeTitle.weight(.semibold))
            info(block, task: task)
            LabeledContent("Progress", value: Int(store.details(for: task).progress * 100).formatted() + "%")
            if let step = store.details(for: task).steps.first(where: { !$0.done }) {
                LabeledContent("Next step", value: step.title)
            }
            Button("Start \(block.time.minutes) min focus") { store.perform { try store.start(block.id) } }
                .buttonStyle(.borderedProminent)
            Button("Remind in 10 minutes") { store.perform { try store.snooze(block.id) } }
                .buttonStyle(.bordered)
            Button("Complete task") { confirmingComplete = true }
                .confirmationDialog("Complete the whole task?", isPresented: $confirmingComplete) {
                    Button("Complete task") {
                        Task {
                            do { try await store.completeTask(task, done: true); store.route = nil }
                            catch { store.errorMessage = error.localizedDescription }
                        }
                    }
                }
        }
    }

    private func info(_ block: LocalPhonePlan, task: PhoneTask) -> some View {
        VStack(spacing: 9) {
            Divider()
            LabeledContent("Planned") {
                Text(block.time.start, format: .dateTime.hour().minute()) + Text("–") +
                Text(block.time.end, format: .dateTime.hour().minute())
            }
            if let due = task.due, let date = Calendar.current.date(from: due) {
                LabeledContent("Due", value: date.formatted(date: .abbreviated, time: due.hour == nil ? .omitted : .shortened))
            }
            Divider()
        }
        .font(.subheadline)
    }
}
#endif
