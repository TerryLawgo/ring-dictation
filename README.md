**English** | [简体中文](README.zh-CN.md)

# Vibe coding with a Pebble ring

Hold your Pebble Index 01, say what you want built, and the prompt appears in Claude Code, Cursor or any other text field on your Mac. Speech recognition runs locally.

> This project was itself built by talking to Claude Code. It is a personal project, not affiliated with Pebble / Core Devices, Anthropic, Cursor or Qwen.

## Why a ring

In vibe coding you mostly describe things in plain language. Speaking is less work than typing, and the ring saves you from reaching for a hotkey:

- Your hands can be anywhere. Leaning back in the chair works fine.
- Names like `Claude Code`, `TypeScript` or your own project come out right, thanks to a word list you control.
- Text only goes into the input field. **It is never sent for you.** Read it, then press Return yourself.

## Two modes

| | Live mode (experimental) | Ring recording mode |
|---|---|---|
| Microphone | Your Mac's | The ring's |
| Text appears | While you speak | All at once, about 2–4 s after you let go |
| Best for | Coding at your desk | Being away from the Mac, or noisy rooms |
| Apps needed | RingDictation + RingLive | RingDictation |

Run both. If the Mac misses the ring's button signal, the ring's own recording is used instead, and the same sentence is not typed twice.

```
Live       press ring ──Bluetooth signal──▶ Mac microphone ─┐
                                                            ├─▶ local Qwen3-ASR ─▶ word list ─▶ text field
Recording  ring microphone ─▶ Pebble app ─▶ webhook ────────┘
```

## How to vibe code with it

1. Put the cursor in Claude Code, Cursor or your terminal.
2. Hold the ring and say the **goal, the scope, and what "done" means**.
3. Let go, check the names, press Return.
4. Look at the result while the agent works, then hold the ring for the next step.

**Things to say:**

| When | Say |
|---|---|
| Starting | "Read this repo first and tell me how login works. Don't change any code yet." |
| Adding a feature | "Add a dark mode switch to the settings page. Remember the choice after a refresh, and run the tests when you're done." |
| Fixing a bug | "Nothing happens when I click save. Find the cause and tell me before you fix it." |
| Narrowing down | "Only change this component. Leave the API alone." |
| Changing course | "This isn't the right direction. Go back to the last version and try something simpler." |
| Wrapping up | "Review this change, and commit it if it looks good." |

**Habits that help:**

- **One request at a time.** Split long requests into a few sentences and glance at each.
- **Type file names, variables and commands.** Symbols and casing are easy to get wrong by voice.
- **Read anything that deletes, publishes or pushes twice** before pressing Return. One misheard word can flip the meaning.
- **Add your project names to the word list first.** It beats fixing them every time.

## Install

You need an Apple silicon Mac on macOS 13 or later (the recognizer uses about 2.5 GB of memory), a Pebble Index 01, and a phone with the Pebble app. I use an iPhone.

**1. Get the tools**

```bash
xcode-select --install
```

```bash
brew install uv ffmpeg
```

**2. Download and install.** It asks for English or Chinese, then downloads a model of about 2.5 GB.

```bash
git clone https://github.com/TerryLawgo/ring-dictation.git && cd ring-dictation && ./install.sh
```

**3. Open RingDictation** and allow Accessibility. It starts at login from then on.

```bash
open -a RingDictation
```

**4. Connect your phone.** Run this and scan the QR code with your phone's camera.

```bash
./setup-phone.sh
```

In the Pebble app, open Index 01 Settings → Webhook → Hold & talk, paste in the three values from the page, and choose to send the recording only.

**5. Turn on live mode** (optional). Open RingLive and allow Microphone, Bluetooth and Accessibility. To start it at login, add it in System Settings → General → Login Items.

```bash
open -a RingLive
```

**6. Try it.** Put the cursor in any text field, hold the ring and speak.

### Language

The installer sets the interface, recognition language and starter word lists. To switch later:

```bash
RING_LANGUAGE=zh ./install.sh
```

Use `en` to switch back. Your word lists are kept. Chinese mode also handles English words mixed into Chinese.

## Word lists

Open `/Applications/RingWords.app` to edit the first three. Changes apply right away. The files are in `~/Library/Application Support/RingDictation/`.

| File | What it does | Good for |
|---|---|---|
| `words.txt` | Hints the model and fixes the casing | Tools and projects, like `Claude Code` |
| `aliases.txt` | Replaces a known mistake | Words that stay wrong, like `get hub = GitHub` |
| `names.txt` | "at sign Kevin" becomes `@Kevin` | Teammates and agents |
| `common_words.txt` | Hints the model, leaves casing alone | Everyday words like `commit` or `refactor` |

## Best practices

**Recognition**

