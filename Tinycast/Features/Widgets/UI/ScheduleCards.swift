import SwiftUI

struct WidgetColumns<Element: Identifiable, Content: View>: View {
    @Environment(\.metrics) private var metrics
    let items: ArraySlice<Element>
    let rows: Int
    @ViewBuilder let content: (Element) -> Content

    var body: some View {
        HStack(spacing: metrics.spacing.md) {
            let starts = stride(from: items.startIndex, to: items.endIndex, by: rows)
            ForEach(Array(starts), id: \.self) { start in
                if start > items.startIndex { Divider() }
                VStack(spacing: metrics.spacing.xxs) {
                    ForEach(items[start...].prefix(rows)) { item in
                        content(item)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.plain)
    }
}

struct ClockCard: View {
    @Environment(\.metrics) private var metrics
    @Environment(WidgetCoordinator.self) private var widgets
    let active: Bool

    private struct City: Identifiable {
        let zone: TimeZone
        var id: String { zone.identifier }
    }

    var body: some View {
        if active {
            TimelineView(.everyMinute) { context in clocks(at: context.date) }
        } else {
            clocks(at: Date())
        }
    }

    private func clocks(at now: Date) -> some View {
        let cities = widgets.visible(widgets.layout.zones, for: .worldClocks)
            .compactMap { TimeZone(identifier: $0).map(City.init) }
        return WidgetColumns(items: cities[...], rows: 3) { city in
            let time = CalcTimeZone.clockString(now, zone: city.zone, calendar: .current)
            let name = CalcTimeZone.label(for: city.zone)
            let offset = CalcTimeZone.dayOffsetNote(
                .init(date: now, zone: .current), target: city.zone, calendar: .current)
            Button {
                widgets.copyTime(city.zone)
            } label: {
                HStack(spacing: metrics.spacing.xs) {
                    Text(name).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if offset?.isEmpty == false {
                        Text(now, format: Date.FormatStyle(timeZone: city.zone).weekday(.abbreviated))
                            .font(metrics.typography.compactKeyCap).foregroundStyle(.secondary)
                    }
                    Text(time).monospacedDigit().fontWeight(.medium).fixedSize()
                }
                .font(metrics.typography.rowTrailing)
                .contentShape(Rectangle())
            }
            .help([name, time, offset].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        }
    }
}

struct RecentNotesCard: View {
    @Environment(\.metrics) private var metrics
    @Environment(WidgetCoordinator.self) private var widgets
    let span: Int

    var body: some View {
        let items = widgets.notes
        let folder = widgets.notesFolder
        if widgets.notesLoading {
            WidgetPlaceholder(kind: .notes, detail: String(localized: "Loading…"))
        } else if widgets.notesFailed {
            WidgetPlaceholder(kind: .notes, detail: String(localized: "Retry"))
        } else if items.isEmpty || widgets.layout.hideTitles {
            WidgetPlaceholder(
                kind: .notes,
                detail: items.isEmpty ? String(localized: "No notes") : items.count.formatted())
        } else {
            WidgetColumns(items: widgets.visible(items, for: .notes), rows: 2) { note in
                Button {
                    widgets.showNote(note.id, in: folder)
                } label: {
                    row(note.displayTitle, date: note.modifiedAt)
                }
            }
        }
    }

    private func row(_ title: String, date: Date) -> some View {
        HStack(spacing: metrics.spacing.sm) {
            SymbolImage(name: LauncherWidget.notes.symbol, size: metrics.scaled(13))
                .foregroundStyle(Color.orange)
                .accessibilityLabel(LauncherWidget.notes.title)
            Text(title)
            Spacer(minLength: 0)
            if [4, 8].contains(span) {
                Text(date, style: .relative)
                    .font(metrics.typography.keyCap).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help(title)
    }
}
