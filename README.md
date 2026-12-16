# 无间梦境 · iOS 5.4.0 · Build 54

原生 iOS 工程，界面为 SwiftUI，内置法典浏览器为 WKWebView。最低 iOS 17，支持 iPhone / iPad。画师检索与配方功能可独立使用；私有图片反推支持 App 内 SSH 和 HTTPS 反代。

服务器安装、手机配对与测试见 [私有反推服务](server/README.md)。

GitHub Actions 会先运行 iOS 模拟器测试，再归档并打包未签名 IPA。

## 从 5.3 升级

- 工坊或设置打开「负面词管理」。默认有 5 个基础词和 24 条按缺陷触发的规则。可编辑单词、权重、触发条件与原因，或通过 JSON 转移配置。启用且锁定的词会用于新基准，遇到正面冲突会跳过。原配方和已保存的图片保持原样。
- 视觉复盘从原图与实测图查找具体差异。渐进复现和深度融合按证据尝试单词对照。原方复现、完全锁定、只开放指定画师位置的配方不参与。法典配方第一次实测保持原文，后续只改获准的副本。
- 同一组对照固定正面、主体、种子和生图参数。在「对照实测记录」核对前后图及分数。只有复盘明确解除目标缺陷、无严重问题且综合评分无倒退的改善才可保留。最终确认仍需另一颗种子。
- 默认每任务最多 2 张对照图，可设为 1 至 3 张或关闭。对照计入原有图数与复盘预算，必要时为复测留出名额。视觉模型未按要求返回缺陷时只沿用普通评分。
- 工坊「每批上限」中的本机记录默认关闭。开启后按底模、画法、画师组合和原负面词统计独立参考图，只调整候选顺序或跳过持续倒退的词。可在本机单项试验中清空。此次不需要更新服务器。

## 从 5.2 升级

1. 保留原 App 的数据容器。覆盖安装前导出重要配方与原图。旧版密钥没有可靠的目的地址，升级后请在「连接与参数」核对主模型与 NAI 地址，重新填写密钥并保存。换 NAI 地址会关闭自动测图。
2. 工坊可按任务取回尚未完成的测图，存在已保存的待评图片时，可以只复盘。提交状态不明的请求仍需查账核对。在图库中移除关键图前请先查看受影响的任务。
3. 原生索引、法典样图和网页沿用检索节点。选图要求明确的入选编号。已有比较结果按任务与分册去重。只通过单次原图测试的配方会与两次不同种子都通过的配方分开显示。
4. 快速档也可使用视觉识别。点击工坊的每批上限查看计费说明，跨主体测图计入本批。视觉复盘和规划按模型请求计算。已启用的私有学习库可以为渐进规划提供经筛选的经验，离线时仍可继续。
5. 服务器可独立升级。iOS 端能处理旧服务的弱画师排名和局部差值，新服务额外返回草案资格、模型版本组合与百分制局部差值。升级 IPA 不会部署服务器。

## 功能

| 功能 | 当前实现 |
| --- | --- |
| 参考图 | 相册导入，参考图保存在设备；向当前分析模型发送最长边不超过 1536 的 JPEG 视觉输入 |
| 内嵌法典 | 默认 QuickTagCloud，可设自定义首选站；按生图底模和用途选择来源，支持文内检索和样图对照 |
| 提取画师与串 | 读取 DOM 文本、COPY / clipboard 字段和数字权重串；模型确认画师后保存来源与摘录 |
| 模型操作 | 标准工具调用循环，串行操作浏览器、查画师、配权重、保存配方、看图与修正 |
| 模型连接 | Chat Completions 兼容 API，需同时支持图片与工具；自定义基础地址和模型 ID |
| NAI 生图 | V4 / V4.5 / V5 Full 文生图请求、正负面 caption、ZIP 返回解压与 CRC 校验 |
| 生图测试 | 官方直连逐张点击；允许自动化的 NAI 兼容网关可启用自动测试循环 |
| 配方 | 数字权重编译、手动编辑、正负面分别复制、历史版本、导入与导出 |
| 画廊 | 实际提示词、seed、参数、配方快照、模型评价；分享原图和还原配方 |
| 数据 | 画师、配方、记录和参考图本机保存，密钥使用系统钥匙串 |

