// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import Observation

/// Identifies which chrono a speedrun window drives: one per game (keyed by the
/// game's stable UUID) plus the generic "General" timer from the Tools tile.
/// Codable+Hashable so it can ride through `WindowGroup(for:)`.
struct SpeedrunLaunch: Codable, Hashable {
    let key: String
    let name: String

    static let general = SpeedrunLaunch(key: "global", name: String(localized: "General"))
    static func forGame(_ app: WindowsApp) -> SpeedrunLaunch {
        SpeedrunLaunch(key: app.id.uuidString, name: app.name)
    }
}

/// Hands out one `SpeedrunTimer` per key and keeps it alive for the app session,
/// so closing/reopening a chrono window never loses a running run.
@MainActor
final class SpeedrunTimerStore {
    static let shared = SpeedrunTimerStore()
    private var timers: [String: SpeedrunTimer] = [:]

    func timer(for launch: SpeedrunLaunch) -> SpeedrunTimer {
        if let t = timers[launch.key] { return t }
        let t = SpeedrunTimer(key: launch.key, name: launch.name)
        timers[launch.key] = t
        return t
    }
}

/// Speedrun timer state, LiveSplit-style: a run is a sequence of splits, compared
/// live against the persisted personal best (PB) and best-ever segments ("golds").
/// One instance per game (see SpeedrunTimerStore) — records are stored per key, so
/// each game keeps its own PB/golds/attempts.
///
/// Time is computed from wall-clock anchors (`accumulated` + the current segment's
/// start Date), never from accumulating timer ticks — so the display can refresh
/// at any rate without drift.
@MainActor
@Observable
final class SpeedrunTimer {
    /// Record-store key (game UUID, or "global" for the generic chrono).
    let key: String
    /// Display name (game name, or "General").
    let name: String

    // MARK: Run state (transient)

    private(set) var isRunning = false
    private(set) var isFinished = false
    /// Time banked by previous run segments (before the last pause).
    private var accumulated: TimeInterval = 0
    /// Wall-clock start of the current segment; nil while paused.
    private var segmentStart: Date?
    /// Cumulative times captured by "Split", oldest first. On finish, the final
    /// time is appended as the last split.
    private(set) var splits: [TimeInterval] = []
    /// True when the run that just finished beat the PB (drives the gold readout).
    private(set) var lastRunWasPB = false

    // MARK: Records (persisted)

    private(set) var attempts: Int = 0
    /// Cumulative split times of the best complete run.
    private(set) var pbSplits: [TimeInterval] = []
    /// Best duration ever achieved for each segment index, across all runs.
    private(set) var bestSegments: [TimeInterval] = []
    /// User-defined split names, set up before a run. When non-empty the run has a
    /// fixed number of splits (one per name) and the final split ends the run.
    private(set) var segmentNames: [String] = []

    /// True when the user pre-defined named splits for this game.
    var hasPlannedSegments: Bool { !segmentNames.isEmpty }

    var elapsed: TimeInterval {
        accumulated + (segmentStart.map { Date().timeIntervalSince($0) } ?? 0)
    }
    var hasStarted: Bool { isRunning || accumulated > 0 || isFinished }
    var isPaused: Bool { hasStarted && !isRunning && !isFinished }
    /// Sum of best segments — the theoretical perfect run from recorded golds.
    var sumOfBest: TimeInterval? {
        bestSegments.isEmpty ? nil : bestSegments.reduce(0, +)
    }

    init(key: String, name: String) {
        self.key = key
        self.name = name
        load()
    }

    // MARK: Actions

    /// Space, LiveSplit-style: starts a fresh run, then splits on each press;
    /// resumes when paused; after a finished run, arms and starts the next one.
    func primaryAction() {
        if isFinished {
            resetRun()
            start()
        } else if isRunning {
            split()
        } else if isPaused {
            segmentStart = Date()
            isRunning = true
        } else {
            start()
        }
    }

    private func start() {
        attempts += 1
        save()
        segmentStart = Date()
        isRunning = true
    }

    func pause() {
        guard isRunning, let startDate = segmentStart else { return }
        accumulated += Date().timeIntervalSince(startDate)
        segmentStart = nil
        isRunning = false
    }

    func split() {
        guard isRunning else { return }
        splits.append(elapsed)
    }

    /// End the run: the final time becomes the last split, golds are merged in,
    /// and the run replaces the PB if it's faster. Records are persisted.
    func finish() {
        guard isRunning else { return }
        let final = elapsed
        splits.append(final)
        accumulated = final
        segmentStart = nil
        isRunning = false
        isFinished = true

        var previous: TimeInterval = 0
        for (i, t) in splits.enumerated() {
            let seg = t - previous
            previous = t
            if i < bestSegments.count {
                bestSegments[i] = min(bestSegments[i], seg)
            } else {
                bestSegments.append(seg)
            }
        }
        lastRunWasPB = pbSplits.last.map { final < $0 } ?? true
        if lastRunWasPB { pbSplits = splits }
        save()
    }

