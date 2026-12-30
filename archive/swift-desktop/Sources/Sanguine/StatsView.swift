import SwiftUI
import SanguineCore

/// Estimated reading time on this Mac: today, the last seven days with time by book for the chosen day, and each
/// book's total. Private: stored in `stats.json` and never sent.
struct StatsView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    @State private var confirmClear = false
    /// The day bar with keyboard focus, for the square ring the sidebar also uses.
    @FocusState private var focusedDay: String?

    var body: some View {
        let _ = app.books
        if let meter = app.meter {
            content(meter.store.stats, meter: meter)
        } else {
            Text("Statistics need the library folder.").font(Fonts.ui(14)).foregroundStyle(pal.muted).padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func content(_ s: ReadingStats, meter: ReadingMeter) -> some View {
        let week = s.lastDays(7)
        let today = week.last?.day ?? Day.today()
        let day = app.statsDay.flatMap { c in week.contains { $0.day == c } ? c : nil } ?? today
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                status(s, meter: meter).padding(.top, 18)
                if !meter.store.readOnly { history(s, week: week, today: today, day: day) }


                SectionHead(title: "How time is counted") { EmptyView() }
                Text(rule(meter)).font(Fonts.ui(13)).foregroundStyle(pal.ink).fixedSize(horizontal: false, vertical: true).padding(.top, 12)

                SectionHead(title: "On this Mac") { EmptyView() }
                HStack(spacing: 24) {
                    let counting = Binding(get: { s.counting }, set: { meter.setCounting($0); app.objectWillChange.send() })
                    Segments(options: [(true, "Counting"), (false, "Paused")], value: counting)
                        .frame(width: 240)
                        // One control with a value for VoiceOver, instead of two buttons with no state.
                        .accessibilityRepresentation {
                            Picker("Reading time", selection: counting) {
                                Text("Counting").tag(true)
                                Text("Paused").tag(false)
                            }
                            .pickerStyle(.radioGroup)
                        }
                    LinkButton(title: "Clear statistics…") { confirmClear = true }.disabled(s.isEmpty).opacity(s.isEmpty ? 0.4 : 1)
                    Spacer()
                }
                .disabled(meter.store.readOnly).opacity(meter.store.readOnly ? 0.4 : 1)
                .padding(.top, 14)
                Text("Clearing removes reading time only. Books, places, highlights and the journal stay.")
                    .font(Fonts.ui(12)).foregroundStyle(pal.muted).padding(.top, 8)
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 32).padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog("Clear all reading statistics on this Mac?", isPresented: $confirmClear) {
            Button("Clear statistics", role: .destructive) { meter.clear(); app.objectWillChange.send() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone. Your books, reading places, highlights and journal do not change.")
        }
    }

    /// Today, the week with the chosen day's books, and each book's total. Hidden when the file cannot be read,
    /// because zeros would misstate what is stored.
    @ViewBuilder private func history(_ s: ReadingStats, week: [(day: String, seconds: Double)], today: String, day: String) -> some View {
        HStack(spacing: 0) {
            figure("Today", s.seconds(day: today))
            Rectangle().fill(pal.ink).frame(width: 1)
            figure("Last 7 days", week.reduce(0) { $0 + $1.seconds })
            Rectangle().fill(pal.ink).frame(width: 1)
            figure("All time", s.total)
        }
        .frame(height: 96)
        .overlay(Rectangle().stroke(pal.ink, lineWidth: pal.rule))
        .padding(.top, 18)

        SectionHead(title: "Last 7 days") { Text("Choose a day").font(Fonts.mono(11)).foregroundStyle(pal.muted) }
        bars(week, chosen: day)
        dayDetail(day, s)

        SectionHead(title: "By book") { Text("All time").font(Fonts.mono(11)).foregroundStyle(pal.muted) }
        let books = s.books
        if books.isEmpty {
            Text(s.counting ? "No reading time yet. Open a book and turn a page." : "No reading time is stored, and counting is paused.")
                .font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 14)
        }
        ForEach(books, id: \.digest) { b in bookRow(b, max: books.map(\.seconds).max() ?? 1) }
    }

    /// What the reader needs to know first: a file problem, a failed save, or that counting is paused and how to resume.
    @ViewBuilder private func status(_ s: ReadingStats, meter: ReadingMeter) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let p = meter.store.problem { Text(p).font(Fonts.ui(13, bold: true)).foregroundStyle(pal.accent) }
            if let e = meter.store.lastError { Text(e).font(Fonts.ui(13, bold: true)).foregroundStyle(pal.accent) }
            if meter.store.readOnly {
                EmptyView()
            } else if s.counting {
                Text("Estimated time with a page on screen. Private to this Mac.").font(Fonts.ui(14)).foregroundStyle(pal.muted)
            } else {
                HStack(spacing: 14) {
                    Text(meter.store.pauseUnsaved ? "Paused until Sanguine quits. The pause is not saved." : "Paused. Reading time is not counted.")
                        .font(Fonts.ui(14)).foregroundStyle(pal.muted)
                    LinkButton(title: "Resume counting") { meter.setCounting(true); app.objectWillChange.send() }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func rule(_ meter: ReadingMeter) -> String {
        let limit = Int(ReadingClock.defaultIdleLimit)
        return """
        Time counts while a book page is on screen in the front window and the Mac is awake and unlocked. \
        Each turn, scroll, click or selection on the page renews it. A pause longer than \(limit / 60) minutes \
        between them counts nothing, so slow pages may be missed and short distractions may count. \
        Notes, Appearance, sheets, other apps, sleep and the lock screen stop the clock. Jumps from Contents, \
        Search, Highlights or a link restart it, so the time spent choosing before a jump does not count. \
        Looking through a sidebar without jumping counts like reading, up to the \(limit / 60)-minute limit. Rereading adds time. \
        Reading time never changes your reading place, and Sanguine does not estimate pages from it.
        """
    }

    private func figure(_ label: String, _ seconds: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(Fonts.mono(11, bold: true)).tracking(1).textCase(.uppercase).foregroundStyle(pal.muted)
            Text(ReadingStats.format(seconds)).font(Fonts.serif(26, bold: true)).tracking(-0.8).foregroundStyle(pal.accent)
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        // One element per figure, so VoiceOver reads "Today, 1 min" rather than all labels, then all values.
        .accessibilityRepresentation { Text("\(label), \(ReadingStats.format(seconds))") }
    }

    private func bars(_ week: [(day: String, seconds: Double)], chosen: String) -> some View {
        let top = max(week.map(\.seconds).max() ?? 0, 60)
        return HStack(alignment: .bottom, spacing: 10) {
            ForEach(week, id: \.day) { d in
                let on = d.day == chosen
                Button { app.statsDay = d.day } label: {
                    VStack(spacing: 6) {
                        Text(d.seconds > 0 ? short(d.seconds) : "–").font(Fonts.mono(11)).foregroundStyle(on ? pal.accent : pal.muted)
                        ZStack(alignment: .bottom) {
                            Rectangle().fill(pal.soft8)
                            // A theme without an accent uses ink for it, so there other days with reading are muted to keep the chosen day apart.
                            Rectangle().fill(on ? pal.accent : pal.theme.accent == nil ? pal.muted : pal.ink).frame(height: d.seconds > 0 ? max(3, 120 * d.seconds / top) : 0)
                        }
                        .frame(height: 120)
                        Text(weekday(d.day)).font(Fonts.mono(11, bold: on)).textCase(.uppercase)
                        Text(dayNumber(d.day)).font(Fonts.mono(11, bold: on))
                    }
                    .padding(.vertical, 8).padding(.horizontal, 4)
                    .overlay(alignment: .bottom) { Rectangle().fill(on ? pal.accent : .clear).frame(height: pal.rule) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focusedDay, equals: d.day)
                .focusEffectDisabled()
                // The sidebar's square ring. It sits on the paper around the bar, never on the filled bar.
                .overlay { if focusedDay == d.day { Rectangle().strokeBorder(pal.accent, lineWidth: 3) } }
            }
        }
        .padding(.top, 14)
        // A radio group, so VoiceOver says which day is chosen.
        .accessibilityRepresentation {
            Picker("Day", selection: Binding(get: { chosen }, set: { app.statsDay = $0 })) {
                ForEach(week, id: \.day) { d in
                    Text("\(weekdayLong(d.day)) \(Day.display(d.day)), \(ReadingStats.format(d.seconds))").tag(d.day)
                }
            }
            .pickerStyle(.radioGroup)
        }
    }

    @ViewBuilder private func dayDetail(_ day: String, _ s: ReadingStats) -> some View {
        let list = (s.days[day] ?? [:]).filter { $0.value > 0 }.sorted { $0.value > $1.value }
        HStack(alignment: .lastTextBaseline) {
            Text("\(weekdayLong(day)) \(Day.display(day))").font(Fonts.serif(18, bold: true))
            Spacer()
            Text(ReadingStats.format(s.seconds(day: day))).font(Fonts.mono(12, bold: true))
        }
        .padding(.top, 16)
        if list.isEmpty {
            Text("No reading on this day.").font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 6)
        }
        ForEach(list, id: \.key) { d, sec in
            HStack {
                Text(title(d)).font(Fonts.ui(14)).lineLimit(1)
                Spacer()
                Text(ReadingStats.format(sec)).font(Fonts.mono(12))
            }
            .frame(minHeight: 32)
            .overlay(alignment: .bottom) { Rectangle().fill(pal.press).frame(height: 1) }
        }
    }

    private func bookRow(_ b: ReadingStats.BookTotal, max top: Double) -> some View {
        let rec = app.books.first { $0.digest == b.digest }
        let by = rec.map { app.author($0) } ?? ""
        let meta = [by.isEmpty ? nil : by, b.days == 1 ? "1 day" : "\(b.days) days", "last \(Day.display(b.last))"].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title(b.digest)).font(Fonts.serif(17, bold: true)).lineLimit(2)
                Spacer()
                Text(ReadingStats.format(b.seconds)).font(Fonts.mono(13, bold: true))
            }
            Text(meta).font(Fonts.mono(11)).foregroundStyle(pal.muted).lineLimit(1)
            GeometryReader { g in Rectangle().fill(pal.accent).frame(width: max(2, g.size.width * b.seconds / max(top, 1))) }.frame(height: 3)
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(pal.press).frame(height: 1) }
    }

    private func title(_ digest: String) -> String { app.books.first { $0.digest == digest }?.title ?? "Removed book" }

    private func short(_ seconds: Double) -> String {
        let m = Int(ReadingStats.safe(seconds) / 60)
        return m < 1 ? "<1m" : m < 60 ? "\(m)m" : "\(m / 60)h\(String(format: "%02d", m % 60))"
    }

    private func date(_ day: String) -> Date? { Day.date(day) }
    private func weekday(_ day: String) -> String { date(day).map { Calendar.current.shortWeekdaySymbols[Calendar.current.component(.weekday, from: $0) - 1] } ?? "" }
    private func weekdayLong(_ day: String) -> String { date(day).map { Calendar.current.weekdaySymbols[Calendar.current.component(.weekday, from: $0) - 1] } ?? "" }
    private func dayNumber(_ day: String) -> String { String(day.suffix(2)).replacingOccurrences(of: "^0", with: "", options: .regularExpression) }
}
