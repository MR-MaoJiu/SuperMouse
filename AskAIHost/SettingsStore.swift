//
//  SettingsStore.swift
//  AskAIHost
//
//  AI 服务配置的持久化存储，API Key 存入 Keychain 以保证安全

import Foundation
import Security
import Combine

class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    // MARK: - 已知厂商预设（提供方标识, 接口地址, 默认模型名）
    static let presets: [(label: String, id: String, endpoint: String, model: String)] = [
        ("阿里百炼（推荐）", "bailian",
         "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions", "qwen-max"),
        ("Ollama（本地）", "ollama",
         "http://localhost:11434/v1/chat/completions", "qwen2.5"),
        ("OpenAI", "openai",
         "https://api.openai.com/v1/chat/completions", "gpt-4o"),
        ("DeepSeek", "deepseek",
         "https://api.deepseek.com/v1/chat/completions", "deepseek-chat"),
        ("月之暗面 Moonshot", "moonshot",
         "https://api.moonshot.cn/v1/chat/completions", "moonshot-v1-8k"),
        ("自定义", "custom", "", ""),
    ]

    @Published var provider: String {
        didSet { UserDefaults.standard.set(provider, forKey: Keys.provider) }
    }
    @Published var endpoint: String {
        didSet { UserDefaults.standard.set(endpoint, forKey: Keys.endpoint) }
    }
    @Published var model: String {
        didSet { UserDefaults.standard.set(model, forKey: Keys.model) }
    }
    // apiKey 读写走 Keychain
    @Published var apiKey: String = "" {
        didSet { saveToKeychain(apiKey) }
    }

    private enum Keys {
        static let provider = "ai_provider"
        static let endpoint = "ai_endpoint"
        static let model    = "ai_model"
        static let keychain = "supermouse.ai.apikey"
    }

    private init() {
        provider = UserDefaults.standard.string(forKey: Keys.provider) ?? "bailian"
        endpoint = UserDefaults.standard.string(forKey: Keys.endpoint)
            ?? "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"
        model    = UserDefaults.standard.string(forKey: Keys.model) ?? "qwen-max"
        apiKey   = loadFromKeychain() ?? ""
    }

    var isConfigured: Bool { !endpoint.isEmpty && !apiKey.isEmpty }

    // MARK: - Keychain helpers

    private func saveToKeychain(_ value: String) {
        let data = value.data(using: .utf8)!
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: Keys.keychain,
        ]
        // 先删除旧值再写入，保证幂等
        SecItemDelete(query as CFDictionary)
        if !value.isEmpty {
            var newItem = query
            newItem[kSecValueData as String] = data
            SecItemAdd(newItem as CFDictionary, nil)
        }
    }

    private func loadFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String:            kSecClassGenericPassword,
            kSecAttrAccount as String:      Keys.keychain,
            kSecReturnData as String:       true,
            kSecMatchLimit as String:       kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
