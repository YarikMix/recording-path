import AppKit

@MainActor
public final class PathPublisher {
    private let board: NSPasteboard
    private let notify: () -> Void
    private let writeString: (String) -> Bool
    private var epochStart: Int
    private var observed: Int

    public convenience init(board: NSPasteboard, notify: @escaping () -> Void) {
        self.init(board: board, notify: notify, writeString: { board.setString($0, forType: .string) })
    }

    init(board: NSPasteboard, notify: @escaping () -> Void, writeString: @escaping (String) -> Bool) {
        self.board = board
        self.notify = notify
        self.writeString = writeString
        epochStart = board.changeCount
        observed = epochStart
    }

    public func version() -> Int {
        synchronizeOwner()
        return observed
    }

    public func publish(_ url: URL, ifVersion: Int) -> Bool {
        synchronizeOwner()
        guard ifVersion >= epochStart, ifVersion <= observed else { return false }
        // Без await между сверкой и записью; внешние приложения всё равно могут выиграть гонку
        observed = board.clearContents()
        let success = writeString(url.path)
        if success {
            // Собственные записи не отменяют уже ожидающие файлы того же поколения
            notify()
        } else {
            epochStart = observed
        }
        return success
    }

    private func synchronizeOwner() {
        let current = board.changeCount
        if current != observed {
            epochStart = current
            observed = current
        }
    }
}
