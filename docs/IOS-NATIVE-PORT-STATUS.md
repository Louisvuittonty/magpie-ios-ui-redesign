# iOS 原生管理页迁移状态

## 目标与边界

将固定版本 `UPSTREAM_SHA` 提供的 Magpie **内置管理页面**逐步改为 SwiftUI 原生页面，保留原有 API、业务规则、权限确认、异步状态及数据语义；动态插件自行提供的任意 HTML/JS 页面继续放在隔离 WKWebView。iOS 26/27 采用系统 Liquid Glass 材质；iOS 16–25 保留系统材质/不透明卡片回退。原生 `NavigationStack` 承担页面层级和系统左缘右滑返回，不增加会抢占列表/网页手势的全局拖动识别器。

**重要：当前代码是迁移基础与首批 UI，不是完整功能等价版，不能标记“全部原生化完成”，也不应作为最终交付 IPA。**

## 本轮实施

- 为首页加入原生管理导航路径；供应商页面和条目详情都在 `NavigationStack` 内 push，使用系统返回按钮及系统交互式边缘返回。
- iOS 26+ 玻璃卡片/浮动控件样式集中在 `NativePalette`；部署目标仍为 iOS 16，较旧系统使用适配回退。
- 原生管理数据请求通过当前页面拥有的 WKWebView 同源脚本执行；请求仅允许相对 `/api/` GET/POST，要求当前 `body.web.window` 且 origin/path 与当前实例完全匹配；使用原 WebView 的 same-origin session cookie，不把管理密钥复制到 URLSession、日志或持久化状态。响应、document、store、generation、reload revision 均有边界校验；重定向拒绝，响应大小设上限。
- 原生供应商页已具备首批编辑表单：名称、Chat/Responses/Anthropic/Gemini 地址、输入新密钥、模型选择（保存时显式回传 `chosen`）、匹配规则、备用供应商、代理、路由/会话策略及高级开关。原生列表投影剥离证书私钥、Vertex 凭据、代理地址和模型目录；代理只保留“已配置”布尔提示。自定义 headers 快照仅在私有暂存中保留并于保存时回传，避免页面/详情展示和记录；新输入凭据离开编辑页清空。绕过脱敏需确认。仍未覆盖多账户/多 Key 管理、OAuth、余额/模型同步、全部供应商专项功能，非完整等价。
- 网关页已改为读取 `GET /api/caller-keys` 和 `/api/settings`，只将调用密钥 ID/名称/掩码/状态与网关地址（剥离 userinfo/query/fragment）、端口/LAN/TLS/CORS/IP 规则计数投影成玻璃卡片。原始密钥、LAN key、allowlist 明文不进入展示模型；原生支持生成密钥（只在创建 sheet 一次性显示）、重命名、启用/停用/删除确认。模型/账户权限、限额、旋转/复制、账户组及 LAN/CORS/IP/TLS/mTLS 写设置仍通过完整原版页。
- 增加原生 API 脚本同源约束/重定向测试及工作台页面 edge-back UI 测试；必须等 Xcode CI 实际通过，不能只用 Tree-sitter 语法结果代表编译或测试通过。
- 工作台 UI 测试分为基础导航、会话搜索、用量口径与趋势、资源库分区、内置插件设置五项。独立启动的管理页用例等工作台状态徽章报告管理文档就绪后进入；带交互的摘要卡保留各子控件标识，纯指标按标题和数值合并朗读。用量切换以响应摘要的周期标题为准，不将选择器选中当成数据加载完成。

## 必须完成的功能等价矩阵

