import AppKit
import SwiftUI
import Observation
import SinMinionsCore

extension Pomodoro.Phase {
    var title: String {
        switch self {
        case .work: return tr("Работа")
        case .shortBreak: return tr("Короткий перерыв")
        case .longBreak: return tr("Длинный перерыв")
        }
    }
}

@MainActor @Observable
final class PomodoroSession {
    private(set) var state: Pomodoro
    private(set) var now = Date()
    let prefs: Prefs
    var cardVisible = false
    var sound: Bool { didSet { prefs.pomodoroSound = sound } }
    @ObservationIgnored var onFinish: (Pomodoro.Phase) -> Void = { _ in }
    @ObservationIgnored var onWorkStart: () -> Void = {}
    @ObservationIgnored var onDisplayChange: () -> Void = {}
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var player: NSSound?
    @ObservationIgnored private var journal: NSWindow?
    @ObservationIgnored private var sleeping = false
    /// Когда Mac ушёл в сон: это время не должно идти в интервал.
    @ObservationIgnored private var sleptAt: Date?
    static let stateKey = "pomodoro.state.v1"
    private let defaults: UserDefaults?

    init(prefs: Prefs) {
        self.prefs = prefs
        // CI показывает пример сессии в журнале, не загружая и не изменяя пользовательскую историю.
        let demo = ProcessInfo.processInfo.environment["SINMINIONS_DEMO"] != nil
        let defaults = demo ? nil : UserDefaults.standard
        self.defaults = defaults
        state = defaults?.data(forKey: Self.stateKey)
            .flatMap { try? JSONDecoder().decode(Pomodoro.self, from: $0) } ?? Pomodoro()
        sound = prefs.pomodoroSound
    }

    func activate() {
        // Дедлайн в прошлом при запуске значит, что интервал истёк, пока приложение
        // не работало. Засчитывать его как отработанный нельзя — бросаем без записи.
        if let deadline = state.deadline, deadline <= Date() {
            state.abandon()
            save()
        } else {
            tick(silent: true)
        }
        schedule()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
    }
    @objc private func willSleep() {
        sleeping = true
        sleptAt = Date()
    }
    @objc private func woke() {
        if let sleptAt {
            let slept = Date().timeIntervalSince(sleptAt)
            state.postpone(by: slept)
            if let deadline = state.deadline, deadline <= Date() {
                // Сон съел остаток интервала: это не работа, перерыв не начисляем.
                state.abandon()
                save()
                schedule()
            } else {
                tick(silent: true)
            }
        } else {
            tick(silent: true)
        }
        sleptAt = nil
        sleeping = false
    }

