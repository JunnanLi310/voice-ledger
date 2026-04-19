import SwiftUI
import LedgerKit

/// 年视图迷你日历:二值化(有色=该天花过钱 / 无色=没花)。点 header 回月视图。
struct MiniCalendarGrid: View {
    let year: Int
    let month: Int
    let dailyTotals: [Date: DailyTotal]
    let onTapMonth: () -> Void
    let isFutureMonth: Bool

    var body: some View {
        VStack(spacing: 4) {
            Button(action: onTapMonth) {
                Text("\(month) 月")
                    .font(.system(size: 11, weight: .regular, design: .serif))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .buttonStyle(.plain)
            .disabled(isFutureMonth)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 7), spacing: 1) {
                ForEach(cells, id: \.id) { cell in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(cell.spent ? Color.ledgerDown.opacity(0.75) : Color.white.opacity(0.06))
                        .aspectRatio(1, contentMode: .fit)
                }
            }
        }
        .opacity(isFutureMonth ? 0.35 : 1.0)
    }

    private struct Cell: Identifiable { let id: Int; let spent: Bool }

    private var cells: [Cell] {
        var c = DateComponents()
        c.year = year; c.month = month; c.day = 1
        c.timeZone = TimeZone.current
        guard let first = Calendar.current.date(from: c) else { return [] }
        let days = Calendar.current.range(of: .day, in: .month, for: first)?.count ?? 30

        return (0..<days).map { i in
            let d = Calendar.current.date(byAdding: .day, value: i, to: first)!
            let sod = Calendar.current.startOfDay(for: d)
            let t = dailyTotals[sod]
            let spent = (t?.expense ?? 0) > 0 || (t?.income ?? 0) > 0
            return Cell(id: i, spent: spent)
        }
    }
}
