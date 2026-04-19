import SwiftUI
import LedgerKit

/// 月视图日历网格。每格显示日期 + 当日 -支出 / +收入。未来日期灰化。
struct CalendarMonthGrid: View {
    let month: Date
    let dailyTotals: [Date: DailyTotal]
    let expandedDay: Date?
    let onTapDay: (Date) -> Void

    private let weekdayLabels = ["一", "二", "三", "四", "五", "六", "日"]

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(weekdayLabels, id: \.self) { lbl in
                    Text(lbl)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.ledgerTextTertiary)
                        .frame(maxWidth: .infinity)
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(cells, id: \.id) { cell in
                    DayCell(
                        cell: cell,
                        isExpanded: expandedDay == cell.day,
                        isToday: Calendar.current.isDateInToday(cell.day),
                        onTap: { onTapDay(cell.day) }
                    )
                }
            }
        }
    }

    struct Cell: Identifiable {
        let id: String
        let day: Date
        let dayNum: Int
        let isCurrentMonth: Bool
        let isFuture: Bool
        let total: DailyTotal?
    }

    private var cells: [Cell] {
        var cal = Calendar.current
        cal.firstWeekday = 2
        let firstOfMonth = cal.date(from: cal.dateComponents([.year, .month], from: month))!
        let firstWeekday = cal.component(.weekday, from: firstOfMonth)
        let leading = (firstWeekday - 2 + 7) % 7
        let daysInMonth = cal.range(of: .day, in: .month, for: firstOfMonth)!.count
        let today = cal.startOfDay(for: Date())

        var out: [Cell] = []

        for i in 0..<leading {
            let d = cal.date(byAdding: .day, value: -(leading - i), to: firstOfMonth)!
            out.append(Cell(
                id: "pre-\(i)", day: d,
                dayNum: cal.component(.day, from: d),
                isCurrentMonth: false,
                isFuture: d > today,
                total: dailyTotals[cal.startOfDay(for: d)]
            ))
        }

        for i in 0..<daysInMonth {
            let d = cal.date(byAdding: .day, value: i, to: firstOfMonth)!
            let sod = cal.startOfDay(for: d)
            out.append(Cell(
                id: "cur-\(i)", day: sod,
                dayNum: cal.component(.day, from: d),
                isCurrentMonth: true,
                isFuture: sod > today,
                total: dailyTotals[sod]
            ))
        }

        let remaining = 42 - out.count
        if remaining > 0 {
            let lastDay = cal.date(byAdding: .day, value: daysInMonth - 1, to: firstOfMonth)!
            for i in 1...remaining {
                let d = cal.date(byAdding: .day, value: i, to: lastDay)!
                let sod = cal.startOfDay(for: d)
                out.append(Cell(
                    id: "post-\(i)", day: sod,
                    dayNum: cal.component(.day, from: d),
                    isCurrentMonth: false,
                    isFuture: sod > today,
                    total: dailyTotals[sod]
                ))
            }
        }

        return out
    }
}

private struct DayCell: View {
    let cell: CalendarMonthGrid.Cell
    let isExpanded: Bool
    let isToday: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 2) {
                Text("\(cell.dayNum)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(dayColor)

                if let t = cell.total, cell.isCurrentMonth {
                    if t.expense > 0 {
                        Text(formatCompact(-t.expense))
                            .font(.system(size: 8, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.ledgerDown)
                            .lineLimit(1)
                    }
                    if t.income > 0 {
                        Text(formatCompact(t.income))
                            .font(.system(size: 8, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.ledgerUp)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            .padding(4)
            .aspectRatio(1, contentMode: .fit)
            .background(cellBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isToday ? Color.ledgerUp : Color.clear, lineWidth: 1)
            )
            .opacity(cell.isCurrentMonth ? (cell.isFuture ? 0.35 : 1.0) : 0.25)
        }
        .buttonStyle(.plain)
        .disabled(cell.isFuture || !cell.isCurrentMonth)
    }

    private var dayColor: Color {
        if isToday { return Color.ledgerUp }
        return Color.white
    }

    private var cellBackground: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(isExpanded ? Color.white.opacity(0.08) : Color.white.opacity(0.04))
    }

    private func formatCompact(_ v: Double) -> String {
        let abs = Swift.abs(v)
        let sign = v >= 0 ? "+" : "−"
        if abs >= 10_000 { return "\(sign)\(Int(abs / 1_000))k" }
        if abs >= 1_000  { return "\(sign)\(String(format: "%.1f", abs / 1_000))k" }
        return "\(sign)\(Int(abs))"
    }
}
