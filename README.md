# ring-dictation · 用戒指给 Mac 打字

按住 Pebble Index 01 戒指说话，松开后文字出现在 Mac 光标处。识别全部在本机完成，中文和中英混说都能用。

*Hold the Pebble Index 01 ring, speak, and the text is pasted at your Mac's cursor. Speech recognition runs locally (Qwen3-ASR on MLX). Tuned for Chinese with mixed-in English.*

> 个人项目，与 Pebble / Core Devices、Qwen 无关。

## 工作原理

```
戒指麦克风 ──蓝牙──▶ 手机 Pebble App ──局域网 Webhook──▶ Mac 菜单栏 App
                                                          │
                      光标处出字 ◀── 粘贴 ◀── 词表修正 ◀── 本地 Qwen3-ASR
```

- 用的是**戒指的麦克风**，不是 Mac 的。
- 我的机器上，一句话识别约 0.2 秒，松手到出字约 2～3 秒，主要花在传输上。
- 不需要互联网，但**手机和 Mac 必须在同一个网络**：同一个 Wi-Fi，或 Mac 连手机热点。

## 需要什么

- Apple 芯片的 Mac，macOS 13 或更新；识别服务约占 2.5 GB 内存
- Pebble Index 01 和手机上的 Pebble App（我用的是 iPhone）
- Xcode 命令行工具和 Homebrew

## 安装

**1. 装依赖**

```bash
xcode-select --install
```

```bash
brew install uv ffmpeg
```

**2. 下载并安装**（会下载约 2.5 GB 模型）

```bash
git clone https://github.com/TerryLawgo/ring-dictation.git && cd ring-dictation && ./install.sh
```

**3. 打开 App**，按提示在「系统设置 → 隐私与安全性 → 辅助功能」里允许 RingDictation。它会自动设为开机启动。

```bash
open -a RingDictation
```

**4. 连手机**：运行下面的命令，用手机相机扫屏幕上的二维码。

```bash
./setup-phone.sh
```

然后在 Pebble App 里打开：Index 01 设置 → 按住说话 → 同时发送到 Webhook，把网页上的三项逐个粘贴进去，发送内容选「录音」。

**5. 试一句**：光标放进任意输入框，按住戒指说话。

## 词表

双击 `/Applications/戒指词表.app` 可以增删前三种，保存后立刻生效。文件都在 `~/Library/Application Support/RingDictation/`。

| 文件 | 作用 | 适合放什么 |
|---|---|---|
| `words.txt` | 提示模型，并统一英文大小写 | 产品名、专业词 |
| `names.txt` | 说「艾特 + 名字」时，按读音写成 `@名字` | 同事、群成员 |
| `aliases.txt` | 把固定的错写换成正写 | 加了生词仍然错的词 |
| `common_words.txt` | 只提示模型，不改大小写 | 日常工作英文 |

## 最佳实践

**识别**

1. **固定用中文模式，再给词表。** 自动判断语言时，模型有时会把中文直接翻译成英文。
2. **人名不要放进提示词。** 几百个名字容易干扰日常说话，所以只在 `@` 后面按读音匹配。
3. **词表不是越多越好。** 词之间会互相抢：我把 Frigate 放进词表后，Thread 被听成了 Frigate。这种词改放 `aliases.txt`。
4. **用真实的戒指录音来调。** 电脑合成的语音全对，不代表真人说话也对。
5. **改一次就回归一次**，要包括静音、噪音和纯英文。没人说话时，模型可能照抄词表。

我用 9 段自己的戒指录音比较过几个方案，样本很小，仅供参考：

| 方案 | 结果 |
|---|---|
| Qwen3-ASR 1.7B，固定中文 + 词表 | 最好，本项目采用 |
| Qwen3-ASR 1.7B，自动语言 | 有时把中文翻译成英文 |
| Whisper large-v3-turbo | 有重复、漏字，静音时会编内容 |
| Apple SpeechTranscriber | 与 Pebble 官方转写接近，词表没有效果 |

**连接**

1. **Webhook 用 `电脑名.local`，不要写 IP。** 换网络后 IP 会变。
2. **外出时让 Mac 连手机热点。** 刚切换网络时，可能要等一两分钟才恢复。
3. **过期的录音不要输入。** 断网恢复后手机会补发旧录音，超过 30 秒的会跳过，免得突然冒出旧文字。

**安全**

1. 每次安装都会生成随机口令，请求不带口令就拒收，也只接受局域网地址。
2. 传输是**未加密的 HTTP**，同一网络里的人有可能截获录音和口令。请只在信任的网络使用，不要把 8765 端口开放到公网。
3. 录音识别完就删，日志只记时长和字数，不记内容。
4. 换行会变成空格，避免在终端里被当成回车执行。密码框里不输入。
5. `names.txt` 和 `token.txt` 是私人文件，不要提交到公开仓库。

## 常见问题

| 现象 | 处理 |
|---|---|
| 完全没反应 | 确认手机和 Mac 在同一网络；手机浏览器打开 `http://电脑名.local:8765/`，应显示 `ring receiver OK` |
| 手机打不开这个网址 | 检查手机是否允许 Pebble App 和浏览器访问「本地网络」，以及 Mac 防火墙。公司或酒店 Wi-Fi 可能禁止设备互连，改用热点 |
| 菜单显示缺少辅助功能权限 | 在系统设置里先移除 RingDictation 再重新添加。重新安装后通常要做一次 |
| 找不到 Webhook 入口 | 更新 Pebble App，再到 Index 01 的「按住说话」里找 |
| 某个词总是错 | 先加「生词」，还错就加「听错纠正」 |

## 升级、测试和卸载

升级：拉取新代码后再运行 `./install.sh`，口令和词表会保留。

规则测试（不需要模型）：

```bash
uv run --no-project --with pypinyin python tests/test_rules.py
```

卸载：先从菜单栏关掉「开机启动」并退出，再删除两个 App 和 `~/Library/Application Support/RingDictation`。模型在 `~/.cache/huggingface/hub`，可能与其他程序共用，删除前请确认。

## 目录

- `app/`：菜单栏 App，负责粘贴文字和看护识别服务
- `server/`：接收录音、识别、修正
- `words-app/`：词表编辑器
- `config/`：初始词表示例

## 许可证

代码使用 [MIT](LICENSE) 许可证。模型和依赖各有自己的许可证。
