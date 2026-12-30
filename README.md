# Codex Dual Pet · 大肥鱼、白龙与哈基米

在 Windows 桌面上查看 Codex 任务状态、剩余额度或 API 余额。默认角色是大肥鱼，支持 13 款形象和 8 种动作。本地版哈基米有 9 款形象，包含可自选待机姿势的基米奈 Q 版和标准版。导入白龙素材后，可以在同一面板切换三个角色。切换角色会保留账户、用量和位置设置。

本项目基于 [yzcjdxmx/codex-balance-pet](https://github.com/yzcjdxmx/codex-balance-pet) 独立维护，保留上游的 [MIT 许可和署名](LICENSE)。白龙动画、台词和自定义立绘由用户在本机提供。

[安装步骤](#快速开始) · [哈基米](#可选的哈基米角色) · [导入白龙](#可选的白龙角色) · [隐私与本地数据](#隐私与本地数据)

<p>
  <img src="docs/preview/fish-panel.png" width="300" alt="按缩略图选择大肥鱼形象">
  <img src="docs/preview/fish-actions.png" width="300" alt="大肥鱼动作点播面板">
</p>

<p>
  <img src="docs/preview/hajimi-panel.png" width="300" alt="哈基米的九款形象">
  <img src="docs/preview/hajimi-actions.png" width="300" alt="原版哈基米的八个动作">
</p>

以下示例使用模拟数据。

<p>
  <img src="docs/preview/quota.png" width="170" alt="官方额度模式">
  <img src="docs/preview/idle.png" width="170" alt="API 余额 + 心情">
  <img src="docs/preview/talking.png" width="170" alt="点击冒一句台词">
  <img src="docs/preview/blink.png" width="170" alt="真实闭眼帧">
</p>

<p>
  <img src="docs/preview/working.gif" width="170" alt="跑任务时的四帧写字动画">
  <img src="docs/preview/low.png" width="170" alt="余额低于阈值变橙点 + 难过脸">
  <img src="docs/preview/stats.png" width="170" alt="用量行">
  <img src="docs/preview/error.png" width="170" alt="查询失败">
</p>

> PowerShell 负责 Windows 透明窗口与动画，Node 负责账户查询。任务状态优先使用 Windows 自带的 SQLite 异步只读查询，不可用时自动改用 Node。无需手动编译。

---

## ✨ 能做什么

右键桌宠，选择第一项 **「桌宠面板」**。右键菜单优先避开角色，子菜单展开后也会保持在桌宠上方。面板开在桌宠旁边，可以拖动顶部调整位置，点击右上角 × 关闭。面板和原来的右键菜单共用设置，选择后立即生效。

| 页面 | 可以做什么 |
|---|---|
| 形象 | 切换角色，按缩略图选择待机形象，或让桌宠随机换一款。大肥鱼可以单独设置每款形象的单击动作，白龙可以开启智能表情。 |
| 动作 | 连续点播动作，面板保持打开。白龙动作分为互动、待机和工作三组。点播不会发起额度查询，也不会改变真实任务状态。 |
| 设置 | 分别调整角色和额度牌的大小，开关用量显示、不抢焦点、全屏自动隐藏和额度恢复提醒。 |

面板在首次打开时加载控件，按需读取本地缩略图。关闭后释放缩略图。开启全屏自动隐藏后，桌宠隐藏时也会关闭面板。退出全屏后只恢复桌宠。切换角色或播放动作会保留正在显示的详情和额度提醒。

- **实时余额 / 额度**。默认 30 秒后台刷新。DeepSeek 等 API 账号显示金额，官方 ChatGPT 账号显示 Codex 的 5 小时及每周剩余百分比。牌子左侧圆点 **🟢 正常 / 🟠 余额或额度偏低 / 🔴 查询失败**。
- **断网后安静重试**。连续查询失败时只弹一次提示。默认在 30 秒后重试，再次失败则依次等 1、2、4、5 分钟，之后每 5 分钟重试。成功后恢复正常刷新。点桌宠或右键「立即刷新余额」可以提前再查一次。
- **任务写字动画**。检测到运行中的 Codex 任务后，桌宠循环复用四帧写字动画，每帧 160 毫秒。额度牌或气泡变化时重新绘制，任务结束或中止后恢复所选形象。多个任务和子 Agent 会一起判断，查询余额本身不会触发写字。
- **等你回答时抬头**。Codex 发来问题卡片时，桌宠停笔，在头旁显示问号。答完后，如果任务还在继续，它会接着写字。连接到同一个本地 Codex 共享服务时，等待人工审批也会显示问号。仅提供会话记录的桌面端能识别问题卡片，无法从记录中识别原生审批弹窗。
- **拖动与记忆**。拖动角色或额度牌可记住位置。慢慢拖动也能识别，轻微手抖仍算单击。拖动期间到期的自动刷新会在松手后补一次。启动、松手或更换屏幕后，如果屏幕内只剩透明边缘或不足以拖回的小块，桌宠会移到最近屏幕的右下角。右键「回到右下角」可将它送回主屏。
- **大小可分别调节**。右键「桌宠设置 → 角色大小」或「额度牌大小」，可分别选择 70%、85%、100%、120%。默认均为 100%。切换时保留底部中心位置，重启后记住两项设置。
- **全屏自动隐藏**。在「桌宠设置」中开启。每 2 秒检查当前前台窗口的内容区是否覆盖桌宠所在的屏幕。隐藏期间暂停动画，继续刷新额度。退出全屏后自动恢复，也能单击系统托盘里的桌宠图标提前恢复。默认关闭。
- **点额度牌看详情**。单击脚下的额度牌，可以查看余额、额度重置倒计时和上次成功更新时间。刷新失败时，气泡会标明原因。
- **额度快用完时提醒**。Codex 剩余额度首次低于 10% 时弹出气泡。按原始百分比判断，剩余 9.9% 会提醒，恰好 10% 时不会。同一额度周期只提醒一次，重启桌宠后也会记住。
- **额度恢复提醒**。可在「桌宠设置」中开启。低额度提醒后，同一账号的同一额度窗口经成功查询确认恢复到 10% 或以上时提醒一次。全屏隐藏、等待用户回答、拖动或正在显示台词和详情时暂缓，到下一次成功刷新时重新核对。默认关闭。
- **意外退出后恢复一次**：桌面端和插件服务仍运行时，桌宠意外退出会自动重启一次。右键退出或通过插件关闭后，桌宠会保持关闭，直到手动启动或重新打开桌面端
- **不抢焦点**：默认开启，点击和拖动时保留当前窗口的输入焦点；右键「不抢焦点」可关闭，选择会被记住
- **点击互动**。单击角色时说一句台词并刷新。已有账户数据时，常规后台刷新以蓝色圆点提示，保留当前台词、低额度或失败标记。
- **桌宠角色**。右键「桌宠角色」选择本机已安装的角色。各角色共用同一套额度、用量、任务状态和位置，分别记住上次选用的形象。
- **大肥鱼形象**。右键「大肥鱼形象」，按缩略图和名称直接选择 13 款形象中的任意一款。当前形象旁有勾选标记。任务中或余额偏低时会先预览 3 秒，再恢复状态提示。
- **大肥鱼动作**。右键「大肥鱼动作」点播约 3.6 秒。吐泡泡、送你小心心、星光闪闪和困意来袭会保留所选形象。开心点赞、歪头思考、趴下小睡和奋笔疾书会临时切换到专用立绘或写字动画。点播不会触发查询，也不会改变真实任务状态。
- **为每个形象指定单击动作**。先选好形象，再打开「大肥鱼动作 → 单击动作」，选择一项动作、随机动作或原版问候。例如给「02 抱紧小鲸」配上「送你小心心」，给「11 埋头写字」配上「奋笔疾书」。单击角色时仍会刷新一次余额，单击额度牌仍显示详情。切换角色和重启后都会保留选择。
- **表情**：开心（点赞）、难过（担心脸）、打盹（蜷着睡）有独立素材；余额低于阈值自动切难过。已观察到的主任务确认完成后，桌宠会点赞两秒
- **右键菜单**包含桌宠角色、桌宠设置、余额和用量详情、手动刷新、打招呼、切换形象、不抢焦点、回到右下角和退出。
- **不吃鼠标**：透明区域不挡点击，能直接点到下面的窗口
- **随 Codex 启停**：Codex 启动时插件把桌宠无窗口拉起；Codex 进程消失 15 秒后自动关闭；同时只允许一个实例
- **余额记录**：默认每 30 分钟把金额余额追加一行到 `pet\data\balance-log.csv`（正常退出时补一行），配合 `tools\余额报告.ps1` 生成消耗表格 + 曲线图
- **用量行**（右键开关）：多显示一行「用量 58.8M｜缓存 99%｜12.3k tok/s｜¥1.5/h」。闲置时仍保留 `0 tok/s`；额度文字按实际字体高度排版，刷新期间保留上一次同账户的额度
- **对话里也能用**：`balance` MCP 提供 `get_balance` / `balance_alert`，`balance_pet` MCP 提供 `pet`（start / stop / restart / status）

## 快速开始

**环境要求**

| 项 | 要求 |
|---|---|
| 系统 | Windows 10 / 11 |
| PowerShell | PowerShell 7（`pwsh`）；查询子进程使用的接口不支持 Windows PowerShell 5.1 |
| Node | 支持 `node:sqlite` 的 Node 运行时；脚本优先寻找 Codex 自带运行时 |
| Codex | Codex 桌面版或 CLI，并且已经登录（读的是它自己的配置与凭据） |

### 通过插件随 Codex 启动

1. 在本仓库的 **Code → Download ZIP** 下载并完整解压。打开包含 `pet`、`plugin`、`tools` 的目录。如已有桌宠在运行，先右键选择「退出」，尤其是从其他文件夹启动的副本。
2. 在这个目录打开终端，执行下面的安装命令。安装器会先检查插件清单和桌宠文件。遇到缺失文件时，请重新完整解压，保留名称以点开头的文件及目录。

   ```powershell
   pwsh -NoProfile -File .\tools\install.ps1
   ```

3. 在 Codex 插件市场添加本地市场 `%USERPROFILE%\.codex\local-marketplaces\balance`，安装或更新「实时余额」插件。桌宠与插件共用当前 Codex 的服务商配置。插件启用后可在对话中询问「余额多少」。

安装副本位于 `%USERPROFILE%\.codex\pets\balance-pet`。启动 Codex 后可双击该目录中的 `启动余额桌宠.vbs` 手动唤起。请避免同时运行源码目录和安装目录的副本。

### 仅运行桌宠

已登录 Codex CLI、未打开桌面客户端时，在解压根目录运行下面的命令。`-DisableWatchdog` 允许在桌面客户端退出后继续运行。右键「退出」可关闭桌宠。

```powershell
pwsh -NoProfile -File .\pet\balance-pet.ps1 -DisableWatchdog
```

自定义配置目录：`pwsh -NoProfile -File tools\install.ps1 -CodexHome "D:\CodexHome"`。安装器会把所选目录传给启动进程；以后从自定义目录运行时，也请设置 `CODEX_HOME`。只复制文件、不重启桌宠可加 `-NoRestart`，更新会保留位置、形象选择和已有余额记录。

## 隐私与本地数据

- 账户查询读取本机 Codex 配置，通过已配置服务商或 Codex 的接口获取余额或额度。使用对话插件查询时，结果会返回当前会话。
- 桌宠在本机读取任务和用量事件。运行目录中的 `pet-state.json` 和 `data` 保存偏好、提醒和余额记录。`%TEMP%\balance-pet-status.json` 及运行日志可能包含账户和设备信息，请勿随反馈或发布包上传。
- 手动启动时加 `-NoBalanceLog` 可在本次运行停止读取和追加金额 CSV，同时隐藏基于历史的小时估算。已有文件保留。此参数不会关闭额度或余额查询。

## 可选的哈基米角色

右键桌宠，打开「桌宠面板 → 哈基米」。工作时更换形象会先预览 3 秒，再恢复任务状态。

### 基米奈 Q 版与标准版

在「形象」页最后两张角色卡选择基米奈 Q 版或标准版。打开「动作」，可按日常、工作、互动三组挑选立绘。Q 版有 33 张，标准版有 32 张。

- **点播一次**会临时显示选中的姿势，约 3.6 秒后恢复。
- **设为待机**后点击一张图，即可将它设为当前形象的待机姿势。选择后会切回点播模式。两款分别记忆，重启后仍保留。
- 想恢复初始姿势，可以在「日常」里点「设为待机」，再选「默认站姿」。工作、等待回复、完成和拖动会临时显示对应姿势。

<img src="docs/preview/jiminai-actions.png" width="300" alt="把基米奈 Q 版的画画姿势设为待机">

### 原有七款形象

原版哈基米、糖猫玩偶、星猫娘、炫彩、公公、丞相和陛下继续沿用原有菜单。

「动作」页可以点播开心、抱大肥鱼、趴着睡、敲电脑、拎起来、伸爪爪、倒挂和吓一跳。原版与糖猫玩偶各有一套动作图。其余五款为单张立绘，工作时保留造型并显示「工作中」，点播时临时使用原版姿势，约 3.6 秒后恢复。点播不会触发额度查询。

[哈基米素材包](pet/assets/hajimi/) 在本机包含 89 张透明 PNG、来源说明与许可文件。安装脚本仅复制已知文件，未放置素材时自动隐藏角色。运行时按需加载图片，切换到其他角色时释放哈基米的桌面图像缓存。

## 可选的白龙角色

已经导入过动画的电脑直接右键选择「桌宠角色 → 白龙」。白龙模式下，右键「白龙动作」可点播 15 个互动、6 个待机和 5 个工作动作。单击角色会互动并刷新额度，点额度牌看详情。拖动、落地和查额度另有 3 段动画。

装有待机立绘时，右键「白龙形象」可选「开心抱心」「阿巴发呆」「气鼓鼓」「星星眼」，也能随时切回「原版动态」。四款立绘仅替换待机姿势。工作中切换会短暂预览 3 秒，随后恢复工作动作。任务、拖动和互动结束后，会自动回到选中的立绘。

右键「白龙形象 → 智能表情」可让白龙随状态切换立绘，默认关闭。任务完成时显示「开心抱心」，长时间没有互动时显示「阿巴发呆」，低余额或低额度时显示「气鼓鼓」，确认额度恢复且没有其他低额度窗口时显示「星星眼」。完成和恢复的表情持续约 5 秒，工作、等待、拖动和手动动作优先。自动表情保留原来的待机选择，重新手选立绘或原版动态会关闭智能表情。静态待机时，动画计时器从 75 毫秒放慢到 500 毫秒，开始交互或工作后恢复。

桌宠从 `%LOCALAPPDATA%\CodexBalancePet\Bailong-v1\looks` 加载透明 PNG。四个文件依次为 `happy.png`、`daze.png`、`puff.png` 和 `star.png`。重启桌宠后即可选择已放入的形象。未放入立绘时，原有动画仍可正常使用。

导入时会先验证素材并生成临时缓存，完成后再替换旧动画。更新前请退出桌宠并留出一份额外缓存的磁盘空间。已有的 `looks` 文件夹会保留。

开始工作时白龙接收任务，随后轮换工作动作。需要你回答时显示问号，主任务完成后庆祝。待机时偶尔翻绘本或玩掌机。桌宠保持在你拖到的位置。白龙原程序的自动移动、对话、历史、音效、吸边和托盘没有接入。请勿同时开启两套自启动。

在新电脑上，准备可信的白龙 0.5.1 Windows 透明 WebM 整包，退出桌宠后从项目根目录运行以下命令，将示例路径换成本机目录。

```powershell
pwsh -NoProfile -File tools\import-bailong.ps1 -Source "D:\BailongPet"
```

导入器仅在转换时调用原包的 `tools\ffmpeg.exe`，从 35 段中选取 29 段固定位置的动作。动画按原时长、320 × 320、每秒 12 帧缓存到 `%LOCALAPPDATA%\CodexBalancePet\Bailong-v1`，约占 278 MiB。桌宠只打开当前动作，切回大肥鱼时释放资源。没有有效缓存时保留大肥鱼。播放出错会自动切回大肥鱼。

白龙素材和台词仅在本机导入，不随代码分发。请遵循原包 `ASSETS.md`，不要把缓存加入仓库或发布包。

## 📁 仓库结构

```
codex-dual-pet\
├── pet\                        桌宠本体
│   ├── balance-pet.ps1           主程序：窗口、动画、菜单、刷新循环
│   ├── pet-panel.ps1             桌宠面板及菜单联动
│   ├── PetPanel.cs               WinForms 面板绘制和点击处理
│   ├── panel-art.ps1             形象和动作缩略图
│   ├── fish.ps1                  大肥鱼形象菜单、动作播放和单击偏好
│   ├── fish-effects.ps1          大肥鱼的气泡、爱心、星光和月牙动画
│   ├── bailong.ps1               本地白龙动画播放和动作调度
│   ├── hajimi.ps1                哈基米形象、动作与状态切换
│   ├── account-client.ps1        调 Node 查询模块 + 把结果转成显示文本
│   ├── usage-reader.ps1          读 Codex 会话日志，算 token 用量与速度
│   ├── rollout-files.ps1         任务和用量共用的会话文件列表
│   ├── task-activity.ps1         任务活动指示（正在干活 / 空闲）
│   ├── TaskStore.cs              在桌宠进程内异步只读查询任务状态
│   ├── task-activity-store.mjs   Node 兼容查询
│   ├── pet-host.ps1              常驻 MCP 服务：被插件拉起，顺带提供 pet 工具
│   ├── winless-launch.ps1        无控制台启动器（CreateProcess + CREATE_NO_WINDOW）
│   ├── window-interaction.ps1    窗口与右键菜单的不抢焦点行为
│   ├── start-pet.ps1 / 启动余额桌宠.vbs   无窗口手动启动入口（另保留 .cmd）
│   └── assets\                   立绘 PNG 与四帧写字图集 pet-working-atlas-v1.png
├── plugin\                     Codex 插件
│   ├── .agents\plugins\marketplace.json     本地插件市场定义
│   └── plugins\balance\
│       ├── .codex-plugin\plugin.json        插件清单（名称、图标、默认提问）
│       ├── .mcp.json                        balance MCP 服务定义（install 时补上 balance_pet）
│       ├── server.mjs                       MCP 服务：get_balance / balance_alert
│       ├── account.mjs                      余额查询核心（桌宠与插件共用同一份逻辑）
│       └── skills\balance\SKILL.md          教 AI 怎么用这些工具的技能文件
├── tools\
│   ├── import-bailong.ps1       从本机白龙透明 WebM 包导入动画
│   ├── install.ps1              安装 / 更新（幂等）
│   ├── 余额报告.ps1             余额日志 -> 消耗表格 + PNG 曲线图
│   ├── extract-stickers.ps1     从离线网页抓素材图
│   └── prepare-pet-art.ps1      抠白底 / 去水印 / 裁边 / 缩放成 320x400
├── docs\preview\               README 用的效果截图
├── tests\                      任务生命周期与安装路径测试
└── LICENSE
```

## 💰 余额 / 额度是从哪来的

桌宠不做任何猜测，每次刷新都重新读一遍 `~/.codex/config.toml` 的顶层 `model_provider` 与当前认证。

每次后台刷新只启动一次账户查询进程。它先回报当前账户，再查询余额或额度。检测到账户切换时，桌宠会先清除上一账户的额度和相关气泡。普通问候不受影响。桌宠复用已找到的 Codex 命令行程序路径，安装目录变化、文件丢失或缓存到期后重新检查。桌面进程识别会排除查询用的命令行程序。

| 账号类型 | 数据来源 | 显示 |
|---|---|---|
| 官方 ChatGPT 登录 | Codex 的 `account/rateLimits/read`（不调用模型推理，不消耗额度） | 5 小时 / 每周剩余百分比 + 北京时间重置时间 |
| DeepSeek API | `GET /user/balance` | ¥ 金额 |
| 其他 API 平台 | 需要显式设 `BALANCE_URL` 指向兼容的余额接口 | 该接口返回的金额 |

- 没有显式配置 `model_provider` 时按官方 OpenAI 处理，不会误选残留的 `custom` 段
- 凭据只在 Node 进程里读，脚本之间不互相传；启动器里连 stderr 都不回显，避免第三方报错带出密钥
- 已设置的低余额阈值只对**同一币种**的金额生效，不会套到官方额度百分比上
- 官方额度百分比**不会**写进金额日志，避免把两种口径混在一起

桌宠先显示窗口，再分批读取会话记录。每 2 秒检查一次任务状态，每 5 秒更新一次用量，两者共用一次目录扫描。补读时会优先处理已经同步的会话里新增的任务，拖动时会暂停额外的补读。历史记录较多时，启动后的用量数字会逐步补齐。

打开「用量详情」后，气泡每 5 秒随用量更新一次，即使已隐藏牌子上的用量行也会更新。用量牌和详情均按最近 60 秒的输出量显示平均速度，识别 UTC 和带时区偏移的时间戳。读取超长日志时分段扫描，跳过无关内容，只在需要解析事件时读取整行。

用量统计在内存中保留当前会话和最近两个主会话的读取进度。切回时会检查文件是否被替换或截短，正常追加的记录只需接着读。去重记录过大的会话在切走后不保留，退出桌宠后缓存也会释放。

任务状态只读 Codex 的任务数据库与会话日志事件。进程内查询使用系统的 `winsqlite3.dll`，不需要额外的常驻进程。遇到数据库临时锁定时，继续根据会话日志判断任务状态，并在下一轮重试。数据库及其写入日志有变化时会重新查询，并定期核对。桌宠状态在有变化时更新，平稳时约每 15 秒更新一次。插件每秒检查桌宠是否仍在运行，复用已验证的进程句柄，进程退出、守护状态变化或满 30 秒时重新核对。

## 🎨 换形象 / 加形象

形象就是 `pet\assets\` 里的 PNG，**加形象不用改代码**——把处理好的图命名成 `pet-look-13.png` 丢进去，重启后即可在「大肥鱼形象」菜单中选择。

| 文件名 | 作用 |
|---|---|
| `pet-base.png` | 默认形象 |
| `pet-look-01.png` … `pet-look-12.png` | 独立待机形象，右键「大肥鱼形象」按缩略图选择 |
| `pet-happy.png` / `pet-sad.png` / `pet-sleepy.png` | 对应心情用真图换脸 |
| `pet-working-atlas-v1.png` | 透明背景的 2×2 四帧写字图集，按行从左到右播放 |
| `pet-normal.png` / `pet-blink.png` | 默认形象的配套睁眼 / 闭眼帧，眨眼直接切图，不再压扁身体 |
| `pet-look-13-normal.png` / `pet-look-13-blink.png`（可选） | 自定义形象的配套表情帧，菜单只显示主形象。缺少闭眼帧时保留当前形象 |

从网上下到的表情包变成可用立绘：

```powershell
# 1) 从离线保存的网页里提图并下载（自动带 Referer 绕防盗链）
pwsh -NoProfile -File tools\extract-stickers.ps1 -Html "页面.html" -OutDir "素材\某某表情包" -Limit 40

# 2) 抠底 -> 去水印/气泡（只保留主体连通块）-> 裁边 -> 等比放进 320x400
pwsh -NoProfile -File tools\prepare-pet-art.ps1 -Source "素材\...\raw-025.jpg" -Name base -RemoveBackground
```

## ⚙️ 参数与用法

```powershell
pwsh -NoProfile -File pet\balance-pet.ps1
pwsh -NoProfile -File pet\balance-pet.ps1 -RefreshSeconds 60    # 刷新间隔（默认 30 秒）
pwsh -NoProfile -File pet\balance-pet.ps1 -Preview              # 只渲染合成图，不开窗口
pwsh -NoProfile -File pet\balance-pet.ps1 -Headless             # 只查一次余额，看结果
```

`-IdleSleepSeconds` 控制白龙智能表情等待多少秒后进入「阿巴发呆」，默认为 150 秒。大肥鱼的待机形象不受影响。

看消耗报告：

```powershell
pwsh -NoProfile -File tools\余额报告.ps1            # 全部记录
pwsh -NoProfile -File tools\余额报告.ps1 -Days 1    # 只看最近一天
```

输出区间消耗、逐小时消耗，以及一张 PNG 曲线图（默认写到 `docs\reports\`）。

以下测试使用隔离数据，无需实际账户凭据。窗口和启动器测试会短暂运行测试窗口。

```powershell
pwsh -NoProfile -File tests\bailong-import.test.ps1
pwsh -NoProfile -File tests\task-activity.test.ps1
pwsh -NoProfile -File tests\rollout-backlog.test.ps1
pwsh -NoProfile -File tests\usage-cache.test.ps1
pwsh -NoProfile -File tests\pet-recovery.test.ps1
pwsh -NoProfile -File tests\task-store-poll.test.ps1
pwsh -NoProfile -File tests\task-store-native.test.ps1
pwsh -NoProfile -File tests\drag-refresh.test.ps1
pwsh -NoProfile -File tests\wait-status.test.ps1
pwsh -NoProfile -File tests\quota-retry.test.ps1
pwsh -NoProfile -File tests\quota-events.test.ps1
pwsh -NoProfile -File tests\pet-discovery.test.ps1
node --test tests\account-stream.test.mjs
pwsh -NoProfile -File tests\pet-status.test.ps1
pwsh -NoProfile -File tests\install.test.ps1
pwsh -NoProfile -File tests\window-interaction.test.ps1
pwsh -NoProfile -File tests\sprite-frames.test.ps1
pwsh -NoProfile -File tests\fish-menu.test.ps1
pwsh -NoProfile -File tests\hajimi.test.ps1
pwsh -NoProfile -File tests\pet-panel.test.ps1
pwsh -NoProfile -File tests\launcher.test.ps1
```

安装本地动画缓存后，还可运行两项白龙测试。

```powershell
pwsh -NoProfile -File tests\bailong-cache.test.ps1
pwsh -NoProfile -File tests\bailong-player.test.ps1
```

## ❓ 常见问题

**桌宠没出现？**
先确认桌面端仍在运行。如果只用 CLI，请参考「仅运行桌宠」。有其他副本时先右键退出，再从目标目录启动。可在本机检查 `%TEMP%\balance-pet-status.json` 中的进程号、脚本路径和最近一次错误。

**牌子上是「查询失败」？**
右键「账户余额 / 额度详情」看具体原因。API 账号检查当前服务商的凭据和余额接口配置；官方账号检查 Codex 是否登录、原生程序是否可用。

**余额一直是 0 或显示别的账户？**
在 `~/.codex/config.toml` 里显式设 `model_provider`，或者给该 provider 设 `BALANCE_URL`。没设 provider 时会按官方 OpenAI 处理。

**如何暂停金额记录？**

退出桌宠后执行 `pwsh -NoProfile -File .\pet\balance-pet.ps1 -NoBalanceLog`。官方额度模式本身不会写金额 CSV。

**立绘文件被占用，改不了？**

右键退出桌宠，关闭占用图片的编辑器，替换后重新启动即可。

## ⚖️ 素材来源与版权

- **代码**：MIT，见 [LICENSE](LICENSE)
- **大肥鱼立绘**来自网上流传的 DeepSeek 表情包（知乎帖《想求一些 DeepSeek 表情包？》里的图片），经抠底加工，**非官方素材**，版权属于原作者。这里只作为示例形象随仓库提供；**若权利人提出异议，会立刻删除并换成占位图**。你也可以完全替换成自己的图（见上面「换形象」）。
- **写字动画**：四帧图集参考同一角色形象生成，属于本项目的非官方示例素材。
- **眨眼帧**：`pet-blink.png` 沿用原默认立绘的闭眼表情；配套的 `pet-normal.png` 用 ImageGen 内置工具生成后缩放为 320×400，提示词为「只将默认立绘的闭眼改成蓝色睁眼，保持人物、姿势、服饰、构图与透明背景一致」。这两帧只用于默认形象。
- 本项目是个人作品，与 OpenAI、DeepSeek 均无关联，未获得其背书；「Codex」「ChatGPT」「DeepSeek」等名称与标识归各自权利人所有。
- 白龙原包的 `ASSETS.md` 未额外授予美术素材再分发许可。仓库仅包含导入工具和播放逻辑。
- 哈基米的素材来自 [HachiPet](https://github.com/Hajimi0721owo/HachiPet)、[Antigravity Gemini Pet](https://github.com/TEEMO-94/Antigravity-Gemini-Pet) 和 [Jiminai Pet](https://github.com/Lin-xcang/jiminai-pet)。HachiPet 原版、糖猫玩偶和基米奈美术按 CC BY-NC-SA 4.0 使用。完整署名、文件映射及不同素材的许可见[哈基米素材说明](pet/assets/hajimi/README.md)。

## 📄 License

[MIT](LICENSE) © 2026 yzcjdxmx

---

## English

**Codex Dual Pet** is a Windows desktop companion based on [Codex Balance Pet](https://github.com/yzcjdxmx/codex-balance-pet). It displays Codex task activity, usage and remaining quota or API balance. It includes a fish character with 13 appearances. Hajimi has nine appearances. The Jiminai chibi and standard sets include 33 and 32 poses with independent idle preferences. Bailong requires a local art pack. See the [artwork credits and licenses](pet/assets/hajimi/README.md) for Hajimi.

Download and extract this repository, then run `pwsh -NoProfile -File .\tools\install.ps1` from its root. Enable the local balance plugin in Codex. To run without the desktop client, use `pwsh -NoProfile -File .\pet\balance-pet.ps1 -DisableWatchdog`. PowerShell 7, a Node runtime with `node:sqlite` and a configured Codex account are required.
