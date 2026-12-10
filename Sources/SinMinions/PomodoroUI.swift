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
        journalEnabled = defaults?.bool(forKey: "pomodoro.journalEnabled") ?? false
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
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    @discardableResult private func tick(silent: Bool = false) -> Bool {
        now = Date()
        if let phase = state.expire(at: now) {
            save()
            // Автовключение: сразу стартуем следующий этап, но не после сна и не после простоя.
            if prefs.autoContinuePomodoro && !sleeping {
                let beginWork = state.phase == .work
                state.startNext(at: Date())
                save()
                if beginWork { onWorkStart() }
            }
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

    /// Вернуть журнал вместе с терминалом: показываем, но фокус оставляем терминалу.
    func restoreJournal() {
        guard journalEnabled else { return }
        showJournal(key: false)
    }

    func showJournal(focusGoal: Bool = false, key: Bool = true) {
        let panel = journal ?? makeJournalPanel()
        if journal == nil { journal = panel }
        if panel.contentView == nil || !(panel.contentView is NSHostingView<PomodoroJournal>) || focusGoal {
            panel.contentView = NSHostingView(rootView: PomodoroJournal(session: self, focusGoal: focusGoal))
        }
        // Восстановление вместе с терминалом показывает журнал без фокуса: если забрать
        // ключ себе, то следующий activateForTyping() терминала уронит windowDidResignKey,
        // и журнал спрячется в тот же проход цикла, так и не появившись.
        if key {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFront(nil)
        }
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
        // Двигает жест по заголовку, как в терминале; фон окна не перетаскиваем.
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = panel
        panel.onDismiss = { [weak self] in self?.journalWasDismissed() }
        panel.onGeometryChange = { [weak self] in self?.saveJournalFrame() }
        // Место и размер запоминаем между запусками, но только если окно цело на экране.
        if let saved = UserDefaults.standard.string(forKey: Self.journalFrameKey).map(NSRectFromString),
           saved.width >= 370, saved.height >= 300,
           NSScreen.screens.contains(where: { $0.visibleFrame.intersects(saved) }) {
            panel.setFrame(saved, display: false)
        } else {
            panel.center()
        }
        return panel
    }

    /// Журнал разблокирован: его можно двигать и менять размер, как окна терминала.
    var journalUnlocked = false

    /// Журнал открыт: по этому признаку контроллер понимает, что клик мимо окон его закроет.
    var journalIsOpen: Bool { journal?.isVisible ?? false }

    /// Журнал был открыт: состояние запоминается, и при следующем открытии терминала
    /// журнал вернётся вместе с ним. Сбрасывается только явным закрытием (× или Esc).
    var journalEnabled: Bool {
        didSet { defaults?.set(journalEnabled, forKey: Self.journalEnabledKey) }
    }

    /// Рамки терминала и монитора: журнал подтягивается к ним при перетаскивании.
    @ObservationIgnored var neighboringFrames: () -> [CGRect] = { [] }

    private static let journalEnabledKey = "pomodoro.journalEnabled"
    private var suppressDismiss = false

    private static let journalFrameKey = "pomodoro.journalFrame"

    func saveJournalFrame() {
        guard let journal else { return }
        UserDefaults.standard.set(NSStringFromRect(journal.frame), forKey: Self.journalFrameKey)
    }

    /// Явное закрытие крестиком или Esc: журнал больше не вернётся вместе с терминалом.
    func closeJournal() {
        journalEnabled = false
        hideJournal()
    }

    /// Скрыть журнал, не сбрасывая состояние: терминал закрыли или щёлкнули мимо окон.
    func hideJournal() {
        guard let journal, journal.isVisible else { return }
        suppressDismiss = true
        journal.orderOut(nil)
        suppressDismiss = false
    }

    /// Потеря фокуса и клик мимо: скрываем, но помним, что журнал был открыт.
    func journalWasDismissed() {
        guard !suppressDismiss else { return }
        hideJournal()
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
            HStack(spacing: 6) {
                Text("//")
                    .foregroundStyle(Term.dim)
                Text(session.state.phase.title + " · " + session.clock)
                    .foregroundStyle(Term.green)
                    .monospacedDigit()
                Spacer(minLength: 0)
                if session.state.start != nil {
                    TermTextButton(title: tr("ЗАВЕРШИТЬ")) { session.finishEarly() }
                }
            }
            .font(Term.small)
            HStack(spacing: 10) {
                TermTextButton(title: session.actionTitle.uppercased()) { session.toggle() }
                TermTextButton(title: tr("ЖУРНАЛ")) { session.showJournal() }
                Spacer(minLength: 0)
                TermTextButton(title: session.sound ? tr("[ЗВУК ВКЛ]") : tr("[ЗВУК ВЫКЛ]")) {
                    session.sound.toggle()
                }
                TermTextButton(title: tr("ПРОСЛУШАТЬ")) { session.play(finished: session.state.phase) }
            }
            .font(Term.small)
        }
        .padding(.vertical, 2)
    }
}


struct PomodoroBadge: View {
    let session: PomodoroSession

