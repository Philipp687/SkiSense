import SwiftUI

struct SkiHistoryView: View {
    @EnvironmentObject private var store: SkiStore
    @Environment(\.calendar) private var calendar

    @State private var term = ""
    @State private var day: Date?
    @State private var month = Date.now
    @State private var opened: RunSummary?
    @State private var showRun = false
    @State private var compareRuns = false

    private var sorted: [RunSummary] { store.history.sorted { $0.date > $1.date } }

    private var filtered: [RunSummary] {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        return sorted.filter { run in
            if let day, !calendar.isDate(run.date, inSameDayAs: day) { return false }
            guard !query.isEmpty else { return true }
            return run.id.localizedStandardContains(query)
                || run.date.formatted(date: .complete, time: .shortened).localizedStandardContains(query)
                || run.date.formatted(date: .numeric, time: .shortened).localizedStandardContains(query)
                || (run.demo ? "Demo simulated synthetic" : "Measured sensor").localizedStandardContains(query)
        }
    }

    var body: some View {
        SkiPage {
            if sorted.isEmpty {
                SkiEmpty(title: "No saved sessions",
                         detail: "Completed recordings will appear here.",
                         icon: "calendar.badge.clock")
            } else {
                SkiCalendarCard(month: $month, selectedDay: $day, sessionDates: sorted.map(\.date))

                SkiCard {
                    SkiHeading(title: day?.formatted(date: .abbreviated, time: .omitted) ?? "All sessions",
                               description: "\(filtered.count.formatted()) \(filtered.count == 1 ? "session" : "sessions")")
                    if store.recording {
                        Text("Finish recording to open a saved session.")
                            .font(.footnote).foregroundStyle(SkiTheme.muted)
                    }
                    if filtered.isEmpty {
                        Text("No sessions match these filters.")
                            .font(.subheadline).foregroundStyle(SkiTheme.muted)
                        Button { term = ""; day = nil } label: { Label("Clear filters", systemImage: "xmark.circle") }
                            .buttonStyle(SkiActionStyle(kind: .secondary))
                    }
                    ForEach(filtered) { run in
                        Button {
                            guard !store.recording else { return }
                            opened = run
                            store.load(run)
                            showRun = true
                        } label: {
                            HStack {
                                RunRow(run: run)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.caption.weight(.bold))
                                    .foregroundStyle(SkiTheme.muted).accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, minHeight: 55, alignment: .leading)
                            .padding(10)
                            .background(SkiTheme.inset, in: RoundedRectangle(cornerRadius: 13))
                        }
                        .buttonStyle(.plain)
                        .disabled(store.recording)
                    }
                }
            }
        }
        .navigationTitle("History")
        .searchable(text: $term, prompt: "Date, source, or session ID")
        .toolbar {
            if sorted.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { compareRuns = true } label: {
                        Label("Compare sessions", systemImage: "rectangle.split.2x1")
                    }
                }
            }
        }
        .sheet(isPresented: $compareRuns) {
            NavigationStack { SkiComparisonView(runs: sorted) }
        }
        .navigationDestination(isPresented: $showRun) {
            if let opened {
                SkiRunDetailView(run: opened)
            }
        }
    }
}

