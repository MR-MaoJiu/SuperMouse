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
    struct ProviderPreset {
        let label: String
        let id: String
        let endpoint: String
        let model: String
    }

    static let presets: [ProviderPreset] = [
        .init(label: "阿里百炼（推荐）", id: "bailian",
              endpoint: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
              model: "qwen-max"),
        .init(label: "智谱 GLM", id: "zhipu",
              endpoint: "https://open.bigmodel.cn/api/paas/v4/chat/completions",
              model: "glm-4-flash"),
        .init(label: "Ollama（本地）", id: "ollama",
              endpoint: "http://localhost:11434/v1/chat/completions",
              model: "qwen2.5"),
        .init(label: "OpenAI", id: "openai",
              endpoint: "https://api.openai.com/v1/chat/completions",
              model: "gpt-4o"),
        .init(label: "DeepSeek", id: "deepseek",
              endpoint: "https://api.deepseek.com/v1/chat/completions",
              model: "deepseek-chat"),
        .init(label: "月之暗面 Moonshot", id: "moonshot",
              endpoint: "https://api.moonshot.cn/v1/chat/completions",
              model: "moonshot-v1-8k"),
        .init(label: "自定义", id: "custom",
              endpoint: "", model: ""),
    ]

    @Published var provider: String {
        didSet {
            guard isLoaded else { return }
            UserDefaults.standard.set(provider, forKey: Keys.provider)
            loadCurrentProviderConfig()
        }
    }
    @Published var endpoint: String {
        didSet {
            guard isLoaded else { return }
            saveCurrentProviderConfig()
        }
    }
    @Published var model: String {
        didSet {
            guard isLoaded else { return }
            saveCurrentProviderConfig()
        }
    }
    // apiKey 读写走 Keychain（按 provider 区分存储）
    @Published var apiKey: String = "" {
        didSet {
            guard isLoaded else { return }
            saveToKeychain(apiKey, for: provider)
        }
    }

    private var isLoaded = false

    private enum Keys {
        static let provider = "ai_provider"
        static let endpointPrefix = "ai_endpoint_"
        static let modelPrefix    = "ai_model_"
        static let keychainPrefix = "supermouse.ai.apikey."
    }

    private init() {
        let defaults = UserDefaults.standard
        let currentProvider = defaults.string(forKey: Keys.provider) ?? "bailian"
        provider = currentProvider

        if let savedEndpoint = defaults.string(forKey: Keys.endpointPrefix + currentProvider) {
            endpoint = savedEndpoint
        } else if let preset = Self.presets.first(where: { $0.id == currentProvider }) {
            endpoint = preset.endpoint
        } else {
            endpoint = ""
        }

        if let savedModel = defaults.string(forKey: Keys.modelPrefix + currentProvider) {
            model = savedModel
        } else if let preset = Self.presets.first(where: { $0.id == currentProvider }) {
            model = preset.model
        } else {
            model = ""
        }

        apiKey   = loadFromKeychain(for: currentProvider) ?? ""
        isLoaded = true
    }

    var isConfigured: Bool { !endpoint.isEmpty && !apiKey.isEmpty }

    // MARK: - Keychain helpers

    private func saveToKeychain(_ value: String, for provider: String) {
        let data = value.data(using: .utf8)!
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: Keys.keychainPrefix + provider,
        ]
        // 先删除旧值再写入，保证幂等
        SecItemDelete(query as CFDictionary)
        if !value.isEmpty {
            var newItem = query
            newItem[kSecValueData as String] = data
            SecItemAdd(newItem as CFDictionary, nil)
        }
    }

    private func loadFromKeychain(for provider: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String:            kSecClassGenericPassword,
            kSecAttrAccount as String:      Keys.keychainPrefix + provider,
            kSecReturnData as String:       true,
            kSecMatchLimit as String:       kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - 每个厂商独立配置

    private func loadCurrentProviderConfig() {
        let defaults = UserDefaults.standard
        if let savedEndpoint = defaults.string(forKey: Keys.endpointPrefix + provider) {
            endpoint = savedEndpoint
        } else if let preset = Self.presets.first(where: { $0.id == provider }) {
            endpoint = preset.endpoint
        } else {
            endpoint = ""
        }

        if let savedModel = defaults.string(forKey: Keys.modelPrefix + provider) {
            model = savedModel
        } else if let preset = Self.presets.first(where: { $0.id == provider }) {
            model = preset.model
        } else {
            model = ""
        }

        apiKey = loadFromKeychain(for: provider) ?? ""
    }

    private func saveCurrentProviderConfig() {
        let defaults = UserDefaults.standard
        defaults.set(endpoint, forKey: Keys.endpointPrefix + provider)
        defaults.set(model,    forKey: Keys.modelPrefix    + provider)
    }
}
