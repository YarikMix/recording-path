import AppKit
import Testing
@testable import RecordingCore

@Suite(.serialized)
@MainActor
struct PathPublisherTests {
    @Test func testPlainStringAndExactlyOneNotification() {
        let board = NSPasteboard(name: .init("RecordingPathTests-\(UUID())"))
        defer { board.releaseGlobally() }
        var notifications = 0
        let publisher = PathPublisher(board: board) { notifications += 1 }
        let url = URL(fileURLWithPath: "/tmp/Запись экрана без кавычек.mov")
        #expect(publisher.publish(url, ifVersion: publisher.version()))
        #expect(board.string(forType: .string) == url.path)
        #expect(board.string(forType: .fileURL) == nil)
        #expect(notifications == 1)
    }

    @Test func testExternalCopyWinsIncludingAfterOwnWrite() {
        let board = NSPasteboard(name: .init("RecordingPathTests-\(UUID())"))
        defer { board.releaseGlobally() }
        var notifications = 0
        let publisher = PathPublisher(board: board) { notifications += 1 }
        let original = publisher.version()
        #expect(publisher.publish(URL(fileURLWithPath: "/tmp/first.mov"), ifVersion: original))
        board.clearContents()
        board.setString("новая копия", forType: .string)
        #expect(!publisher.publish(URL(fileURLWithPath: "/tmp/second.mov"), ifVersion: original))
        #expect(board.string(forType: .string) == "новая копия")
        #expect(notifications == 1)
        let fresh = publisher.version()
        #expect(publisher.publish(URL(fileURLWithPath: "/tmp/third.mov"), ifVersion: fresh))
    }

    @Test func testTwoSuccessiveOwnWritesKeepPendingVersionValid() {
        let board = NSPasteboard(name: .init("RecordingPathTests-\(UUID())"))
        defer { board.releaseGlobally() }
        var copies: [String] = []
        let publisher = PathPublisher(board: board) { copies.append(board.string(forType: .string) ?? "") }
        let version = publisher.version()
        let first = URL(fileURLWithPath: "/tmp/first.mov")
        let second = URL(fileURLWithPath: "/tmp/second.mov")
        #expect(publisher.publish(first, ifVersion: version))
        #expect(publisher.publish(second, ifVersion: version))
        #expect(copies == [first.path, second.path])
    }

    // Счётчик clearContents обозначает собственную запись даже после setString
    @Test func testClearContentsCountRemainsOwnWriteVersion() {
        let board = NSPasteboard(name: .init("RecordingPathTests-\(UUID())"))
        defer { board.releaseGlobally() }
        let ownVersion = board.clearContents()
        #expect(board.setString("путь", forType: .string))
        #expect(board.changeCount == ownVersion)
        let externalVersion = board.clearContents()
        #expect(board.setString("новая копия", forType: .string))
        #expect(externalVersion != ownVersion)
        #expect(board.changeCount == externalVersion)
    }

    // Чужая запись после setString не должна присваиваться собственному поколению
    @Test func testExternalCopyBeforeSuccessfulWriteReturnsInvalidatesPendingVersion() {
        let board = NSPasteboard(name: .init("RecordingPathTests-\(UUID())"))
        defer { board.releaseGlobally() }
        var notifications = 0
        var copiedExternally = false
        let publisher = PathPublisher(board: board, notify: { notifications += 1 }, writeString: { text in
            let success = board.setString(text, forType: .string)
            if success, !copiedExternally {
                copiedExternally = true
                board.clearContents()
                board.setString("новая копия", forType: .string)
            }
            return success
        })
        let pendingVersion = publisher.version()
        #expect(publisher.publish(URL(fileURLWithPath: "/tmp/first.mov"), ifVersion: pendingVersion))
        #expect(!publisher.publish(URL(fileURLWithPath: "/tmp/second.mov"), ifVersion: pendingVersion))
        #expect(board.string(forType: .string) == "новая копия")
        #expect(notifications == 1)
    }

    @Test func testFailedWriteNeverNotifies() {
        let board = NSPasteboard(name: .init("RecordingPathTests-\(UUID())"))
        defer { board.releaseGlobally() }
        var notifications = 0
        let publisher = PathPublisher(board: board, notify: { notifications += 1 }, writeString: { _ in false })
        #expect(!publisher.publish(URL(fileURLWithPath: "/tmp/failed.mov"), ifVersion: publisher.version()))
        #expect(notifications == 0)
        #expect(board.string(forType: .string) == nil)
    }
}
