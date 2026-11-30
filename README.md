# sorter

Zig 版文件分类器，常用于将blender的渲染结果分类到不同的文件夹中。核心逻辑位于 `sorter/` 下，作为库供 UI 和 CLI 共用；`ui/` 是基于 dvui 的桌面界面。

![preset](docs/preset.png)
![run](docs/run.png)


## 功能

- 扫描工作目录，按文件名中的编号把文件移动到不同子目录
- 规则区间为闭区间，多个规则重叠时第一条匹配的规则生效
- 轮询监听（默认 1 秒），也可以只扫描一次
- 实验性的事件监听：Linux 使用 inotify，Windows 使用 `ReadDirectoryChangesW`，并带兜底扫描和自动回退轮询
- 预设管理：创建、读取、更新、重命名、删除、列出预设
- 预设默认保存在用户配置目录，支持环境变量覆盖

## 配置格式

与原来的 Go 配置兼容，`config` 数组也可以写成 `rules`：

```json
{
  "work_dir": "in",
  "save_dir": "out",
  "extra_save_dirs": ["out-b", "out-c"],
  "prefix": "nv20",
  "suffix": ".png",
  "config": [
    { "directory": "攻击", "start": 0, "end": 10 },
    { "directory": "死亡", "start": 11, "end": 20 }
  ]
}
```

`save_dir` 是第一个输出目录，也是默认输出目录；`extra_save_dirs` 可选，用来保存额外的输出目录。旧配置没有这个数组时仍然只有一个输出目录。

文件名匹配规则：

1. 以 `prefix` 开头；
2. 紧接着是一段 ASCII 数字；
3. 如果 `suffix` 非空，文件名必须以 `suffix` 结尾；
4. 数字落在某条规则的 `[start, end]` 内；
5. 移动到 `<当前输出目录>/<directory>/<原文件名>`。

`save_dir` 默认会被使用；在 UI 运行页可以切换到 `extra_save_dirs` 中的任意目录。CLI 仍使用默认的 `save_dir`。

例如 `nv20012.png` 会匹配数字 `12`。原来的 Go 代码读取了 `suffix` 但没使用，本实现按配置意图真正启用了它。

规则里的 `Start` / `End`（首字母大写）也能读取，用来兼容原有配置文件；写回时统一使用小写 `start` / `end`。

## 预设

预设就是一份命名后的配置文件，保存为：

```
<preset-dir>/<name>.json
```

默认预设目录：

| 平台 | 目录 |
| --- | --- |
| Linux/BSD | `$XDG_CONFIG_HOME/sorter/presets`，否则 `~/.config/sorter/presets` |
| macOS | `~/Library/Application Support/sorter/presets` |
| Windows | `%APPDATA%\sorter\presets`，否则 `%LOCALAPPDATA%\sorter\presets` 或 `%USERPROFILE%\AppData\Roaming\sorter\presets` |

设置 `SORTER_PRESET_DIR` 可以覆盖默认目录，测试和开发时很方便。

预设名允许中文和空格，但不能包含路径分隔符、控制字符、`:`、`*`、`?` 等平台保留字符，也不能是隐藏文件名（`.` 开头）。传入 `foo.json` 会自动规范成 `foo`。

## 库用法

`build.zig` 已经把 `sorter` 模块暴露给 UI 和 CLI。UI 接入时可从 `dvui.App.main_init` 取得 `io`、`gpa` 和 `environ_map`。常用 API：

```zig
const sorter = @import("sorter");

// 从 JSON 读取配置
var config = try sorter.Config.load(allocator, io, "config.json");
defer config.deinit();

// 只扫描一次
const stats = try sorter.sortOnce(allocator, io, &config, .{});
std.log.info("moved {d} files", .{stats.moved});

// 持续监听（阻塞，建议放在工作线程）
// 默认仍是每秒轮询；事件监听目前是实验性功能。
var stop = std.atomic.Value(bool).init(false);
_ = try sorter.watch(allocator, io, &config, .{
    .mode = .poll, // 改成 .events 可启用事件监听
    .interval = sorter.default_interval,
    .stop = &stop,
});
```

