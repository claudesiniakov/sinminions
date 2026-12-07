import AppKit

/// Декоративные бесконечные анимации (парение, мерцание, пульсация, дрейф)
/// отключаются системной настройкой «Уменьшение движения». Функциональные
/// перемещения (перелёты, телепорт) гейтятся отдельно в CompanionController,
/// мелкие индикаторы вроде курсора терминала остаются.
enum Motion {
    static var reduceAmbient: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}