private struct SkiCalendarCard: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var month: Date
    @Binding var selectedDay: Date?
    let sessionDates: [Date]

    private var datesAndOffset: (days: [Date], offset: Int) {
        guard let interval = calendar.dateInterval(of: .month, for: month),
              let days = calendar.range(of: .day, in: .month, for: month) else { return ([], 0) }
        let weekday = calendar.component(.weekday, from: interval.start)
        let offset = (weekday - calendar.firstWeekday + 7) % 7
        return (days.compactMap { calendar.date(byAdding: .day, value: $0 - days.lowerBound, to: interval.start) }, offset)
    }

    private var counts: [Date: Int] {
        Dictionary(grouping: sessionDates, by: { calendar.startOfDay(for: $0) }).mapValues(\.count)
    }

    var body: some View {
        SkiCard {
            SkiHeading(title: "Session calendar")
            HStack(alignment: .center) {
                monthButton(-1)
                Spacer(minLength: 2)
                Text(month.formatted(.dateTime.month(.wide).year()))
                    .font(.subheadline.weight(.bold))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 2)
                monthButton(1)
            }

            if typeSize.isAccessibilitySize {
                DatePicker("Filter by date", selection: Binding(
                    get: { selectedDay ?? month },
                    set: { selectedDay = $0; month = $0 }
                ), displayedComponents: .date)
                .datePickerStyle(.compact)
                if selectedDay == nil {
                    Button("Filter by displayed date") { selectedDay = calendar.startOfDay(for: month) }
                        .buttonStyle(SkiActionStyle(kind: .secondary))
                }
            } else {
                calendarGrid
            }

            if let selectedDay {
                Button {
                    self.selectedDay = nil
                } label: { Label("Show all dates", systemImage: "xmark.circle") }
                    .buttonStyle(SkiActionStyle(kind: .secondary))
                    .accessibilityHint("Clears the filter for \(selectedDay.formatted(date: .abbreviated, time: .omitted))")
            }
        }
    }

    private var calendarGrid: some View {
        let dates = datesAndOffset
        let counts = counts
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 2), count: 7), spacing: 2) {
            ForEach(0..<7, id: \.self) { column in
                Text(symbols[(calendar.firstWeekday - 1 + column) % 7])
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SkiTheme.muted)
                    .accessibilityHidden(true)
            }

            ForEach(0..<dates.offset, id: \.self) { _ in
                Color.clear.frame(height: 44).accessibilityHidden(true)
            }

            ForEach(dates.days, id: \.self) { date in
                let count = counts[calendar.startOfDay(for: date), default: 0]
                let isSelected = selectedDay.map { calendar.isDate($0, inSameDayAs: date) } ?? false
                Button {
                    selectedDay = isSelected ? nil : date
                } label: {
                    VStack(spacing: 2) {
                        Text(calendar.component(.day, from: date).formatted())
                            .font(.subheadline.weight(count > 0 ? .bold : .regular))
                        Circle().fill(count > 0 ? SkiTheme.accent : .clear).frame(width: 4, height: 4)
                    }
                    .foregroundStyle(count > 0 || isSelected ? SkiTheme.accent : SkiTheme.ink)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(isSelected ? SkiTheme.inset : .clear, in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 10).strokeBorder(SkiTheme.accent, lineWidth: 2)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
                .accessibilityValue("\(count) \(count == 1 ? "session" : "sessions")")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private func monthButton(_ delta: Int) -> some View {
        Button {
            guard let start = calendar.dateInterval(of: .month, for: month)?.start,
                  let target = calendar.date(byAdding: .month, value: delta, to: start) else { return }
            month = target
        } label: {
            Image(systemName: delta < 0 ? "chevron.backward" : "chevron.forward")
                .font(.subheadline.weight(.bold))
                .frame(width: 44, height: 44)
                .background(SkiTheme.inset, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(delta < 0 ? "Previous month" : "Next month")
    }
}

private struct SkiComparisonView: View {
    @Environment(\.dismiss) private var dismiss
    let runs: [RunSummary]
    @State private var firstID = ""
    @State private var secondID = ""

    var body: some View {
        SkiPage {
            SkiCard {
                SkiHeading(title: "Compare saved sessions", description: "Choose two sessions to compare their summaries.")
                Picker("Session A", selection: $firstID) {
                    ForEach(runs) { run in Text(option(run)).tag(run.id).disabled(run.id == secondID) }
                }
                Picker("Session B", selection: $secondID) {
                    ForEach(runs) { run in Text(option(run)).tag(run.id).disabled(run.id == firstID) }
                }
            }

            if let first = runs.first(where: { $0.id == firstID }),
               let second = runs.first(where: { $0.id == secondID }), first.id != second.id {
                if first.demo != second.demo {
                    SkiTag(label: "Mixed sources", icon: "info.circle", tint: SkiTheme.warning)
                }
                compare("Recorded duration", SkiTheme.duration(first.duration), SkiTheme.duration(second.duration))
                compare("Estimated turns", first.count.formatted(), second.count.formatted())
                compare("Estimated peak boot roll", peak(first), peak(second))
                compare("Recorded gap events", first.gaps.formatted(), second.gaps.formatted())
            } else {
                SkiEmpty(title: "Choose two different sessions",
                         detail: "The comparison appears when both sessions are selected.", icon: "rectangle.split.2x1")
            }
        }
        .navigationTitle("Compare")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .onAppear {
            if firstID.isEmpty { firstID = runs.first?.id ?? "" }
            if secondID.isEmpty { secondID = runs.dropFirst().first?.id ?? "" }
        }
    }

    private func option(_ run: RunSummary) -> String {
        "\(run.date.formatted(date: .abbreviated, time: .shortened)) · \(run.demo ? "Simulated" : "Sensor")"
    }

    private func peak(_ run: RunSummary) -> String {
        run.peak == 0 ? "—" : SkiTheme.quantity(run.peak, unit: "°")
    }

    private func compare(_ label: String, _ first: String, _ second: String) -> some View {
        SkiCard {
            SkiHeading(title: label)
            SkiMetricGrid {
                SkiMetric(title: "Session A", value: first, tint: SkiTheme.accent)
                SkiMetric(title: "Session B", value: second, tint: SkiTheme.right)
            }
        }
    }
}