监听时可以通过 `SortObserver` 拿到移动/失败事件，路径只在回调期间有效：

```zig
const observer: sorter.SortObserver = .{
    .context = ctx,
    .callback = onEvent,
};
```

预设管理。新建配置也可以直接调用 `Config.fromSpec`，适合 UI 表单：

```zig
var draft = try sorter.Config.fromSpec(allocator, .{
    .work_dir = "in",
    .save_dir = "out",
    .prefix = "nv20",
    .suffix = ".png",
    .rules = &.{
        .{ .directory = "攻击", .start = 0, .end = 10 },
    },
});
defer draft.deinit();

var store = try sorter.PresetStore.initDefault(allocator, io, init.environ_map);
defer store.deinit();

// 创建（已存在时返回 error.PresetAlreadyExists）
try store.create("默认预设", &config);

// 更新（存在则覆盖）
try store.save("默认预设", &config);

// 读取
var loaded = try store.load("默认预设");
defer loaded.deinit();

// 列出（调用方负责释放）
const names = try store.list(allocator);
defer sorter.PresetStore.freeNames(allocator, names);

// 重命名、删除
try store.rename("默认预设", "正式");
try store.delete("正式");
```

也可以直接指定预设目录：`PresetStore.init(allocator, io, "/path/to/presets")`。

## CLI

没有 UI 时可以用 CLI 验证功能（`zig build` 会同时生成 `sorter` 和 `sorter-cli`）：

```bash
# 扫描一次
zig build run-cli -- run config.json --once

# 持续监听（默认使用 config.json，每秒轮询）
zig build run-cli -- run

# 实验性事件监听（Linux/Windows；不可用时自动回退轮询）
zig build run-cli -- run --events

# 显式使用轮询
zig build run-cli -- run --poll

# 预设
zig build run-cli -- preset list
zig build run-cli -- preset dir
zig build run-cli -- preset create 默认 config.json
zig build run-cli -- preset save 默认 config.json
zig build run-cli -- preset show 默认
zig build run-cli -- preset run 默认 --once
zig build run-cli -- preset run 默认 --events
zig build run-cli -- preset rename 默认 正式
zig build run-cli -- preset delete 正式
```

## 开发

```bash
zig build          # 构建 UI + CLI
zig build test     # 运行库测试
zig build run      # 运行桌面 UI
```

### Windows

交叉编译或在本机构建 Windows 版：

```bash
zig build -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseSafe
```

- UI 可执行文件使用 Windows GUI 子系统，双击运行时不会出现命令行窗口；`sorter-cli.exe` 仍然是控制台程序。
- 调试时如果希望保留控制台输出，加上 `-Dwindows-console=true`。
- 应用图标分两层：
  - 窗口标题栏、任务栏图标来自 `ui/icon.png`，通过 `@embedFile` 编译进程序，由 dvui/SDL 在运行时设置。
  - 资源管理器中的 `.exe` 图标来自 `ui/windows/sorter.rc` 引用的 `ui/windows/sorter.ico`。
- 替换图标时同时更新 `ui/icon.png` 和 `ui/windows/sorter.ico`；ICO 建议包含 256、128、64、48、32、16 多个尺寸。`sorter.rc` 中的 `IDI_ICON1 ICON "sorter.ico"` 保持引用文件名不变即可。

## 行为说明

- 目标目录不存在时会自动创建；`work_dir` 不存在会返回 `error.WorkDirNotFound`。
- 同名目标文件存在时与 Go 的 `os.Rename` 一致，会被覆盖。
- 监听函数是阻塞的，UI 接入时应放在工作线程，或者按 UI 帧率调用 `sortOnce`。
- 默认监听模式是每秒轮询，行为与之前一致；事件监听是实验性功能，需要显式选择。
- 事件监听只监听 `work_dir` 顶层：`sortOnce` 不处理子目录，所以不需要递归监听。
- 事件模式会在事件静默约 250ms 后扫描一次，并每 30 秒做一次兜底扫描；事件队列溢出时会立即补一次扫描，监听失效时会立即扫描并降级为轮询。
- 事件监听目前只支持 Linux 和 Windows；其他平台或监听失败时会自动回退到轮询。网络盘、虚拟机共享目录可能收不到事件，可手动选择“定时扫描”或依赖 30 秒兜底扫描。
- 配置校验会拒绝逃逸出输出目录的规则目录（例如 `../x` 或绝对路径）。
- 多个输出目录只是同一套规则的不同落点；切换输出目录不会改变工作目录、前缀、后缀或规则。