    var clock: String {
        let seconds = Int(ceil(state.remaining(at: now)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
    var actionTitle: String {
        if state.deadline != nil { return tr("Пауза") }
        if state.start != nil { return tr("Продолжить") }
        return state.phase == .work ? tr("Начать 25 минут") : tr("Начать перерыв") + " · " + clock
    }
    private func save() {
        if let defaults, let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: Self.stateKey)
        }
        onDisplayChange()
    }
    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard state.deadline != nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    @discardableResult private func tick(silent: Bool = false) -> Bool {
        now = Date()
        if let phase = state.expire(at: now) {
            save()
            schedule()
            onFinish(phase)
            if sound && !silent && !sleeping { play(finished: phase) }
            return true
        }
        onDisplayChange()
        return false
    }
    func toggle() {
        guard !tick() else { return }
        let beginWork = state.start == nil && state.phase == .work
        state.toggle(at: now)
        save()
        schedule()
        if beginWork { onWorkStart() }
    }
    func finishEarly() {
        guard !tick() else { return }
        state.stop(at: now)
        save()
        schedule()
    }
    func saveGoal(_ value: String) {
        state.goal = value.trimmingCharacters(in: .whitespacesAndNewlines)
        save()
    }
    func mark(_ id: UUID) { state.toggleAchievement(id); save() }

    func showJournal(focusGoal: Bool = false) {
        let panel = journal ?? makeJournalPanel()
        if journal == nil { journal = panel }
        if panel.contentView == nil || !(panel.contentView is NSHostingView<PomodoroJournal>) || focusGoal {
            panel.contentView = NSHostingView(rootView: PomodoroJournal(session: self, focusGoal: focusGoal))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    /// Панель журнала в одном стиле с терминалом и монитором: без системной рамки,
    /// тёмная, плавающая, на всех пространствах. Клик мимо окна её закрывает.
    private func makeJournalPanel() -> NSPanel {
        let panel = PomodoroJournalPanel(
            contentRect: CGRect(x: 0, y: 0, width: 470, height: 430),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.onDismiss = { [weak self] in self?.closeJournal() }
        panel.center()
        return panel
    }

    func closeJournal() {
        // Закрытие приходит и от крестика, и от потери фокуса: второй раз ничего не делаем.
        guard let journal, journal.isVisible else { return }
        journal.close()
    }

    /// Очистить журнал и счётчик циклов; спрашиваем, потому что отменить нельзя.
    func clearJournal() {
        let alert = NSAlert()
        alert.messageText = tr("Очистить журнал Pomodoro?")
        alert.informativeText = tr("Записи и счётчик интервалов будут удалены. Это нельзя отменить.")
        alert.addButton(withTitle: tr("Отмена"))
        alert.addButton(withTitle: tr("Очистить"))
        if alert.runModal() == .alertSecondButtonReturn {
            state.clearJournal()
            save()
        }
    }

    var accent: Color {
        switch prefs.character {
        case .f: return Color(nsColor: CompanionView.Palette.green)
        case .ab: return Color(red: 0.96, green: 0.82, blue: 0.53)
        case .v: return Color(nsColor: CompanionView.Palette.vikchaText)
        }
    }
    var background: Color {
        switch prefs.character {
        case .f: return Color(nsColor: CompanionView.Palette.panel)
        case .ab: return Color(red: 0.13, green: 0.06, blue: 0.06)
        case .v: return Color(nsColor: CompanionView.Palette.vikchaPanel)
        }
    }

    func play(finished phase: Pomodoro.Phase) {
        let notes: [Double]
        let overtone: Double
        switch prefs.character {
        case .f: notes = [660, 440]; overtone = 3
        case .ab: notes = phase == .work ? [330] : [330, 392]; overtone = 2.72
        case .v: notes = phase == .work ? [1046, 880, 784] : [659, 880]; overtone = 4
        }
        let sequence = prefs.character == .f && phase != .work ? Array(notes.reversed()) : notes
        let rate = 22050
        let noteLength = rate / 4
        var wav = Data()
        func tag(_ s: String) { wav.append(contentsOf: s.utf8) }
        func number<T: FixedWidthInteger>(_ n: T) {
            var v = n.littleEndian
            withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) }
        }
        let size = UInt32(sequence.count * noteLength * 2)
        tag("RIFF"); number(size + 36); tag("WAVE"); tag("fmt "); number(UInt32(16))
        number(UInt16(1)); number(UInt16(1)); number(UInt32(rate)); number(UInt32(rate * 2))
        number(UInt16(2)); number(UInt16(16)); tag("data"); number(size)
        for frequency in sequence {
            for i in 0..<noteLength {
                let t = Double(i) / Double(rate), angle = 2 * Double.pi * frequency * t
                let envelope = min(1, t * 120) * exp(-t * 14) * min(1, Double(noteLength-i)/90)
                number(Int16(6500 * envelope * (sin(angle) + 0.28 * sin(angle * overtone))))
            }
        }
        player?.stop()
        player = NSSound(data: wav)
        player?.play()
    }
}

struct PomodoroControls: View {
    @Bindable var session: PomodoroSession
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(session.state.phase.title + " · " + session.clock).monospacedDigit()
            HStack {
                Button(session.actionTitle) { session.toggle() }
                if session.state.start != nil {
                    Button(tr("Завершить")) { session.finishEarly() }
                }
                Button(tr("Журнал")) { session.showJournal() }
            }
            HStack {
                Toggle(tr("Звук таймера"), isOn: $session.sound)
                Button(tr("Прослушать")) { session.play(finished: session.state.phase) }
            }
        }.controlSize(.small)
    }
}

struct PomodoroBadge: View {
    let session: PomodoroSession
    var body: some View {
        if session.state.start != nil {
            VStack(spacing: 1) {
                HStack(spacing: 2) {
                    if session.state.deadline == nil { Text("Ⅱ") }
                    if session.state.phase != .work { Text("☕") }
                    if session.prefs.character == .f, session.prefs.scale >= 1.5 { Text("MOTH-OS") }
                    Text(session.clock)
                }
                if session.prefs.character == .v {
                    let dots = session.state.phase == .longBreak ? 4 : session.state.completedWork % 4
                    Text(String(repeating: "●", count: dots) + String(repeating: "○", count: 4 - dots))
                } else {
                    let progress = session.state.remaining(at: session.now) / Double(session.state.phase.seconds)
                    let bar = session.prefs.character == .ab
                        ? Color(red: 0.78, green: 0.23, blue: 0.28)
                        : session.accent
                    ZStack(alignment: .leading) {
                        Capsule().fill(bar.opacity(0.25))
                        Capsule().fill(bar).frame(width: 48 * progress)
                    }
                    .frame(width: 48, height: 2)
                    .accessibilityHidden(true)
                }
            }
            .accessibilityHidden(true)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .foregroundStyle(session.prefs.character == .v ? session.background : session.accent)
                .background(session.prefs.character == .v ? session.accent : session.background)
                .border(session.accent)
                .overlay(alignment: .topTrailing) {
                    if session.prefs.character == .v {
                        Path { path in
                            path.move(to: .zero)
                            path.addLine(to: CGPoint(x: 4, y: 4))
                            path.addLine(to: CGPoint(x: 4, y: 0))
                            path.closeSubpath()
                        }.fill(session.background).frame(width: 4, height: 4)
                    }
                }
        }
    }
}