    /// Компактный значок над головой: часы и тонкая линия прогресса. У всех персонажей
    /// одинаковый: плашка тёмная, чтобы текст страницы под персонажем не перекрывался светлым
    /// прямоугольником, а состояние читалось по линии.
    var body: some View {
        if session.state.start != nil, session.prefs.showPomodoroBadge {
            let progress = session.state.remaining(at: session.now) / Double(session.state.phase.seconds)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 3) {
                    if session.state.deadline == nil { Text("Ⅱ") }
                    if session.state.phase != .work { Text("☕") }
                    Text(session.clock)
                }
                ZStack(alignment: .leading) {
                    Capsule().fill(session.accent.opacity(0.25))
                    Capsule().fill(session.accent).frame(width: 46 * progress)
                }
                .frame(width: 46, height: 1.5)
            }
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(session.accent)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(Color(nsColor: CompanionView.Palette.panel).opacity(0.85))
            .overlay {
                Rectangle().strokeBorder(session.accent.opacity(0.5), lineWidth: 1)
            }
            .accessibilityHidden(true)
        }
    }
}

/// Панель журнала без рамки: закрывается по Esc, крестику и клику мимо окна.
final class PomodoroJournalPanel: NSPanel, NSWindowDelegate {
    var onDismiss: () -> Void = {}
    var onGeometryChange: () -> Void = {}

    override var canBecomeKey: Bool { true }

    func windowDidResignKey(_ notification: Notification) {
        // Журнал — часть терминала: пока ключ уходит в другое окно самого приложения
        // (печать в чате при открытом журнале), журнал остаётся. Прячем, когда ключ
        // забрало другое приложение, окно настроек или его вообще нет (клик мимо окон).
        // Проверяем на следующем тике: к моменту уведомления новое ключевое окно
        // могло ещё не смениться.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            if let key = NSApp.keyWindow, key !== self, key is NSPanel { return }
            self.onDismiss()
        }
    }

    func windowDidMove(_ notification: Notification) { onGeometryChange() }
    func windowDidResize(_ notification: Notification) { onGeometryChange() }

    override func cancelOperation(_ sender: Any?) {
        onDismiss()
    }
}

/// Список журнала отдельным видом: часы в заголовке тикают дважды в секунду, а список
/// зависит только от записей и не должен пересобираться на каждый тик.
private struct PomodoroJournalEntries: View {
    let session: PomodoroSession

    private var palette: TermPalette { TermPalette(theme: session.prefs.character) }
    private var accent: Color { palette.accent }
    private var dim: Color { palette.dim }

    @MainActor private static var dayFormatters: [String: DateFormatter] = [:]

