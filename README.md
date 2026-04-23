# SuperMouse

> **GitHub**: https://github.com/MR-MaoJiu/SuperMouse
>
> 一款由 AI 驱动的 macOS 智能助手，通过 Finder 右键菜单和全局选文本为用户提供智能文件操作和代码分析能力。

## ✨ 主要特性

### 🎯 智能文件操作
- **Finder 右键集成**：在 Finder 中右键点击文件或文件夹，选择"问 SuperMouse"即可启动 AI 助手
- **多种操作类型**：支持重命名、创建文件、写入文件、删除、移动、Shell 命令、定时任务等操作
- **安全确认机制**：高敏感操作（删除、移动）需要用户二次确认
- **自动 Git 版本管理**：支持查看版本历史和回滚功能

### 📝 全局文本识别
- **全局划词检测**：在任意应用中选中文本后，悬浮窗自动出现
- **系统服务集成**：支持通过系统"服务"菜单调用 SuperMouse
- **智能上下文理解**：自动识别选中的文本、文件或目录类型

### 🤖 AI 能力
- **多模型支持**：兼容 OpenAI 标准接口，支持多种 LLM 提供商
- **结构化响应**：支持纯文本对话和结构化 JSON 操作规划
- **流式响应**：实时显示 AI 思考过程和回复内容
- **Markdown 支持**：完整支持 Markdown 格式的富文本显示

### 📊 文件预览
- **Office 文件支持**：支持 Word、Excel、PowerPoint 等 Office 文件的文本提取
- **代码文件高亮**：智能识别和展示代码文件内容
- **多格式支持**：支持文本、图片、PDF 等多种文件格式

## 🔧 技术架构

### 核心组件
- **AskAIHost**：主应用程序，使用 SwiftUI 构建
- **AskAIFinderExtension**：Finder 扩展，提供右键菜单集成
- **LLMClient**：AI 客户端，直连厂商 OpenAI 兼容接口
- **GlobalInteractionManager**：全局交互管理器，处理划词检测和浮窗显示
- **FileExecutor**：文件操作执行器，处理各种文件系统操作
- **GitManager**：Git 版本控制管理器

### 数据模型
- **Session**：会话管理，一次右键操作对应一个会话
- **ChatMessage**：聊天消息，支持用户、助手、系统角色
- **Operation**：操作定义，包含类型、目标和参数
- **SelectionContext**：选中上下文，记录用户选中的内容类型和路径

## 📋 系统要求

- **操作系统**：macOS 12.0 或更高版本
- **权限要求**：
  - 辅助功能权限（用于文本识别）
  - 输入监控权限（用于全局划词检测）
  - Finder 扩展权限

## 🚀 安装和使用

### 安装
1. 下载 `SuperMouse-macOS.zip`
2. 解压并将应用拖动到应用程序文件夹
3. 首次启动时，授予必要的系统权限

### 配置
1. 打开 SuperMouse 应用
2. 点击设置图标进入设置页面
3. 配置 AI 服务：
   - 接口地址：兼容 OpenAI 标准的 API 端点
   - API Key：您的 API 密钥
   - 模型名称：要使用的模型名称

### 使用方式

#### 方式一：Finder 右键菜单
1. 在 Finder 中选中一个或多个文件/文件夹
2. 右键点击，选择"问 SuperMouse"
3. 在打开的聊天界面中与 AI 对话，执行文件操作

#### 方式二：全局划词
1. 在任意应用中选中文本
2. 等待悬浮窗出现
3. 点击悬浮窗上的"问 SuperMouse"按钮
4. 在打开的聊天界面中继续对话

#### 方式三：系统服务
1. 在任意应用中选中文本
2. 在应用菜单中选择"服务" → "问 SuperMouse"
3. 自动启动 SuperMouse 并处理选中的文本

## 🛡️ 安全特性

- **权限最小化**：仅请求必要的系统权限
- **操作确认**：敏感操作需要用户明确确认
- **本地处理**：文件操作在本地执行，AI 仅提供建议
- **数据隔离**：每个会话独立存储，互不干扰

## 📝 开发说明

### 项目结构
```
AskAIHost/
├── AskAIHost/                  # 主应用
│   ├── AskAIHostApp.swift      # 应用入口
│   ├── ContentView.swift       # 主视图
│   ├── ChatView.swift          # 聊天界面
│   ├── Models.swift            # 数据模型
│   ├── LLMClient.swift         # AI 客户端
│   ├── FileExecutor.swift      # 文件操作执行器
│   ├── GlobalInteractionManager.swift  # 全局交互管理
│   └── ...                     # 其他组件
├── AskAIFinderExtension/       # Finder 扩展
│   └── FinderSync.swift        # Finder 同步扩展
└── AskAIHostTests/             # 测试文件
```

### 编码规范
- 所有代码注释必须使用中文
- 文件系统操作禁止硬编码用户主目录等危险路径
- 提交代码前应运行基础构建或 lint 检查

### 构建要求
- Xcode 15.0 或更高版本
- macOS 12.0 或更高版本作为部署目标

## 🔜 后续计划

- [ ] 支持更多文件格式的预览
- [ ] 添加自定义系统提示词编辑功能
- [ ] 优化全局划词检测性能
- [ ] 支持多语言界面
- [ ] 添加插件系统支持第三方扩展

## 📄 开源许可

本项目采用 **MIT 许可证** 开源。

### ⚠️ 使用须知

使用本项目时，**必须保留以下信息**：

1. **版权声明**：在所有衍生作品的版权声明中，必须包含原始项目的版权 notice
2. **项目地址**：使用、修改或分发本项目时，需明确标注项目来源
3. **许可声明**：必须包含完整的 MIT 许可证副本

**示例声明**：

```text
本项目基于 SuperMouse (https://github.com/MR-MaoJiu/SuperMouse) 修改，
遵循 MIT 许可证开源。

Copyright (c) 2025 SuperMouse Contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction...
```

> **🔗 项目地址**: https://github.com/MR-MaoJiu/SuperMouse
>
> 使用本项目或其代码时，请务必携带上述项目地址链接。

### 📜 完整许可证

```
MIT License

Copyright (c) 2025 SuperMouse Contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## 🤝 贡献

欢迎提交 Issue 和 Pull Request！

## 📧 联系方式

- **GitHub Issues**: https://github.com/MR-MaoJiu/SuperMouse/issues
- **项目地址**: https://github.com/MR-MaoJiu/SuperMouse

---

**SuperMouse** - 让 macOS 文件管理更智能 🚀

> 🌟 如果觉得这个项目有帮助，请给个 Star 支持一下！
