import AppKit
import ServiceManagement
import UserNotifications

@MainActor
public final class AppStartup {
    enum LoginStatus { case enabled, requiresApproval }

    private let defaults: UserDefaults
    private let desktop: () throws -> URL
    private let requestNotifications: () async -> Bool
    private let registerLogin: () throws -> LoginStatus
    private let report: (String) -> Void
    private let publisher: PathPublisher
    private var generation = 0
    private var wakeObserver: NSObjectProtocol?
    private(set) var watcher: RecordingWatcher?
    public var isWatching: Bool { watcher != nil }

    public convenience init() {
        let presenter = NotificationPresenter()
        let center = UNUserNotificationCenter.current()
        center.delegate = presenter
        self.init(
            defaults: .standard,
            desktop: {
                let folder = try FileManager.default.url(for: .desktopDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: false)
                // Проверка доступа выполняется до запуска наблюдателя и регистрации входа
                _ = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                return folder
            },
            requestNotifications: Self.requestNotificationAuthorization,
            registerLogin: {
                let service = SMAppService.mainApp
                if service.status == .notRegistered { try service.register() }
                if service.status == .requiresApproval { return .requiresApproval }
                guard service.status == .enabled else { throw StartupError.loginUnavailable }
                return .enabled
            },
            report: { message in
                let alert = NSAlert()
                alert.messageText = "RecordingPath"
                alert.informativeText = message
                alert.alertStyle = .warning
                alert.runModal()
            },
            publisher: PathPublisher(board: .general) {
                // Ссылка удерживает делегат центра, который сам хранит delegate слабо
                presenter.post()
            }
        )
    }

    nonisolated private static func requestNotificationAuthorization() async -> Bool {
        do { return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) }
        catch { return false }
    }

    init(defaults: UserDefaults, desktop: @escaping () throws -> URL,
         requestNotifications: @escaping () async -> Bool,
         registerLogin: @escaping () throws -> LoginStatus,
         report: @escaping (String) -> Void, publisher: PathPublisher) {
        self.defaults = defaults
        self.desktop = desktop
        self.requestNotifications = requestNotifications
        self.registerLogin = registerLogin
        self.report = report
        self.publisher = publisher
    }

    public func start() async {
        guard watcher == nil else { return }
        generation += 1
        let currentGeneration = generation
        do {
            let folder = try desktop()
            let publisher = publisher
            let watcher = RecordingWatcher(folder: folder, clipboardVersion: { publisher.version() },
                                           publish: { publisher.publish($0, ifVersion: $1) },
                                           onError: { [weak self] _ in
                guard let self else { return }
                self.stop()
                self.report("Наблюдение за рабочим столом потеряно\nОткройте приложение повторно и проверьте доступ в Системных настройках → Конфиденциальность и безопасность → Файлы и папки")
            })
            try watcher.start()
            self.watcher = watcher
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak watcher] _ in
                Task { @MainActor in await watcher?.scan() }
            }
        } catch {
            report("Нет доступа к рабочему столу\nРазрешите доступ в Системных настройках → Конфиденциальность и безопасность → Файлы и папки и откройте приложение повторно")
            return
        }
        if !defaults.bool(forKey: "didRequestLoginItem") {
            // Фиксируем попытку, а не успех: последующий выбор пользователя не отменяем
            defaults.set(true, forKey: "didRequestLoginItem")
            do {
                if try registerLogin() == .requiresApproval {
                    report("Для автозапуска подтвердите RecordingPath в Системных настройках → Основные → Объекты входа")
                }
            } catch {
                report("Автозапуск недоступен\nВключите RecordingPath в Системных настройках → Основные → Объекты входа\nКопирование в запущенном приложении продолжает работать")
            }
        }
        let allowed = await requestNotifications()
        guard generation == currentGeneration, watcher != nil else { return }
        if !allowed {
            report("Уведомления выключены\nРазрешите баннеры RecordingPath в Системных настройках → Уведомления\nКопирование продолжает работать без баннеров")
        }
    }

    public func stop() {
        generation += 1
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        watcher?.stop()
        watcher = nil
    }
}

private enum StartupError: Error { case loginUnavailable }

private final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    func post() {
        let content = UNMutableNotificationContent()
        content.title = "Запись экрана"
        content.body = "Путь скопирован в буфер обмена"
        content.sound = nil
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}
