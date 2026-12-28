# 译条

Mac 上的边写边译浮条。用你自己的中文输入法打字，上面实时出译文，按回车填进微信或任何输入框。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/bar-dark.png">
  <img src="docs/bar-light.png" alt="浮条：上面是英文译文，下面是正在输入的中文" width="608">
</picture>

- **不换输入法**：浮条是普通输入框，微信输入法、搜狗、系统拼音都照常用。
- **本机翻译**：用 macOS 自带的翻译，免费，断网也能用。译条不联网，也不把你写的内容存到硬盘。
- **不用按快捷键**：可以打开“开始打字时自动打开”，在你选的软件里一打字，浮条就出来。
- **不替你做主**：回车默认只填入；想一步发出去，再打开“按回车直接发送”。

> 早期版本，还在试用打磨中。

## 用法

| 想做什么 | 怎么做 |
|---|---|
| 写一句外文 | 点一下输入框，按 `⌃⇧E`，打中文，按 `↩` 填入 |
| 翻译已经打好的 | 在输入框里连按两次 `⌃⇧E`，按 `↩` 整段替换 |
| 找回上一条 | 浮条空白时按 `↑` |
| 换行 / 关闭 | `⇧↩` / `esc` |

快捷键和译成哪种语言可以在设置里改。

### 两个开关

都在设置和菜单栏菜单里，默认关，互不影响。

- **开始打字时自动打开**：默认只管微信，可以增减软件。这句不想译就按 `esc`，已经打的字会放回输入框，这个软件里先暂停；按 `⌃⇧E` 恢复。填入后到发出前不会再弹出来，方便你改译文。
- **按回车直接发送**：只在微信、企业微信、QQ、Telegram、WhatsApp、Slack、飞书、钉钉等聊天软件里有效。发送前会读回输入框核对，里面只有这句译文才发；有草稿或核对不上就只填入。

自动打开需要留意按键，只在你选的软件位于最前时才开着，按键不记录、不保存。微信不对外说明光标在哪，所以点了左上角搜索框之后不会自动打开，是按点击位置判断的，可能有误差。

## 安装

需要 macOS 26.4 或更新，以及 Xcode 26.4 或更新。目前只能自己编译：

```sh
git clone https://github.com/Gzbox/yitiao.git
cd yitiao
./scripts/build-app.sh
open dist/译条.app
```

第一次打开会带你准备好三项：

1. **填入译文**：在“系统设置 › 隐私与安全性”里允许译条（macOS 27 叫“设备控制和数据访问”，之前叫“辅助功能”）。填入靠模拟 `⌘V`，系统要求有这项权限。
2. **使用剪贴板**：填入时借用一下剪贴板，用完还原。
3. **语言包**：由系统下载，每种语言一次。

没有开发者证书时用的是临时签名，重新编译后可能要重新授权一次。

## 开发

| 目录 | 内容 |
|---|---|
| `Sources/YiTiaoCore` | 交互规则，不碰系统，测试最全 |
| `Sources/YiTiaoPlatform` | 模拟按键、剪贴板、按键监听 |
| `Sources/YiTiaoUI` | 浮条窗口 |
| `Sources/YiTiaoApp` | 菜单栏、设置、系统翻译 |
| `Sources/FillHarness` | 填入的演练和真实按键测试 |

```sh
swift test                              # 规则和界面
swift run FillHarness --dry-run         # 用假的目标软件演练，不碰键盘和剪贴板
swift run FillHarness --count 20        # 在自己的测试窗口里发真按键，期间别动电脑
swift run FillHarness --auto-open       # 同上，测“一打字就打开”，经过当前输入法
swift run BarSnapshots <输出目录>        # 把浮条各种状态画成图片
```

## 致谢

- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts)（MIT）：全局快捷键
- [TypeTide](https://github.com/everettjf/typetide)（MIT）：用模拟按键取字、填字的思路

## 许可

[MIT](LICENSE)