    /// Clear the current run only — records (PB, golds, attempts) are kept.
    func resetRun() {
        accumulated = 0
        segmentStart = nil
        isRunning = false
        isFinished = false
        splits = []
        lastRunWasPB = false
    }

    /// Wipe PB, golds and the attempt counter (asked from the ⋯ menu).
    func clearRecords() {
        pbSplits = []
        bestSegments = []
        attempts = 0
        lastRunWasPB = false
        save()
    }

    // MARK: Persistence (PB / golds / attempts survive app restarts, per game)
    //
    // One JSON file holding every chrono's records, keyed by game UUID (plus
    // "global" for the generic chrono). The pre-per-game format was a single
    // flat record — it migrates into the "global" slot on first read.

    private struct PersistedRecords: Codable {
        var attempts: Int
        var pbSplits: [TimeInterval]
        var bestSegments: [TimeInterval]
    }

    private static var storeURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Unported/speedrun.json")
    }

    private static func loadAll() -> [String: PersistedRecords] {
        guard let data = try? Data(contentsOf: storeURL) else { return [:] }
        if let all = try? JSONDecoder().decode([String: PersistedRecords].self, from: data) {
            return all
        }
        // Legacy single-chrono file → migrate it as the "global" records.
        if let flat = try? JSONDecoder().decode(PersistedRecords.self, from: data) {
            return ["global": flat]
        }
        return [:]
    }

    private static func saveAll(_ all: [String: PersistedRecords]) {
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(all) {
            try? data.write(to: storeURL, options: .atomic)
        }
    }

    private func load() {
        guard let rec = Self.loadAll()[key] else { return }
        attempts = rec.attempts
        pbSplits = rec.pbSplits
        bestSegments = rec.bestSegments
    }

    private func save() {
        var all = Self.loadAll()
        all[key] = PersistedRecords(attempts: attempts, pbSplits: pbSplits, bestSegments: bestSegments)
        Self.saveAll(all)
    }

    // MARK: Formatting

    /// "1:23:45.67" past the hour, "23:45.67" under it.
    static func format(_ t: TimeInterval) -> String {
        let cs = max(0, Int((t * 100).rounded()))
        let h = cs / 360_000, m = (cs / 6_000) % 60, s = (cs / 100) % 60, c = cs % 100
        return h > 0 ? String(format: "%d:%02d:%02d.%02d", h, m, s, c)
                     : String(format: "%02d:%02d.%02d", m, s, c)
    }

    /// Signed compact delta vs PB: "−1.4" / "+12.8" (seconds under a minute).
    static func formatDelta(_ d: TimeInterval) -> String {
        let sign = d < 0 ? "−" : "+"
        let a = abs(d)
        if a < 60 { return String(format: "%@%.1f", sign, a) }
        let m = Int(a) / 60, s = Int(a) % 60
        return String(format: "%@%d:%02d", sign, m, s)
    }
}

/// Floating **Liquid-Glass speedrun bubble**. Compact by default — a pure glass capsule
/// with the precise (centisecond) timer + minimal controls — so it stays out of the way
/// during a run. Tap the chevron to expand it into the full review: splits compared to
/// the PB (green/red deltas, gold segments), sum of best and the attempt counter. Lives
/// in a borderless, always-on-top window (see the "speedrun" Window scene) so only the
/// glass shows over the game. Shortcuts (focused): Space start/split · P pause · Return
/// finish · R reset.
struct SpeedrunTimerView: View {
    let launch: SpeedrunLaunch
    /// Store-cached per-game timer: stable identity across re-renders and window
    /// close/reopen, resolved here (body is MainActor; View.init is not).
    private var timer: SpeedrunTimer { SpeedrunTimerStore.shared.timer(for: launch) }

    /// Collapsed = the compact bubble (run mode). Expanded = review (splits + records).
    @State private var expanded = false