1. **Fix the language instead of auto-detecting it.** With auto-detect, the model sometimes translated my Chinese into English.
2. **A longer word list is not always better.** Words compete: once I added "Frigate", "Thread" was heard as "Frigate". Such words belong in `aliases.txt`.
3. **Keep long name lists out of the prompt.** Hundreds of names can skew normal speech, so they are matched only after an @.
4. **Tune with real recordings.** Synthetic speech coming out perfect says little about yours.
5. **Retest after every change,** including silence and noise. With no speech, a model may parrot the word list.

**Live typing**

1. **Only type what two passes in a row agree on.** This avoids most backspacing.
2. **Stop as soon as the user touches the keyboard or mouse, or switches apps.** Never backspace blindly. The full text goes to the clipboard, ready to paste.
3. **Don't count on the release signal.** The ring stops advertising while the phone fetches a recording, so pauses and settled text also end a sentence.
4. **Keep a fallback.** The ring's own recording fills in what live mode missed or cut short.

**Connection**

1. **Use `your-mac.local` in the webhook, not an IP address.** IPs change with the network.
2. Recording mode needs no internet, but the phone and Mac must share a network. When you are out, connect the Mac to your phone's hotspot. It may take a minute or two to recover after switching.
3. **Drop stale recordings.** After an outage the phone resends old ones. Anything over 30 seconds late is skipped.

**Security**

1. Line breaks become spaces, so dictation cannot run a command in your terminal by itself. Nothing is typed into password fields.
2. Each install gets a random token. Requests without it, or from public addresses, are refused.
3. Phone to Mac is **unencrypted HTTP**. Someone on the same network could capture the audio and token. Use networks you trust, and never expose port 8765 to the internet.
4. Audio is deleted once transcribed, and the log holds only durations and character counts. Live mode listens only after it sees a ring press.
5. Recognition is local, but what you send to Claude Code or Cursor is handled under their own terms.
6. `names.txt` and `token.txt` are private. Don't commit them.

## Measurements

From one Mac and one Chinese speaker, so treat them as rough. **English mode has only been tested with synthetic speech.** Reports are welcome.

- Recognizing a sentence: about 0.2 s.
- Transfer wait in recording mode: median 1.5–2.9 s depending on the time of day, longer for longer sentences.
- Live mode: starts listening about 0.2–0.3 s after the press. Without a release signal, text is final about 1.2 s after you stop (simulated).

I compared these on 9 ring recordings of Chinese mixed with English:

| Setup | Result |
|---|---|
| Qwen3-ASR 1.7B, fixed language + word list | Best, used here |
| Qwen3-ASR 1.7B, automatic language | Sometimes translated Chinese into English |
| Whisper large-v3-turbo | Repeats, omissions, made-up text in silence |
| Apple SpeechTranscriber | Close to Pebble's own transcription; the word list had no effect |

## Troubleshooting

| Problem | Try this |
|---|---|
| Nothing happens | Check that the phone and Mac share a network. `http://your-mac.local:8765/` on the phone should show `ring receiver OK` |
| The phone can't open that page | Check the phone's Local Network permission and the Mac's firewall. Office and hotel Wi-Fi may block it; use a hotspot |
| Text shows up seconds later, not live | The Mac missed the button signal and used the ring's recording. Move closer and check for the waveform icon in the menu bar |
| Live text shows in a floating bubble | RingLive needs Accessibility permission |
| "The cursor moved, so typing stopped" | The full text is on the clipboard. Paste it |
| Permissions stop working after a reinstall | Remove the app under Accessibility, then add it again |
| A word is always wrong | Add it under Words. If that fails, add it under Corrections |

## Upgrade, test, uninstall

To upgrade, run `git pull` and `./install.sh` again. Your token, language and word lists are kept.

The rule tests need no model:

```bash
uv run --no-project --with pypinyin python tests/test_rules.py
```

To uninstall, turn off start at login, quit the apps, then delete the three apps and `~/Library/Application Support/RingDictation`. The model is in `~/.cache/huggingface/hub`; other programs may share it, so check before deleting.

## What's inside

- `app/`: RingDictation, the menu bar app that runs the recognizer and pastes text
- `live-app/`: RingLive, types while you speak
- `server/`: receives audio, transcribes, corrects, removes duplicates
- `words-app/`: RingWords, the word list editor
- `config/`: starter word lists, with Chinese ones in `config/zh/`
- `strings/`: interface translations

## Credits

The ring's Bluetooth signal format comes from [index01-detector](https://github.com/ericmigi/index01-detector), and the webhook format from the [Pebble app's public docs](https://github.com/coredevices/mobileapp). The code here was written independently.

## License

[MIT](LICENSE). The model and dependencies have their own licenses.