## UI

`ui/` 提供两个页面：

- **预设管理**：新建、从现有预设创建副本、编辑、重命名、删除预设，编辑工作目录、默认输出目录、其他输出目录、前缀、后缀和分类规则。
- **运行**：同时运行多个监听实例，在侧边栏「运行」下方或运行页的实例列表中点击切换要管理的实例，也可以直接关闭实例；每个实例独立选择监听方式、独立切换输出目录、独立显示扫描/移动/失败统计和日志。

“创建副本”会使用当前编辑器里的内容生成一个新预设，原预设保持不变。副本名称默认为“原名 副本”，重复创建时依次使用“原名 副本 2”、“原名 副本 3”……

多实例的规则：

- 点击“开始运行”/“启动实例”会新建一个实例，而不是替换当前实例；最多同时管理 6 个。
- 每个实例拥有独立的预设快照、输出目录选择、统计和日志，互不影响。
- 可以在运行中单独切换某个实例的输出目录；切换后该实例的下一次扫描使用新目录。
- 启动栏的「监听」可以选择「事件监听」（实验性）或「定时扫描」；默认是「定时扫描」，监听方式在启动时快照到实例中。
- 事件监听不可用时，运行页会显示「已降级为轮询」，日志中会给出原因；实例继续工作。
- “停止运行”只停止实例，保留日志以便查看；实例行/侧边栏子项上的 × 会停止并关闭它。
- 关闭当前实例后会自动切换到下一个实例。

UI 的监听线程调用库的 `watch`：默认每秒轮询，选择事件监听时由库负责 inotify / `ReadDirectoryChangesW`、事件合并和兜底扫描。文件移动通过 `SortObserver` 实时推送到日志；运行中切换输出目录后，下一次扫描就会使用新的目录。界面使用自定义深色主题、圆角卡片、页面淡入、运行中的旋转指示器和紧凑的实时统计。

### 从旧版 Go 配置迁移

把旧版 Go 程序使用的 `config.json` 直接拖到预设管理页，界面会自动解析并保存为预设，同时载入编辑器：

- 兼容 `Start` / `End` 大写字段，也兼容小写的 `start` / `end`
- `config` 和 `rules` 两种规则数组名都能识别
- 预设名默认取文件名，重名时自动追加 `2`、`3`……
- 解析失败会在界面中提示原因，不会生成空预设

代码结构：

| 文件 | 作用 |
| --- | --- |
| `ui/app.zig` | 应用入口、窗口配置、页面切换动画 |
| `ui/icon.png` | 窗口与任务栏图标（编译时嵌入） |
| `ui/windows/sorter.rc` | Windows 可执行文件图标资源 |
| `ui/windows/sorter.ico` | 多尺寸 Windows 图标 |
| `ui/theme.zig` | 配色、圆角主题、中文字体加载 |
| `ui/state.zig` | 预设编辑器状态、多个监听实例、统计与日志缓冲 |
| `ui/components.zig` | 卡片、标签、图标按钮、脉冲动画、统计块等复用组件 |
| `ui/drop.zig` | SDL3 文件拖放桥接与路径队列 |
| `ui/views/shell.zig` | 侧边栏（含运行实例子项）与页头 |
| `ui/views/presets.zig` | 预设管理页 |
| `ui/views/run.zig` | 运行页、多实例列表、实时统计与日志控制台 |
| `sorter/sorter.zig` | 扫描、轮询/事件调度、统计与观察者 |
| `sorter/event.zig` | 事件源接口与平台选择 |
| `sorter/event_linux.zig` | Linux inotify 事件源 |
| `sorter/event_windows.zig` | Windows `ReadDirectoryChangesW` 事件源 |