参考图用于模型分析。法典页的「来源」菜单和模型共用同一目录。V5 Full 和 V4.5 有各自的社区配方，TAGs 用于核对同代样图。NAI Grimoire 提供组合比例，SeSe 和 MySpellStorage 提供混合示例，Pingu 图鉴提供 V3 的融合配方。配方中的「画师来源」可以回到采用的网页。

## 在 GitHub 自动打包未签名 IPA

1. 建立自己的 GitHub 仓库，建议使用私有仓库。
2. 将本目录内的**全部内容解压后提交到仓库根目录**，包括 .github 文件夹。不要仅把 ZIP 文件上传到仓库。仓库首页应能看到 WujieAtelier.xcodeproj、App、Tests、scripts。
3. 默认分支为 main 时推送会启动构建；也可在 Actions → **Build iOS IPA** → **Run workflow** 手动运行。
4. 流程在 macOS 上检查工程，运行 iOS 模拟器单元测试，再执行真实 iOS archive，最后把 .app 打成 IPA。
5. 构建成功后，在该次运行底部的 Artifacts 下载 **WujieAtelier-unsigned-IPA**。解压可得到 WujieAtelier-unsigned.ipa 与 SHA-256 文件。
6. IPA **尚未签名**，须用自己的签名工具和有效凭据签名后安装。没有捆绑任何证书或描述文件。

若 GitHub 要求为仓库启用 Actions，按仓库提示启用。macOS 构建可能消耗账户的 Actions 分钟。构建失败时，查看第一条 Xcode 错误和 iOS-build-diagnostics，不要把源码 ZIP 改名成 IPA。

## 在 Mac 本地构建

需要完整 Xcode 16 或更新版本，以及已安装的 iOS SDK / 模拟器：

    python3 scripts/verify_project.py
    bash scripts/test-ios.sh
    bash scripts/build-unsigned.sh

产物路径为 build/WujieAtelier-unsigned.ipa。脚本检查归档内存在真正的 Mach-O 程序，才生成 IPA。

也可直接打开 WujieAtelier.xcodeproj，选择 WujieAtelier scheme。直接安装真机时，在 Signing & Capabilities 选择自己的 Team，必要时把 Bundle Identifier 改成自己的唯一标识。改 Bundle ID 后，请同步修改构建脚本里的 Bundle ID 校验值。

## 首次使用

1. 右上角设置 → 连接与参数。
2. 填入分析模型的 API 基础地址，例如 https://你的网关/v1；不要填完整 /chat/completions。填写 API Key 和确切模型 ID。
3. “连接并读取模型列表”只验证列表接口；真正的任务还要求模型具备视觉与工具调用能力。原生 Gemini / Anthropic 协议地址不能直接当作 Chat Completions 地址使用。
4. 填入 NAI Persistent API Token；官方基础地址为 https://image.novelai.net，不要再追加 /ai/generate-image。
5. 保留默认法典地址，保存设置。上传参考图，描述想要的线条、材质、光影、人物和场景，点击“让模型开始制作”。
6. 可切到法典页观察模型操作；遇到网站登录、验证码或提示时，在这里手动处理，再让模型继续。
7. 配方页查看权重、选择依据与完整正负面串。使用官方 NAI 时，点击“用当前配方测一张图”。
8. 得到测图后，再点“让模型继续优化”，模型可读取实际测图，记录差异并生成新配方。

任务运行时请保持 App 前台；iOS 切后台会停止任务。已有结果保存，回到前台可基于当前配方继续。

## 完全自动化与接口边界

官方 NAI API 文档要求每张图由人触发。因此官方地址下保留单张测图按钮，自动分析、法典提取和提示词组装照常执行。