/// Панель журнала без рамки: закрывается по Esc, крестику и клику мимо окна.
final class PomodoroJournalPanel: NSPanel, NSWindowDelegate {
    var onDismiss: () -> Void = {}

    override var canBecomeKey: Bool { true }

    func windowDidResignKey(_ notification: Notification) {
        onDismiss()
    }

    override func cancelOperation(_ sender: Any?) {
        onDismiss()
    }
}

private struct PomodoroJournal: View {
    let session: PomodoroSession
    var focusGoal: Bool
    @State private var draft = ""
    @FocusState private var editing: Bool

    /// Заголовок в стиле терминала: без системных кнопок, закрытие — «×».
    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(tr("ЖУРНАЛ POMODORO"))
                    .font(.system(size: 11, design: .monospaced))
                    .tracking(1)
                Spacer()
                Text("×")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .contentShape(Rectangle())
                    .onTapGesture { session.closeJournal() }
                    .help(tr("Закрыть"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(Text(tr("Закрыть")))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            Rectangle().fill(session.accent.opacity(0.4)).frame(height: 1)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            VStack(alignment: .leading, spacing: 12) {
            Text(session.state.phase.title + " · " + session.clock).font(.title3.monospacedDigit())
            HStack {
                Button(session.actionTitle) { session.toggle() }
                if session.state.start != nil { Button(tr("Завершить")) { session.finishEarly() } }
            }
            HStack {
                TextField(tr("Цель на этот интервал"), text: $draft)
                    .focused($editing).onSubmit { session.saveGoal(draft) }
                Button(tr("Сохранить")) { session.saveGoal(draft) }
            }
            HStack(spacing: 12) {
                Toggle(tr("Звук таймера"), isOn: Binding(get: { session.sound }, set: { session.sound = $0 }))
                Button(tr("Очистить журнал")) { session.clearJournal() }
                    .disabled(session.state.entries.isEmpty)
                Spacer()
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    let days = Dictionary(grouping: session.state.entries) { Calendar.current.startOfDay(for: $0.start) }
                    ForEach(days.keys.sorted(by: >), id: \.self) { day in
                        Text(day, style: .date).font(.headline)
                        ForEach(Array((days[day] ?? []).reversed())) { entry in
                            HStack(alignment: .top) {
                                Text(entry.start, style: .time)
                                    .accessibilityLabel(tr("Время начала"))
                                Text(String(format: "%d:%02d", entry.seconds / 60, entry.seconds % 60))
                                    .monospacedDigit()
                                    .accessibilityLabel(tr("Длительность без пауз"))
                                VStack(alignment: .leading) {
                                    Text(entry.phase.title)
                                    if !entry.goal.isEmpty { Text(entry.goal) }
                                    Text(entry.completed ? tr("Завершён") : tr("Завершён досрочно")).font(.caption)
                                    if entry.completed && !entry.goal.isEmpty {
                                        Toggle(tr("Цель достигнута"), isOn: Binding(get: { entry.achieved }, set: { _ in session.mark(entry.id) }))
                                    }
                                }
                            }
                        }
                    }
                    if days.isEmpty { Text(tr("Здесь появятся завершённые интервалы.")) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(session.background).foregroundStyle(session.accent).tint(session.accent)
        .overlay { Rectangle().strokeBorder(session.accent.opacity(0.6), lineWidth: 1).allowsHitTesting(false) }
        .clipShape(Rectangle())
            .preferredColorScheme(.dark)
            .onKeyPress(.escape) { session.closeJournal(); return .handled }
            .onAppear { draft = session.state.goal; editing = focusGoal }
            .onChange(of: session.state.goal) { _, value in draft = value }
    }
}

final class TimerBadgeHost: NSHostingView<PomodoroBadge> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
