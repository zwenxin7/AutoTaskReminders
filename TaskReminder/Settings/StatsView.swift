import SwiftUI
import CoreData

struct StatsView: View {
    @State private var habits: [HabitItem] = []
    @State private var weeklyCompletionRate: Double = 0
    @State private var totalCompletions: Int = 0
    
    var body: some View {
        VStack(spacing: Spacing.lg) {
            if habits.isEmpty {
                VStack(spacing: Spacing.lg) {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.system(size: 36))
                        .foregroundColor(.secondary)
                    Text("No Stats Yet")
                        .subtitleStyle()
                    Text("Complete your first habit to see stats here.")
                        .bodyStyle()
                        .foregroundColor(.textSecondary)
                }
                .padding(.vertical, Spacing.xxl)
            } else {
                HStack(spacing: Spacing.xl) {
                    StatCard(title: "Habits", value: "\(habits.count)")
                    StatCard(title: "Total Done", value: "\(totalCompletions)")
                }
                
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Text("This Week").captionStyle()
                    ProgressView(value: weeklyCompletionRate)
                        .tint(.primaryGreen)
                    Text("\(Int(weeklyCompletionRate * 100))% completion rate")
                        .captionStyle()
                }
            }
        }
        .onAppear { loadStats() }
    }
    
    func loadStats() {
        let context = CoreDataStack.shared.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "HabitEntity")
        request.predicate = NSPredicate(format: "isArchived == NO")
        guard let results = try? context.fetch(request) else { return }
        habits = results.compactMap { entityToItem($0) }
        totalCompletions = habits.reduce(0) { $0 + $1.totalCompletions }
        let completedThisWeek = habits.reduce(0.0) { $0 + (isCompletedThisWeek($1) ? 1.0 : 0.0) }
        weeklyCompletionRate = habits.isEmpty ? 0 : completedThisWeek / Double(habits.count)
    }
    
    func isCompletedThisWeek(_ habit: HabitItem) -> Bool {
        let calendar = Calendar.current
        return habit.completions.contains { calendar.isDate($0, equalTo: Date(), toGranularity: .weekOfYear) }
    }
    
    func entityToItem(_ entity: NSManagedObject) -> HabitItem? {
        guard let id = entity.value(forKey: "id") as? UUID,
              let name = entity.value(forKey: "name") as? String,
              let catRaw = entity.value(forKey: "categoryRaw") as? String,
              let category = HabitCategory(rawValue: catRaw) else { return nil }
        var freq: HabitFrequency = .daily
        if let d = entity.value(forKey: "frequencyData") as? Data,
           let f = try? JSONDecoder().decode(HabitFrequency.self, from: d) { freq = f }
        return HabitItem(
            id: id, name: name, category: category, frequency: freq,
            preferredTimeStartMinutes: entity.value(forKey: "preferredTimeStartMinutes") as? Int ?? 1200,
            preferredTimeEndMinutes: entity.value(forKey: "preferredTimeEndMinutes") as? Int ?? 1260,
            currentStreak: entity.value(forKey: "currentStreak") as? Int ?? 0,
            longestStreak: entity.value(forKey: "longestStreak") as? Int ?? 0,
            totalCompletions: entity.value(forKey: "totalCompletions") as? Int ?? 0,
            lastCompletedDate: entity.value(forKey: "lastCompletedDate") as? Date,
            completions: (try? JSONDecoder().decode([Date].self, from: (entity.value(forKey: "completions") as? Data) ?? Data())) ?? [],
            isArchived: entity.value(forKey: "isArchived") as? Bool ?? false,
            createdAt: entity.value(forKey: "createdAt") as? Date ?? Date()
        )
    }
}

struct StatCard: View {
    let title: String
    let value: String
    
    var body: some View {
        VStack(spacing: 4) {
            Text(value).font(.system(size: 32, weight: .bold))
            Text(title).captionStyle()
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(Color.cardBackground)
        .cornerRadius(CornerRadius.card)
    }
}