使用**允许自动化、兼容 NAI /ai/generate-image 请求与 ZIP / 原图响应的网关**时，可开启“网关允许模型自动测图”，并设置图片上限。点击开始后，模型可完成“组装 → 测图 → 观察 → 修正”。这不是对任意图像 API 的通用协议适配。

- 默认每轮 20 次模型决策、最多 2 次图片请求，参数可调。
- 图片请求在发出前计数；超时不自动重试，避免响应丢失后重复扣费。
- 看图评价是模型的视觉判断，不提供伪造的相似度分数，也不保证精准识别参考图作者。
- 网页候选不自动等同于画师。模型确认语义，保存时要求标签实际存在于当前读取页面。导入内容注明导入来源。
- tags.gallery 页面结构、访问限制和验证码可能变化；没有绕过网站访问控制。保留可手动操作的真实网页。

## 模型 API 兼容选项

| 设置 | 作用 |
| --- | --- |
| max_tokens / max_completion_tokens | 按网关与模型协议选择输出上限字段 |
| 发送 parallel_tool_calls 参数 | 默认关闭；开启时发送 false，App 执行仍为串行 |
| 最大输出 token | 发生工具参数截断时可适当提高 |
| 追加工作要求 | 添加画风偏好、画师数量要求、负面词偏好等 |

连接错误仅显示 HTTP 状态，不回显可能包含请求内容或密钥的供应商错误正文。模型 ID、地址、额度和协议不匹配需要在对应服务侧检查。

## 数据与导出

- 密钥保存在 iOS Keychain，限定当前设备解锁后可读，不进入浏览器网页。
- 参考图、测图、配方、画师与记录存放在 App 本地 Documents 下，写入时使用文件保护。
- 参考图、任务文本、网页文字 / 截图发到配置的模型提供商；正负面提示词发到 NAI / 生图网关。
- 导出 JSON 包含画师来源和配方，不包含密钥、参考图、测图或操作记录。原图从画廊单独分享。
- App 卸载前请导出配方和图片。
- JSON 导入使用本应用导出的结构，不是任意第三方画师库格式的万能导入器。

## 工程结构

| 文件 | 作用 |
| --- | --- |
| App/StudioView.swift | 工坊、浏览器、配方编辑、画师库、画廊、操作记录 |
| App/SettingsPane.swift | API、NAI、自动化与参数设置 |
| App/AgentEngine.swift | 模型工具循环、次数预算、停止、测图与结果回看 |
| App/BrowserEngine.swift | WKWebView 浏览与 DOM / 图像提取 |
| App/APIClient.swift | Chat Completions / 模型列表 / NAI HTTP 请求 |
| App/Models.swift | 数据结构、画师权重编译与 NAI 请求参数 |
| App/ZipImage.swift | ZIP central directory、stored / deflate 解压与 CRC 校验 |
| App/Persistence.swift | 本机数据、导入导出与钥匙串 |
| Tests/StudioTests.swift | 配方校验、NAI payload、ZIP 与模拟 API 契约测试 |
| scripts/build-unsigned.sh | Xcode 归档、可执行文件检查与 IPA 打包 |
| .github/workflows/ios-ipa.yml | macOS 自动测试与 IPA 构建 |

Xcode 工程已随附。只有新增 / 删除源码或测试资源时才需要运行 python3 scripts/generate_project.py 重新生成引用。

## 验证范围

随包 QA.md 记录本次实际完成的静态检查。Swift 语法解析不能替代 Xcode 类型检查。

每次构建的原生测试和归档结果可在该提交对应的 GitHub Actions 记录中查看。首次安装后可按 DEVICE_CHECKLIST.md 验证真机浏览器和自己的 API 连接。

## 参考资料

- NAI API：https://image.novelai.net/docs/index.html
- NAI 权重语法：https://docs.novelai.net/en/image/strengthening-weakening/
- 默认法典：https://novelai.quicktagcloud.com/
- Apple WKWebView：https://developer.apple.com/documentation/webkit/wkwebview
- GitHub 手动构建：https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow
