import SwiftUI
import Charts

struct StatsSheet: View {
    @ObservedObject var stats: Stats
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let week = stats.week(), top = stats.top()
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Today").font(.subheadline).foregroundStyle(.secondary)
                        Text(Stats.text(stats.total(Date()))).font(.largeTitle.bold())
                    }
                    Chart(week, id: \.day) { d in
                        BarMark(x: .value("Day", d.day, unit: .day), y: .value("Minutes", d.minutes), width: .fixed(22))
                            .foregroundStyle(Look.accent).cornerRadius(4)
                        if stats.limit > 0 { RuleMark(y: .value("Limit", stats.limit)).foregroundStyle(.secondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [4])) }
                    }
                    .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.abbreviated), centered: true) } }
                    .chartYAxisLabel("Minutes").frame(height: 170).padding(.vertical, 6)
                } footer: { Text("Last 7 days, \(Stats.text(week.reduce(0) { $0 + $1.minutes * 60 })) in total. Counts what you watch in this app and stays on this phone.") }
                if !top.isEmpty {
                    Section("Top channels, last 7 days") {
                        ForEach(top, id: \.channel) { c in
                            HStack { Text(c.channel).lineLimit(1); Spacer(); Text(Stats.text(c.seconds)).foregroundStyle(.secondary) }
                        }
                    }
                }
                Section {
                    Picker("Daily limit", selection: $stats.limit) {
                        Text("Off").tag(0)
                        ForEach([30, 60, 90, 120, 180, 240], id: \.self) { Text(Stats.text(Double($0) * 60)).tag($0) }
                    }
                } footer: { Text("The video pauses when you reach it. You can still choose to keep watching.") }
            }
            .navigationTitle("Watch time").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
