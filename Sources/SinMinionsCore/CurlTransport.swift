import Foundation

/// Запасной транспорт: запросы к GigaChat через системный `curl`.
///
/// Встроенный сетевой клиент macOS 27 обрывает рукопожатие с серверами GigaChat уже после успешной
/// проверки сертификата, а `curl` с тем же корнем Минцифры соединяется. Секреты передаются curl
/// через стандартный ввод (`--config -`), а не аргументами, поэтому в списке процессов их не видно.
/// `--cacert` оставляет доверенным только корень Минцифры — для этих хостов этого достаточно.
public enum CurlTransport {
    public struct Failure: Error, Equatable {
        public let exitCode: Int32
        public let message: String
    }

    /// Коды выхода curl, при которых имеет смысл попробовать другой транспорт (ошибки TLS и сертификата).
    public static let tlsExitCodes: Set<Int32> = [35, 51, 53, 54, 58, 59, 60, 64, 66, 77, 80, 82, 83, 90, 91]

    /// Аргументы запуска curl.
    ///
    /// `-q` обязателен и должен идти первым: иначе curl читает пользовательский `~/.curlrc`,
    /// и записанные там `proxy`/`insecure` отменяют проверку TLS и уводят запросы с ключом.
    /// Конфигурация запроса передаётся через стандартный ввод, чтобы секретов не было в `ps`.
    public static let arguments = ["-q", "--config", "-"]

    /// Строка в двойных кавычках конфигурационного файла curl.
    static func escape(_ text: String) -> String {
        var result = ""
        for character in text {
            switch character {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default: result.append(character)
            }
        }
        return result
    }

