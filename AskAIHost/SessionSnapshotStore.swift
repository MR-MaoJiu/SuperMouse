//
//  SessionSnapshotStore.swift
//  AskAIHost
//
//  会话快照：把对话状态与 git 提交绑定，支持回滚代码时同步恢复对话
//

import Foundation
import Combine

struct SessionSnapshot: Codable, Identifiable {
    var id: UUID
    var sessionId: UUID
    var rootPath: String
    var commitHash: String
    var createdAt: Date
    var title: String
    var messages: [ChatMessage]
    var executionResults: [ExecutionResult]
    var pendingSensitive: [Operation]
}

@MainActor
final class SessionSnapshotStore: ObservableObject {
    static let shared = SessionSnapshotStore()

    private let fm = FileManager.default
    private let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".supermouse", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("session_snapshots.json")
    }()

    private init() {}

    func saveSnapshot(session: Session, commitHash: String, title: String) {
        var all = loadAll()
        let snap = SessionSnapshot(
            id: UUID(),
            sessionId: session.id,
            rootPath: session.rootPath,
            commitHash: commitHash,
            createdAt: Date(),
            title: title,
            messages: session.messages,
            executionResults: session.executionResults,
            pendingSensitive: session.pendingSensitive
        )
        all.insert(snap, at: 0)

        // 控制容量：每个会话最多 50 条，总量最多 400 条
        all = trim(all)
        persist(all)
    }

    func restore(session: Session, commitHash: String) -> Bool {
        let all = loadAll()
        guard let snap = all.first(where: { $0.sessionId == session.id && $0.commitHash == commitHash }) else {
            return false
        }
        session.messages = snap.messages
        session.executionResults = snap.executionResults
        session.pendingSensitive = snap.pendingSensitive
        return true
    }

    /// 尝试按 hash 列表依次恢复，返回最终命中的 commitHash
    func restoreFirstMatch(session: Session, hashes: [String]) -> String? {
        let all = loadAll()
        for h in hashes {
            if let snap = all.first(where: { $0.sessionId == session.id && $0.commitHash == h }) {
                session.messages = snap.messages
                session.executionResults = snap.executionResults
                session.pendingSensitive = snap.pendingSensitive
                return h
            }
        }
        return nil
    }

    private func loadAll() -> [SessionSnapshot] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([SessionSnapshot].self, from: data)) ?? []
    }

    private func persist(_ all: [SessionSnapshot]) {
        if let data = try? JSONEncoder().encode(all) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func trim(_ all: [SessionSnapshot]) -> [SessionSnapshot] {
        var perSessionCount: [UUID: Int] = [:]
        var result: [SessionSnapshot] = []
        for s in all.sorted(by: { $0.createdAt > $1.createdAt }) {
            let c = perSessionCount[s.sessionId, default: 0]
            if c >= 50 { continue }
            result.append(s)
            perSessionCount[s.sessionId] = c + 1
            if result.count >= 400 { break }
        }
        return result
    }
}