| 内置页面 | 迁移验收范围 | 当前状态 |
|---|---|---|
| Agents（仅服务端/远程能力允许） | 发现、排序、登录/断开、状态及服务端真实支持的操作；手机端不得伪造桌面 CLI/文件能力 | 已接入 `/api/agents/remote` 的只读远程客户端及主动报告设备；显示 Agent、设备、最近模型、用量与报告配置，搜索可本地过滤。原始 keyId、网络地址、报告 ID、远端账户名只做安全投影过滤；名称/模型/版本等文本有长度上限，调用数拒绝布尔/负数，列表最多 4096 callers/512 devices/128 agents per device，超限标记为不完整；不控制或登录远端。单元投影与 iOS 编译尚待 test-only CI，未做远程实例 UI/真机验收 |
| Providers | 全量预设/自定义端点、账户和认证、敏感字段边界、编辑/移除、模型与余额刷新、账户操作、模型限制/headers/高级策略 | 基础编辑与安全配置快照回填已实现；原生列表新增静态“当前用于”提示，仅投影 `current=true` 的 Agent 名称/组/模型，不提供切换入口。新增账户池只读摘要：仅显示是否有账户、保存的登录记录数、Key 总数/启用数/当前活动数、失效登录/暂时停用登录/Key/休息中 Key 的数量，以及固定白名单路由/亲和性模式；账户池徽章按宽度换行，辅助功能字号用单列；启用数含待命 Key，活动数仅计上游标记的首选 Key，不代表实时流量。按多登录记录、多 Key、失效/暂停登录、停用/休息中 Key 或摘要不完整筛选，与标题和“当前用于”搜索叠加，可一键清除。副标题不再从编辑字段拼接；账户身份、失效原因、Key ID/指纹、端点及 headers 不进入徽章或搜索，原编辑器所需快照不变。登录和 Key 各限 512 条，类型异常或活动标记与位置/启用状态矛盾时提示不完整；不增加请求或写操作。账户管理、OAuth、同步/余额/模型专项能力仍待做 |
| Routing | 实时 trace、候选/失败原因、过滤、游标/等待、测试与诊断 | 安全实时决策摘要和手动刷新；对已加载摘要按智能体、模型、供应商、种类、状态/序号进行本地搜索。搜索可叠加处理状态筛选（处理中、已结束的 2xx、已结束的 4xx/5xx、其他或无状态码），显示匹配条数并支持一键清除；状态码分组不代表最终成败，不额外读取取消或错误详情。已结束事件可显示总耗时、流式首个内容、排队、重试耗时（毫秒），筛选后可按任一计时降序排列并显示有记录的条数，同值或缺失保持最新优先，未记录的放最后；对筛选后该项有正值的样本按最近秩法显示 P50、P95，无样本时不显示分位数。只使用同一 `/api/gateway/trace` 快照，不增加请求或长轮询。未报告或零值不当作有效样本；异常计时单独剔除并提示不完整，保留合规的事件和其余计时。响应按既有序号/状态/布尔及文本边界校验，最多保留 4096 条；畸形或超量行不进入原生状态并显示不完整提示。局部 iOS 类型检查通过，模拟器待验收。原始候选/失败原因、游标、持久历史和诊断仍待做 |
| Routing groups / gallery | 分组编辑/匹配、plan/preview/draft/replay/history/restore、保存、发布/导入/社区能力及原限制 | Groups 原生只读摘要现显示安全长度组名、就绪状态、路由模式/亲和性、规则总数及意图/暂停/Agent/目录/时间/图片/含条件式的规则数量，另按 `where` 条目计数展示 Token、推理级别、Agent、子 Agent、文本。图片是规则自身的字段，不属于 `where`；条件比较符与字段按固定上游白名单校验，条件值不进入原生状态。徽章在窄屏自适应换行，辅助功能字号用单列。保留匹配模式/停用/嵌套计数和自动发现/隐藏/分类器布尔；成员标识、账户、密钥、匹配/规则正文、目录、sharing 和未知模式原值不保留，模式仅归入固定白名单或“自定义”。最多 256 组、数组计数上限 512，畸形/超量组跳过并标记不完整；支持本地组名/模式/状态搜索和全部/可用/需处理筛选，不增加请求。编辑、切换、发布/导入仍回退原版；`GET /api/groups` 是跨供应商/catalog 的宽读取，可能预热进程内缓存；未做 POST，完整 Xcode/模拟器待验收 |
| Gateway | 状态、caller keys、模型权限、account groups、端口/LAN/CORS/IP/TLS/mTLS等全部现有设置和确认 | Keys 与网络状态、创建（一次性显示）、重命名/启停/删除确认已实现；`GET /api/caller-keys` 只投影 key ID/name/masked/status、能力布尔，以及 scope 类型和数量。空模型白名单时账户限制会派生 provider 模型，故同时显示模型计数和账户条目计数、不存名称或身份；`-` 是 NoModels/NoMCP 哨兵，混用哨兵的畸形数组会被拒绝。scope 徽章以自适应网格换行，账户组只显示组数/成员条目数及完整性警告；原版密钥用量线偏好只显示隐藏/显示状态，不加载 usage/spend 明细。发放短期密钥和多类型模型能力以布尔徽章呈现；并发/会话限额、不排队、服务等级、独立脱敏和独立路由也只显示配置存在性徽章，不保存其数值或策略字符串。组名、ID、账户条目、限额数值均不保存。上游 GET 仍可能迁移 legacy key 并刷新远端账户名称，不能称绝对无副作用；原生端不额外调用 models/windows/diagnostics GET。权限、账户组编辑与网络设置仍待做 |
| Usage | 周期、统计图、请求明细/搜索、token/cache、quota、check-in、traffic/heatmap/recap/export/删除等服务器已有动作 | Admin 页保留严格数字聚合投影；现在可手动切换 today/7d/30d/all，每次只发该周期一次 GET，并验证返回周期与所选一致。新增从同一响应可选提取小时/日/周调用、输入/输出 token，以及缓存读取、5 分钟写入、1 小时写入趋势，只保留固定时间标签和计数，并分别校验调用、错误、token 与缓存分桶总和和汇总相符；摘要也显示重试后成功、取消、循环错误及缓存未知调用数，并验证各结果计数关系；缓存写入按 5 分钟与 1 小时 TTL 拆分，校验 1 小时写入不超过总写入。缓存命中率在本地按 `cache_read / (input + cache_read + cache_write - cache_unknown)` 计算，排除缓存未知的提示 token；分母为零显示「—」，仅真正的全命中或全未命中才显示 100.00% 或 0.00%。Token 总量与趋势默认按 `input + output` 统计，可切换为加入 `cache_read + cache_write`；两种口径都校验安全整数和分桶合计与周期摘要一致，不增加 API 请求。趋势共用总量比例堆叠输入/缓存与输出，点按时间段查看输入、输出及缓存计数；本地保存统计口径偏好，切换周期清除选中时段。概览仅保留白名单汇总数字，不保存精确时间戳、费用、身份、请求 ID、路径、正文或原始分组。「分时明细」复用已校验的小时/日/周趋势，不是逐请求日志；按原序或按调用、错误、所选口径 Token 稳定降序对照，可筛选错误、清除筛选、展开读写计数，无新请求或存储。基线 CI `51488823412` 因 ARM64 容量无 runner，0 步取消。分时逻辑与局部 iOS 类型检查本地通过，完整 Xcode/模拟器待验。「用量排行」复用同一周期响应，按供应商（仅已启用、未隐藏且有调用）或模型（可按供应商、主机等分组）对照调用或所选口径 Token，展开查看计数。相对条以当前榜首为基准，不是概览份额。仅显示响应序号和精确匹配的固定产品标签，单维最多 512 组；单维校验失败不影响另一维或概览。排行逻辑和局部 iOS 类型检查本地通过，隔离空实例 UI 用例待模拟器验证。「逐请求明细」仅在点开时同源 GET `/api/usage/requests?period=…&offset=…&limit=100`，按原版从新到旧手动分页，可刷新和重试；仅错误只筛选已加载行，用户取消不算失败。请求账本不与概览强制对账。桥前只投影经校验的时间、状态、固定结果、输入/输出及缓存读写计数和分页信息；不重复加推理及一小时写入，不传原始身份、凭据、正文或错误文本，不持久化。响应总数改变（含偏移被钳位）清空后重读；无快照游标，同总数下并发变化不能保证一致。重载、切换文档或关闭清除明细。局部 iOS 类型检查与合成逻辑验证通过，非 Xcode 或模拟器验收。全文及多维搜索、配额刷新、导出、清空和高级图表仍未迁移。[命中率验证记录](project-memory/logs/2026.md#mag-20261223-usage-hit--2026-12-23--usage-缓存命中率) |
| Masking | 规则/动作/白名单/路由/预览、记录和敏感值的授权展示 | Admin 页已改为 `GET /api/masking/summary?days=30` 的严格聚合白名单，仅显示请求、替换值、不同值、警告/未读取/拦截及恢复计数；values、placeholder、规则、agent/provider、时间分布、正文和原始响应均剔除。不提供 records/value/sent/preview/allow/import/clear 等读取或写入动作；新增 UI smoke 检查聚合卡片和系统边缘返回，待 CI |
| Sessions | 搜索、transcript/详情、进度、录制、导出/带走/恢复，以及删除/purge确认 | 管理列表改为 `GET /api/sessions/manage?limit=50`，首批最多 50 条；用户点击“加载更多”后才按 agent + offset 请求下一页，加载 generation/agent 失配拒绝、按 ID 去重，不自动请求 transcript；列表字段仍走 Sessions 白名单。新增可选 `GET /api/sessions/progress` 索引进度卡：严格 typed allowlist 只保留 indexing/files/done/bytes/read，拒绝错误类型、非有限/负数/越界计数和不可能的完成关系；接口失败或响应畸形只隐藏卡片，不影响会话列表。此 GET 在上游会执行 Codex catalog tidy / 读取会话索引，不能承诺绝不改内部状态。现有全文搜索（默认仅用户输入）、点按后读取正文、录制开关、删除/恢复/逐项永久清理和清除文本确认保留；导出/带走仍待做，进度与分页切片待 Xcode/CI 验收。 |
| Library | 全类别及项目作用域、MCP、skills、rules、memory、market、check/install/update、OAuth和能力受限情况 | Skills 严格元数据白名单（名称、类别、Agent 数量、手动/缺失/更新状态）；MCP 分区仅保留严格验证服务名、stdio/http/sse 类型、Agent 数量、本机/隐藏状态，不保留 command/args/env/URL/headers/OAuth/accounts/problems/工具列表，也无动作，拒绝行显示不完整警告。Rules 仅显示安全名称、Agent 数量和是否有文件匹配范围，不保留正文/路径模式/落盘路径/error 原文；Hooks 仅显示安全名称、标准事件类别或“自定义事件”和 Agent 数量，不保存 command/matcher/路径/运行错误/完整事件映射。Agent 发现区只显示名称/传输/计数/app-owned 摘要；Found Skills/Found Hooks 不保存来源/正文/命令/path。Subagents 仅显示安全名称、Agent/skills/MCP/tool 计数及模型/effort 配置布尔，不保留 prompt、description、工具名、skill/MCP 名称或路径；Library 的本机 Agents 区仅显示配置项数量和能力限制计数，不保留 Agent 名称、配置路径或共享资源名。Memory 仅显示记忆/状态/项目/建议数量与 digest 分发布尔，不保留任何记忆文本、ID、标签、来源、项目 key 或建议正文。Hooks、Found Hooks、MCP servers、Projects/Subagents、Plugins、Commands、Instructions 和 Environment 都是严格白名单/数量摘要。重名技能页只保留条目数、不同名称数、Agent 数和 same/manual 计数，分组页只保留分组/分配总数，二者都不留人名、技能名、正文、路径或 repo。Commands 仅显示合法名称、Agent 数量及 prompt/说明存在性布尔，不保留正文或 Taken 路径、不运行编辑。Instructions 仅显示共享正文存在、集合/Agent 数及启用数，不保留共享或 Agent 的任何文本、名称和文件路径。Plugins 仅显示安全名/版本、资源数量及状态布尔，不保留来源和检查详情。环境变量区仅显示经 token 分类后的非敏感名称、isSet 和 Agent 数；疑似敏感名只累计隐藏数，不保留名称或值。Memory 独立 GET 只投影数量，并可选读取 `/api/memory/stats?days=30`，验证最近30日响应后仅保留窗口天数、总新增/更新/清理/搜索/命中/返回数以及 active/candidates/used 当前计数；按日日期与明细仅在投影计算时短暂处理，不存入原生状态。正文、ID、标签、来源、项目 key 或建议内容均不保留。统计接口失败或格式不兼容不影响原数量摘要；该 GET 会读取上游记忆统计与记忆视图，不能承诺无内部读取/缓存行为。所有数据经同源 GET 后立即投影进入原生状态；不新增读取检查、正文或安装请求。其他分区仍安全回退原版。该 GET 沿用上游 Glance 协调语义，不保证绝无内部副作用；切片待 CI |
| Artifacts | 列表、预览/打开、分享/取消分享/owner link、删除确认 | `/api/artifacts` 严格白名单投影到专用 typed DTO：ID 匹配 26 位格式，日期可解析，版本号为正安全整数、文件数/大小为非负安全整数；原生详情只显示版本号、时间、文件数、大小和发布来源。列表可按全部制品/已公开/未公开筛选，与标题、ID、说明搜索叠加，显示匹配数/总数并一键清除。只根据当前已加载快照的 `isShared` 标记筛选，保持顺序，不额外请求、不改变分享状态，也不搜索版本来源、标签或链接。通过加载代次检查后只存 DTO 快照、清空通用响应；最多 4096 件、总计 8192 个版本、每件最多 512 版，刷新先清上一实例快照。标题/说明/标签为限长不可信纯文本，仅以 SwiftUI Text 呈现（不表示已脱敏）；所有 URL、分享/owner URL、实际文件名/路径、正文及未知嵌套值不入 DTO。分享、撤分享、一次性 owner-link 与全版本删除继续逐项确认；分享链接只在触发后临时显示于专用 sheet。**HTML 预览/打开未实现**：上游 viewer shell 可授权制品页面 runtime，sandbox CSP 不等于只读预览，页面能力可能触发写入、模型请求或文件功能。因此原生页不请求 `/a/...`、runtime API 或 `/api/open`，完整原版入口仍可用；新切片待 Xcode/CI 验收 |
| Plugins 管理 | 内置插件开关/options/schema/in-use保护、市场/安装/检查/更新/导入等本机既有约束 | 内置列表、确认开关、inUse 锁定、Broken 配置禁写及非敏感 schema 表单已实现；敏感/writeOnly/含 URL userinfo 字段跳过，schema 范围与 enum 校验。第三方扩展仍用原版。CI `50773413558` 中 97 XCTest 通过；UI smoke 唯一失败为旧测试要求空查询时被设计禁用的按钮 hittable，已改为校验其存在及 disabled。最新 test-only CI 待跑，插件表单专属 UI smoke 尚未跑到 |
| Magpie Web Settings | 每个内置设置字段、类型/校验/依赖/保存确认；不能与宿主 iOS Settings 混为一页 | 原生页保留 5 个既有显示/用量开关，并支持网页主题、对比度、强调色、语言和额度显示。额度显示读取 `quotaLeft`（`omitempty` 缺省按 `false`/已用），仅通过专用 `POST /api/settings/quota-left` 发送 `{on: Bool}`；不进入普通 `/api/settings` 全量 POST。上游将其用于 Usage 页各额度窗口、面板和菜单栏/托盘显示，并在值改变时更新托盘；不改变额度或额度读取策略。保存前重新读取设置并核对值、页面文档及代次，回执严格校验布尔；五项原有开关投影与外观语言流程不变，设备自身设置独立。网络、认证、隐私/遥测、录制、账号发现、自动更新等仍用原版。基线 test-only CI `51394808960` 因 macOS ARM64 无 runner、0 步取消，无测试结果或 IPA；本轮 XCTest/UI smoke 仍待 Xcode Runner。 |
| 动态插件页面 | 原生入口外壳可协调，第三方自定义 HTML/JS 原样隔离 WebView，保留其导航/权限围栏 | 必须持续保留 WebKit |

## 逐页交付门槛

1. 先建立 API capability/response contract 和实例隔离传输测试；远程版本不同或接口形态不兼容时，不静默送入不匹配页面。
2. 每个页面先逐项核对上游 API、payload、确认、错误及异步刷新；完成后才把该入口标成 native-ready。
3. 覆盖本机/远程实例、大字号、VoiceOver、深浅色、iOS 16 回退、Liquid Glass 运行时、错误/加载/空态、edge swipe-back 与手势冲突。
4. CI 必须完成 iOS 模拟器 XCTest、UI smoke 与设备目标编译，并检查测试摘要；IPA 归档/打包必须在用户明确选择后才执行，默认测试-only。代码未通过前不交付安装包。
5. 保持旧 Web 管理页面作为移植期间受控兼容路径，只有单页达到行为覆盖后才能替换该内置入口。最后只允许动态插件页面继续使用 WebKit。

## 参考基线

- 项目：`Zerolost/magpie-ios` iOS full native target，分支 `ui/workbench-navigation`。
- 上游业务 API：锁定 `UPSTREAM_SHA`；以该版本 `internal/gui` handler 与 `assets` 页面作为行为基线。
- Liquid Glass：`Native/NativePalette.swift`；原生导航/入口：`Native/NativeRootView.swift`；新原型：`Native/NativeAdminPages.swift`。
- 本文记录实现范围，不声称未覆盖功能或测试已验收。
