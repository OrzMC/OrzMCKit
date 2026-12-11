import Foundation
import Testing

@testable import Game

/// `frontends.md` **F4.1**：`<stateDir>/auth.lock` 目录锁（算法与 Python 侧逐字一致）。
@Suite struct FileLockTests {
    private func tempDir() -> String {
        let dir = NSTemporaryDirectory() + "orzmc-lock-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func acquireCreatesDirectoryAndOwner() throws {
        let dir = tempDir()
        let path = dir + "/auth.lock"
        var lock = FileLock(path: path)
        try lock.acquire()
        #expect(FileManager.default.fileExists(atPath: path), "锁用目录表示（mkdir 原子）")
        let owner = try String(contentsOfFile: path + "/owner", encoding: .utf8)
        #expect(owner.contains("pid="))
        #expect(owner.contains("since="))
        lock.release()
        #expect(!FileManager.default.fileExists(atPath: path), "释放后目录应消失")
    }

    @Test func secondHolderTimesOutWithAuthLocked() throws {
        let dir = tempDir()
        let path = dir + "/auth.lock"
        var first = FileLock(path: path)
        try first.acquire()
        defer { first.release() }

        var fakeNow = Date().timeIntervalSince1970
        var second = FileLock(
            path: path,
            timeout: 0.3,
            clock: { fakeNow },
            sleep: { fakeNow += max($0, 0.001) }
        )
        do {
            try second.acquire()
            Issue.record("第二个持有者不应拿到锁")
        } catch let FileLock.FileLockError.timeout(message) {
            #expect(message.contains("刷新令牌"))
        }
    }

    @Test func staleLockIsBroken() throws {
        // 不依赖目录 mtime：Windows runner 上「建目录 → 读 mtime → 删掉重建」会偶发
        // `NSCocoaErrorDomain 257 / Win32Error 5`（2026-12-11 CI 实测，见 #105 引入的这条）。
        // 改为用真实锁目录 + 注入时钟把 `staleAfter` 设成 0，验的是同一个 `isStale()` 谓词。
        let dir = tempDir()
        let path = dir + "/auth.lock"
        var crashed = FileLock(path: path)
        try crashed.acquire()  // 模拟「上一个进程持锁后崩掉」，不 release
        #expect(FileManager.default.fileExists(atPath: path))

        var fakeNow = Date().timeIntervalSince1970 + 60
        var lock = FileLock(
            path: path,
            timeout: 1,
            staleAfter: 0,
            clock: { fakeNow },
            sleep: { fakeNow += max($0, 0.001) }
        )
        try lock.acquire()
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(FileManager.default.fileExists(atPath: path + "/owner"), "应获取新锁而非保留旧目录")
        lock.release()
    }

    #if !os(Windows)
    // POSIX 上额外验证「真的按目录 mtime 判陈旧」这条路径（Windows 上不可靠，故跳过）。
    @Test func staleLockIsBrokenByDirectoryMtime() throws {
        let dir = tempDir()
        let path = dir + "/auth.lock"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        let modified = try #require(attributes[.modificationDate] as? Date)
        var lock = FileLock(path: path, timeout: 1, clock: { modified.timeIntervalSince1970 + 31 })
        try lock.acquire()
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(FileManager.default.fileExists(atPath: path + "/owner"), "应获取新锁而非保留旧目录")
        lock.release()
    }
    #endif

    @Test func freshLockIsNotBroken() throws {
        let dir = tempDir()
        let path = dir + "/auth.lock"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        var fakeNow = Date().timeIntervalSince1970
        var lock = FileLock(
            path: path,
            timeout: 0.2,
            clock: { fakeNow },
            sleep: { fakeNow += max($0, 0.001) }
        )
        do {
            try lock.acquire()
            Issue.record("未陈旧的锁不能被抢")
        } catch let FileLock.FileLockError.timeout {
            #expect(FileManager.default.fileExists(atPath: path), "别人的新鲜锁必须留着")
        }
    }

    @Test func lockPathSitsNextToAuthJson() {
        let dir = tempDir()
        let lock = FileLock.authLock(stateDir: dir)
        #expect(lock.path == dir + "/auth.lock")
        #expect(AuthStore(stateDir: dir).path == dir + "/auth.json")
    }
}