    private func dayTitle(_ day: Date) -> String {
        let identifier: String
        switch L10n.current {
        case .en: identifier = "en_US"
        case .de: identifier = "de_DE"
        case .es: identifier = "es_ES"
        default: identifier = "ru_RU"
        }
        let formatter = Self.dayFormatters[identifier] ?? {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: identifier)
            formatter.dateFormat = "d MMMM"
            Self.dayFormatters[identifier] = formatter
            return formatter
        }()
        return "// " + formatter.string(from: day).uppercased()
    }

    private func duration(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func button(title: String, action: @escaping () -> Void) -> some View {
        TermTextButton(title: title, color: accent, disabled: false, action: action)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 7) {
                let days = Dictionary(grouping: session.state.entries) { Calendar.current.startOfDay(for: $0.start) }
                ForEach(days.keys.sorted(by: >), id: \.self) { day in
                    Text(dayTitle(day))
                        .font(palette.titleFont)
                        .tracking(1)
                        .foregroundStyle(dim)
                        .padding(.top, 4)
                    ForEach(Array((days[day] ?? []).reversed())) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(entry.start.formatted(date: .omitted, time: .shortened))
                                .foregroundStyle(dim)
                                .monospacedDigit()
                            Text(duration(entry.seconds))
                                .foregroundStyle(accent)
                                .monospacedDigit()
                                .frame(width: 44, alignment: .leading)
                            Text(entry.goal.isEmpty ? entry.phase.title : entry.goal)
                                .foregroundStyle(accent)
                            Spacer(minLength: 4)
                            Text(entry.completed ? tr("ЗАВЕРШЁН") : tr("ДОСРОЧНО"))
                                .foregroundStyle(dim)
                            if entry.completed && !entry.goal.isEmpty {
                                button(title: entry.achieved ? "[x]" : "[ ]") {
                                    session.mark(entry.id)
                                }
                                .help(tr("Цель достигнута"))
                            }
                        }
                        .font(palette.small)
                    }
                }
                if days.isEmpty {
                    Text(tr("Здесь появятся завершённые интервалы."))
                        .font(palette.small)
                        .foregroundStyle(dim)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PomodoroJournal: View {
    let session: PomodoroSession
    var focusGoal: Bool
    @State private var draft = ""
    @State private var window: NSWindow?
    @State private var startFrame: CGRect?
    @FocusState private var editing: Bool

    /// Кнопка в цветах персонажа: типографский TermTextButton по умолчанию зелёный.
    private func button(
        title: String,
        color: Color? = nil,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        TermTextButton(title: title, color: color ?? accent, disabled: disabled, action: action)
    }

    private var palette: TermPalette { TermPalette(theme: session.prefs.character) }
    private var accent: Color { palette.accent }
    private var dim: Color { palette.dim }

    private var header: some View {
        TermShell(
            title: tr("ЖУРНАЛ POMODORO"),
            theme: session.prefs.character,
            dashed: session.journalUnlocked,
            onHeaderDrag: { delta in
                guard session.journalUnlocked, let window else { return }
                let moved = window.frame.offsetBy(dx: delta.width, dy: -delta.height)
                // Близко к терминалу или монитору — подтягиваемся и выравниваемся.
                let snapped = WindowSnap.snap(moved, to: session.neighboringFrames())
                window.setFrameOrigin(snapped.origin)
            },
            onHeaderDragEnd: { session.saveJournalFrame() }
        ) {
            HStack(spacing: 10) {
                button(
                    title: session.journalUnlocked ? tr("[ЗАМОК ВЫКЛ]") : tr("[ЗАМОК ВКЛ]"),
                    color: accent
                ) {
                    session.journalUnlocked.toggle()
                }
                .help(session.journalUnlocked
                      ? tr("Заблокировать окно: нельзя двигать и менять размер")
                      : tr("Разблокировать: окно можно двигать и менять размер"))
                button(title: "×", color: accent) { session.closeJournal() }
                    .help(tr("Закрыть"))
            }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(session.state.phase.title + " · " + session.clock)
                        .font(palette.font)
                        .foregroundStyle(accent)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                    if session.state.start != nil {
                        button(title: tr("ЗАВЕРШИТЬ")) { session.finishEarly() }
                    }
                    button(title: session.actionTitle.uppercased()) { session.toggle() }
                }
                HStack(spacing: 6) {
                    Text(">").font(palette.small).foregroundStyle(dim)
                    TextField(
                        "", text: $draft,
                        prompt: Text(tr("ЦЕЛЬ НА ЭТОТ ИНТЕРВАЛ")).foregroundColor(dim)
                    )
                    .textFieldStyle(.plain)
                    .font(palette.small)
                    .foregroundStyle(accent)
                        .focused($editing)
                        .onSubmit { session.saveGoal(draft) }
                    button(title: tr("СОХРАНИТЬ")) { session.saveGoal(draft) }
                }
                HStack(spacing: 12) {
                    button(
                        title: session.prefs.autoContinuePomodoro ? tr("[АВТО ВКЛ]") : tr("[АВТО ВЫКЛ]")
                    ) { session.prefs.autoContinuePomodoro.toggle() }
                    .help(tr("Автоматически начинать следующий этап"))
                    button(title: session.sound ? tr("[ЗВУК ВКЛ]") : tr("[ЗВУК ВЫКЛ]")) {
                        session.sound.toggle()
                    }
                    button(title: tr("ПРОСЛУШАТЬ")) { session.play(finished: session.state.phase) }
                    button(
                        title: tr("ОЧИСТИТЬ ЖУРНАЛ"),
                        color: dim,
                        disabled: session.state.entries.isEmpty
                    ) { session.clearJournal() }
                }
                Rectangle().fill(palette.dark).frame(height: 1)
                PomodoroJournalEntries(session: session)
            }
        }
    }

    /// Ручка изменения размера — как у разблокированного окна терминала.
    private var resizeHandle: some View {
        Text("◢")
            .font(.system(size: 14, design: .monospaced))
            .foregroundStyle(accent)
            .padding(4)
            .contentShape(Rectangle())
            .gesture(resizeGesture)
            .help(tr("Потяните, чтобы изменить размер"))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(tr("Изменить размер журнала")))
    }

    private var resizeGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard let window else { return }
                if startFrame == nil { startFrame = window.frame }
                guard let start = startFrame else { return }
                let width = max(370, start.width + value.translation.width)
                let height = max(300, start.height + value.translation.height)
                var frame = start
                frame.size = CGSize(width: width, height: height)
                // Верхний край остаётся на месте: в координатах окна начало снизу.
                frame.origin.y = start.maxY - height
                window.setFrame(frame, display: true)
            }
            .onEnded { _ in
                startFrame = nil
                session.saveJournalFrame()
            }
    }

    var body: some View {
        header
            .background(WindowAccessor { window = $0 })
            .overlay(alignment: .bottomTrailing) {
                if session.journalUnlocked { resizeHandle }
            }
            .background(palette.background)
            .onAppear { draft = session.state.goal; editing = focusGoal }
            .onChange(of: session.state.goal) { _, value in draft = value }
            .onKeyPress(.escape) { session.closeJournal(); return .handled }
    }
}

final class TimerBadgeHost: NSHostingView<PomodoroBadge> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Достаёт окно из SwiftUI, чтобы ручка размера могла менять его рамку.
private struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.window.map(onWindow)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { [weak nsView] in
            guard let window = nsView?.window else { return }
            onWindow(window)
        }
    }
}
