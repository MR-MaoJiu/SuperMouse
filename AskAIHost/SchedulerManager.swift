//
//  SchedulerManager.swift
//  AskAIHost
//
//  基于 Timer 的定时任务调度器，支持 cron 格式（至少解析 "分 时 * * *" 日粒度）

import Foundation
import Combine

// MARK: - 内存运行时 Job 对象

final class ScheduledJob: ObservableObject, Identifiable {
    let id: UUID
    var name: String
    var cron: String
    var rootPath: String?
    var operationsTemplate: [Operation]
    @Published var enabled: Bool
    @Published var lastRunAt: Date?
    @Published var lastResult: String?

    init(_ def: ScheduledJobDefinition) {
        id                 = def.id
        name               = def.name
        cron               = def.cron
        rootPath           = def.rootPath
        operationsTemplate = def.operationsTemplate
        enabled            = def.enabled
    }

    func toDefinition() -> ScheduledJobDefinition {
        ScheduledJobDefinition(id: id, name: name, cron: cron,
                               rootPath: rootPath,
                               operationsTemplate: operationsTemplate,
                               enabled: enabled)
    }
}

// MARK: - 调度器

@MainActor
final class SchedulerManager: ObservableObject {
    static let shared = SchedulerManager()

    @Published var jobs: [ScheduledJob] = []

    private var timers: [UUID: Timer] = [:]
    private let savePath: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".supermouse", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("scheduled_jobs.json")
    }()

    private init() {
        loadFromDisk()
        scheduleAll()
    }

    // MARK: - 公开 API

    func addJob(_ def: ScheduledJobDefinition) {
        // 若 id 已存在则更新
        if let idx = jobs.firstIndex(where: { $0.id == def.id }) {
            jobs[idx] = ScheduledJob(def)
        } else {
            jobs.append(ScheduledJob(def))
        }
        if def.enabled { scheduleJob(with: def.id) }
        saveToDisk()
    }

    func removeJob(id: UUID) {
        cancelTimer(id: id)
        jobs.removeAll { $0.id == id }
        saveToDisk()
    }

    func toggleJob(id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        job.enabled.toggle()
        if job.enabled { scheduleJob(with: id) } else { cancelTimer(id: id) }
        saveToDisk()
    }

    // MARK: - 内部调度

    private func scheduleAll() {
        for job in jobs where job.enabled { scheduleJob(with: job.id) }
    }

    private func scheduleJob(with id: UUID) {
        cancelTimer(id: id)
        guard let job = jobs.first(where: { $0.id == id }),
              let nextDate = CronParser.nextFireDate(cron: job.cron) else { return }
        let interval = nextDate.timeIntervalSinceNow
        guard interval > 0 else { return }

        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                await self.fireJob(id: id)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        timers[id] = timer
    }

    private func cancelTimer(id: UUID) {
        timers[id]?.invalidate()
        timers.removeValue(forKey: id)
    }

    private func fireJob(id: UUID) async {
        guard let job = jobs.first(where: { $0.id == id }), job.enabled else { return }
        job.lastRunAt = Date()
        let root = job.rootPath ?? NSHomeDirectory()
        let taskId = "job_\(id.uuidString.prefix(8))_\(Int(Date().timeIntervalSince1970))"
        let results = await FileExecutor.shared.execute(operations: job.operationsTemplate, rootPath: root, taskId: taskId)
        let summary = results.map { $0.success ? $0.message : "❌ \($0.message)" }.joined(separator: "\n")
        job.lastResult = summary.isEmpty ? "无操作" : summary
        // 任务执行完重新调度下一次
        scheduleJob(with: id)
        saveToDisk()
    }

    // MARK: - 持久化

    private func saveToDisk() {
        let defs = jobs.map { $0.toDefinition() }
        if let data = try? JSONEncoder().encode(defs) {
            try? data.write(to: savePath, options: .atomicWrite)
        }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: savePath),
              let defs = try? JSONDecoder().decode([ScheduledJobDefinition].self, from: data)
        else { return }
        jobs = defs.map { ScheduledJob($0) }
    }
}

// MARK: - 简单 cron 解析器

/// 支持格式："分 时 日 月 周" 标准 5 位 cron
/// 日/月/周 当前只支持 "*"（每天/每月/每周）
struct CronParser {
    static func nextFireDate(cron: String) -> Date? {
        let parts = cron.split(separator: " ").map(String.init)
        guard parts.count >= 2 else { return nil }

        let minutePart = parts[0]
        let hourPart   = parts[1]

        // 仅支持纯数字 minute/hour
        guard let minute = Int(minutePart), let hour = Int(hourPart),
              (0...59).contains(minute), (0...23).contains(hour) else { return nil }

        let cal = Calendar.current
        let now = Date()
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour   = hour
        comps.minute = minute
        comps.second = 0

        guard var next = cal.date(from: comps) else { return nil }
        // 如果今天该时间已过，调度到明天
        if next <= now {
            next = cal.date(byAdding: .day, value: 1, to: next) ?? next
        }
        return next
    }
}