    // Status accents stay vivid on any glass backdrop; everything else is adaptive
    // so the bubble reads correctly in light or dark.
    private let rowBG = Color.primary.opacity(0.06)
    private var txt: Color { Theme.textPrimary }
    private var txtDim: Color { Theme.textSecondary }
    private let green = Color(red: 0.20, green: 0.72, blue: 0.34)
    private let red = Color(red: 0.95, green: 0.27, blue: 0.27)
    private let gold = Color(red: 0.92, green: 0.68, blue: 0.12)

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            VStack(spacing: 8) {
                compactBubble
                if expanded { detail }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(width: 208)
            // `.interactive()` gives the real Liquid-Glass material (light/specular that
            // reacts), and the soft shadow makes it read as a floating element rather than
            // flat transparent glass.
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 28))
            .shadow(color: .black.opacity(0.28), radius: 16, x: 0, y: 9)
            // The window has no title bar, so the bubble itself is the drag handle. Use
            // `contentShape` + `simultaneousGesture` so the WHOLE capsule is grabbable —
            // even when collapsed, where the interactive glass would otherwise swallow the
            // drag — while buttons still take their taps.
            .contentShape(.rect(cornerRadius: 28))
            .simultaneousGesture(WindowDragGesture())
        }
        .padding(11)
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: expanded)
        .navigationTitle("Timer · \(launch.name)")
    }

    // MARK: Compact bubble (always visible — the run-mode glass capsule)

    private var compactBubble: some View {
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(statusDot).frame(width: 6, height: 6)
                Text(launch.name)
                    .font(.system(size: 10, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(txtDim)
                Spacer(minLength: 4)
                Button { expanded.toggle() } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(txtDim)
                        .padding(4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? "Collapse" : "Show splits and records")
            }

            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !timer.isRunning)) { _ in
                Text(SpeedrunTimer.format(timer.elapsed))
                    .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(timerColor)
                    .contentTransition(.numericText())
                    .frame(maxWidth: .infinity)
            }

            currentLine
            controlsRow
        }
    }

    /// One-line live status under the timer: which split, and the delta vs PB.
    @ViewBuilder private var currentLine: some View {
        if let i = timer.splits.indices.last, i < timer.pbSplits.count {
            let d = timer.splits[i] - timer.pbSplits[i]
            Text("Split \(timer.splits.count) · \(SpeedrunTimer.formatDelta(d))")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(d < 0 ? green : red)
        } else if timer.isRunning {
            Text("Split \(timer.splits.count + 1)")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(txtDim)
        } else if timer.isFinished {
            Text(timer.lastRunWasPB ? "New record!" : "Run finished")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(timer.lastRunWasPB ? gold : txtDim)
        } else {
            Text("Space to start")
                .font(.system(size: 11)).foregroundStyle(txtDim)
        }
    }

    private var controlsRow: some View {
        HStack(spacing: 6) {
            Button(action: timer.primaryAction) {
                Label(primaryLabel, systemImage: primarySymbol).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(timer.isRunning ? green : Theme.accent)
            .keyboardShortcut(.space, modifiers: [])

            Button(action: timer.pause) { Image(systemName: "pause.fill") }
                .buttonStyle(.glass).disabled(!timer.isRunning)
                .keyboardShortcut("p", modifiers: []).help("Pause (P)")
            Button(action: timer.finish) { Image(systemName: "flag.pattern.checkered") }
                .buttonStyle(.glass).disabled(!timer.isRunning)
                .keyboardShortcut(.return, modifiers: []).help("Finish: saves PB and golds (Return)")
            Button(action: timer.resetRun) { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.glass).disabled(!timer.hasStarted)
                .keyboardShortcut("r", modifiers: []).help("New run: keeps records (R)")
        }
        .controlSize(.small)
    }

    // MARK: Detail (expanded — review a posteriori: splits, PB, golds)

    private var detail: some View {
        VStack(spacing: 8) {
            Divider().overlay(Color.primary.opacity(0.10))
            HStack {
                Text(timer.pbSplits.last.map { "PB \(SpeedrunTimer.format($0))" } ?? String(localized: "No record"))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(txt)
                Spacer()
                Text("Attempts: \(timer.attempts)")
                    .font(.system(size: 10).monospacedDigit()).foregroundStyle(txtDim)
                Menu {
                    Button("Clear Records (PB, Golds, Attempts)", role: .destructive) {
                        timer.clearRecords()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").foregroundStyle(txtDim)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            splitsList
            footer
        }
    }

    // MARK: Splits — completed rows with delta vs PB, then upcoming PB targets.

    private struct Row: Identifiable {
        let id: Int
        let time: TimeInterval        // cumulative (run time, or PB target if upcoming)
        let delta: TimeInterval?      // vs PB, completed splits only
        let isCompleted: Bool
        let isGold: Bool              // segment beat the recorded best segment
    }

    /// All rows derive from ONE snapshot of the live arrays — the ForEach closure
    /// must never index back into mutable @Observable state (a Reset between the
    /// diff and a row re-evaluation would trap on a stale index).
    private var rows: [Row] {
        let splits = timer.splits
        let pb = timer.pbSplits
        let golds = timer.bestSegments
        var out: [Row] = []
        var previous: TimeInterval = 0
        for (i, t) in splits.enumerated() {
            let seg = t - previous
            previous = t
            out.append(Row(id: i,
                           time: t,
                           delta: i < pb.count ? t - pb[i] : nil,
                           isCompleted: true,
                           isGold: i < golds.count && seg < golds[i]))
        }
        // Upcoming PB targets (greyed), so the finish line is always visible.
        if splits.count < pb.count {
            for i in splits.count..<pb.count {
                out.append(Row(id: i, time: pb[i], delta: nil, isCompleted: false, isGold: false))
            }
        }
        return out
    }

    @ViewBuilder private var splitsList: some View {
        let rows = self.rows
        if rows.isEmpty {
            Text("Space to start, then Space at each split.")
                .font(.system(size: 11))
                .foregroundStyle(txtDim)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 14)
                .padding(.horizontal, 2)
        } else {
            // Auto-scroll: keep the in-progress split centered so the user never has to
            // scroll by hand to follow a run, no matter how many splits there are.
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(rows) { row in
                            splitRow(row).id(row.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
                // A ScrollView reports a near-zero ideal height, so in the content-sized
                // window it would collapse to a couple of rows. Pin a minimum so the panel
                // always shows ~6 splits at once (auto-scroll keeps the current one in view).
                .frame(minHeight: 132, maxHeight: 230)
                .onChange(of: timer.splits.count) {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(currentRowID, anchor: .center)
                    }
                }
                .onAppear { proxy.scrollTo(currentRowID, anchor: .center) }
            }
        }
    }

    /// The in-progress segment's row index (= number of completed splits), clamped to
    /// the last row. This is what we keep centered, and what we highlight.
    private var currentRowID: Int { min(timer.splits.count, max(0, rows.count - 1)) }

    @ViewBuilder private func splitRow(_ row: Row) -> some View {
        let isCurrent = timer.isRunning && row.id == timer.splits.count
        HStack(spacing: 8) {
            Text("\(row.id + 1)")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(isCurrent ? txt : txtDim)
                .frame(width: 18, alignment: .trailing)
            if let delta = row.delta {
                Text(SpeedrunTimer.formatDelta(delta))
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(row.isGold ? gold : (delta < 0 ? green : red))
            }
            Spacer()
            Text(SpeedrunTimer.format(row.time))
                .font(.system(size: 13, weight: row.isCompleted ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(row.isCompleted ? txt : txtDim)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(isCurrent ? Theme.accent.opacity(0.22) : (row.isCompleted ? rowBG : .clear),
                    in: .rect(cornerRadius: 6))
        .overlay(alignment: .leading) {
            if isCurrent { Capsule().fill(Theme.accent).frame(width: 2.5).padding(.vertical, 2) }
        }
    }

    // MARK: Status — timer color + the live dot (ahead/behind/gold/paused).

    private var timerColor: Color {
        if timer.isFinished { return timer.lastRunWasPB ? gold : red }
        if timer.isPaused { return txtDim }
        guard timer.isRunning else { return txt }
        // Color from the last completed split's delta vs PB.
        if let i = timer.splits.indices.last, i < timer.pbSplits.count {
            return timer.splits[i] - timer.pbSplits[i] < 0 ? green : red
        }
        return txt
    }

    /// The small "live" dot next to the name: green/red while ahead/behind, gold on a PB
    /// finish, dim when idle or paused.
    private var statusDot: Color {
        if timer.isRunning { return timerColor == txt ? green : timerColor }
        if timer.isFinished { return timer.lastRunWasPB ? gold : red }
        return txtDim.opacity(0.5)
    }

    // MARK: Footer — previous segment delta + sum of best, LiveSplit's classics.

    private var footer: some View {
        VStack(spacing: 3) {
            HStack {
                Text("Previous segment")
                    .font(.system(size: 11)).foregroundStyle(txtDim)
                Spacer()
                if let i = timer.splits.indices.last, i < timer.pbSplits.count {
                    let delta = timer.splits[i] - timer.pbSplits[i]
                    Text(SpeedrunTimer.formatDelta(delta))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(delta < 0 ? green : red)
                } else {
                    Text("—").font(.system(size: 11)).foregroundStyle(txtDim)
                }
            }
            HStack {
                Text("Sum of best")
                    .font(.system(size: 11)).foregroundStyle(txtDim)
                Spacer()
                Text(timer.sumOfBest.map(SpeedrunTimer.format) ?? "—")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(gold)
            }
        }
        .padding(.horizontal, 2)
    }

    private var primaryLabel: String {
        if timer.isFinished { return String(localized: "New Run") }
        if timer.isRunning { return String(localized: "Split") }
        if timer.isPaused { return String(localized: "Resume") }
        return String(localized: "Start")
    }
    private var primarySymbol: String {
        if timer.isRunning { return "flag.fill" }
        return "play.fill"
    }
}