    public static func config(for request: URLRequest, caFile: String, includeHeaders: Bool = false) -> String {
        var lines = [
            "silent",
            "show-error",
            "tlsv1.2",
            "proto = \"=https\"",
            "max-time = \(Int(request.timeoutInterval.rounded()))",
            "cacert = \"\(escape(caFile))\"",
            "url = \"\(escape(request.url?.absoluteString ?? ""))\"",
            "request = \"\(escape(request.httpMethod ?? "GET"))\"",
        ]
        // В стриминговых запросах код ответа читается из заголовков: write-out в конце
        // потока бесполезен, а тело читать надо по мере поступления.
        if includeHeaders {
            lines.append("include")
            // stdout — пайп: без no-buffer curl копит поток целиком и отдаёт в конце.
            lines.append("no-buffer")
        }
        for (name, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) {
            lines.append("header = \"\(escape(name + ": " + value))\"")
        }
        if let body = request.httpBody, let text = String(data: body, encoding: .utf8) {
            // data-raw, а не data: значение, начинающееся с «@», не читается как имя файла.
            lines.append("data-raw = \"\(escape(text))\"")
        }
        if !includeHeaders { lines.append("write-out = \"\\n%{http_code}\"") }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Вывод curl: тело ответа, перевод строки и код ответа.
    static func parse(_ output: Data) -> (body: Data, status: Int)? {
        guard let newline = output.lastIndex(of: 0x0A),
              let text = String(data: output[output.index(after: newline)...], encoding: .utf8),
              let status = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return (output[output.startIndex..<newline], status)
    }

    /// Файл с корнем Минцифры в папке приложения (доступ только владельцу); при расхождении переписывается.
    static func caFile() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let directory = base.appendingPathComponent("SinMinions", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let file = directory.appendingPathComponent("russian_trusted_root_ca.pem")
        let wanted = Data(RussianTrustedRoot.pem.utf8)
        if (try? Data(contentsOf: file)) != wanted {
            try wanted.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        return file
    }

    private final class ProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func set(_ process: Process) {
            lock.lock()
            self.process = process
            let stop = cancelled
            lock.unlock()
            if stop { process.terminate() }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let current = process
            lock.unlock()
            current?.terminate()
        }
    }

    public static func run(_ request: URLRequest) async throws -> (Data, Int) {
        let file: URL
        do {
            file = try caFile()
        } catch {
            throw Failure(exitCode: -1, message: tr("не удалось подготовить сертификат: ") + error.localizedDescription)
        }
        let config = config(for: request, caFile: file.path)
        let box = ProcessBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try execute(config: config, box: box) })
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// Стриминговый запрос: каждая строка тела ответа отдаётся в `onLine`, как только пришла.
    /// Возвращает собранное тело (на случай ошибки сервера) и код ответа из заголовков.
    public static func runStreaming(
        _ request: URLRequest, onLine: @escaping @Sendable (String) -> Void
    ) async throws -> (Data, Int) {
        let file: URL
        do {
            file = try caFile()
        } catch {
            throw Failure(exitCode: -1, message: tr("не удалось подготовить сертификат: ") + error.localizedDescription)
        }
        let config = config(for: request, caFile: file.path, includeHeaders: true)
        let box = ProcessBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try executeStreaming(config: config, box: box, onLine: onLine) })
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    private static func execute(config: String, box: ProcessBox) throws -> (Data, Int) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = Self.arguments
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            throw Failure(exitCode: -1, message: tr("curl не запустился: ") + error.localizedDescription)
        }
        box.set(process)
        try? input.fileHandleForWriting.write(contentsOf: Data(config.utf8))
        try? input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorText = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let line = errorText.split(separator: "\n").first.map(String.init) ?? tr("без пояснения")
            throw Failure(exitCode: process.terminationStatus, message: line)
        }
        guard let parsed = parse(data) else { throw Failure(exitCode: -2, message: tr("неожиданный вывод curl")) }
        return (parsed.body, parsed.status)
    }

    private static func executeStreaming(
        config: String, box: ProcessBox, onLine: @escaping @Sendable (String) -> Void
    ) throws -> (Data, Int) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = Self.arguments
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            throw Failure(exitCode: -1, message: tr("curl не запустился: ") + error.localizedDescription)
        }
        box.set(process)
        try? input.fileHandleForWriting.write(contentsOf: Data(config.utf8))
        try? input.fileHandleForWriting.close()

        // Читаем вывод блоками до конца потока: тело ответа отдаём построчно по мере
        // поступления, собранное тело возвращаем для разбора ошибок сервера.
        var body = Data()
        var pending = Data()
        var headersDone = false
        var status: Int?
        let handle = output.fileHandleForReading
        while true {
            let chunk = handle.readData(ofLength: 8192)
            if chunk.isEmpty { break }
            pending += chunk
            while let newline = pending.firstIndex(of: 0x0A) {
                let lineData = pending[pending.startIndex..<newline]
                pending = Data(pending[pending.index(after: newline)...])
                var line = String(decoding: lineData, as: UTF8.self)
                if line.hasSuffix("\r") { line.removeLast() }
                if !headersDone {
                    // Первая строка — «HTTP/2 200» или «HTTP/1.1 200 OK»; пустая — конец заголовков.
                    if status == nil, line.hasPrefix("HTTP/") {
                        let parts = line.split(separator: " ")
                        if let code = parts.count > 1 ? Int(parts[1]) : nil { status = code }
                    } else if line.isEmpty {
                        headersDone = true
                    }
                } else {
                    body += lineData + Data([0x0A])
                    onLine(line)
                }
            }
        }
        // Строка без завершающего перевода строки: отдаём, если она из тела.
        if headersDone, !pending.isEmpty {
            let line = String(decoding: pending, as: UTF8.self)
            body += pending
            onLine(line)
        }
        let errorText = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let line = errorText.split(separator: "\n").first.map(String.init) ?? tr("без пояснения")
            throw Failure(exitCode: process.terminationStatus, message: line)
        }
        guard let status else { throw Failure(exitCode: -2, message: tr("неожиданный вывод curl")) }
        return (body, status)
    }
}
