<p align="center">
  <img src="Resources/AppIcon.png" width="112" alt="Saymend app icon">
</p>

<h1 align="center">Saymend</h1>

<p align="center"><em>Say it. Consider it mended.</em></p>

<p align="center">
  Voice input for macOS. Your text is ready when you stop talking,<br>
  and when something needs to change, you say so and it changes in place.
</p>

<p align="center">
  <a href="https://eugenechen0514.github.io/saymend/">Website, with sound</a> ·
  <a href="#get-started">Get started</a> ·
  <a href="docs/usage.md">Usage guide</a> ·
  <a href="README_tw.md">繁體中文</a>
</p>

![Dictating a meeting notice into TextEdit, then changing "next Tuesday" to "next Wednesday" by voice](docs/media/demo-mend.en.webp)

## The problem

Dictation stops one step too early. It turns speech into words, and the rest is still your job:

- **You get a transcript, not text.** Every "um", false start and misheard word lands in the field, and you clean it up by hand.
- **One wrong word sends you back to the mouse.** You were speaking. Now you are aiming at a word, selecting it and typing over it.
- **Coding agents still expect typing.** Good prompts are long, and the answer is only useful while you sit there and read it.

Saymend handles that last step by voice as well.

## What makes it different

### Correct it by saying so

After a sentence lands, you have 8 seconds to say what should change: "change next Tuesday to next Wednesday". Saymend works out that this is an instruction, not more text, and edits the sentence in place, as in the clip above. Say "undo the last step" to go back.

### Select text and say what you want

Select text, hold the hotkey and give an instruction. The selection is rewritten where it stands.

![Selecting a Chinese message and saying "translate to English, more formal"; the selection is replaced with English](docs/media/demo-rewrite.en.webp)

### And also

- **Modes**: clean dictation, verbatim transcript, an assistant that answers, or a concise formal rewrite. Add your own and bind one to an app.
- **Vocabulary**: your names and terms with their usual mishearings, used by both the recognizer and the language model.
- **Per-app behavior**: casual in Slack, formal in Mail, no added punctuation in Terminal.
- **Your choice of engines**:

| Job | On your Mac | Over the network |
| --- | --- | --- |
| Recognize speech | Apple SpeechAnalyzer (default), or WhisperKit with a model you supply | Any endpoint compatible with OpenAI `audio/transcriptions` |
| Polish and edit | Ollama, LM Studio or another local server | Any OpenAI-compatible endpoint, or your Claude Code login through the `claude` command |
| Read aloud | The macOS system voice (default) | MiniMax, or an OpenAI-compatible speech service |

Without a language model, dictation still works and keeps the raw transcript.

## Talk to Claude Code

With the [`saymend-voice`](https://github.com/eugenechen0514/claude-code-mods/tree/main/mods/saymend-voice) mod, you speak a prompt, Claude Code does the work, Saymend reads the reply aloud, and then it listens again.

![A voice conversation with Claude Code: a spoken question, a spoken answer, then a code change requested by voice](docs/media/demo-claude-code.en.webp)

[Watch it with sound](https://eugenechen0514.github.io/saymend/#claude-code). To set it up, enter this in Claude Code while Saymend is running:

```
/plugin install saymend-voice --marketplace eugenechen0514/claude-code-mods
```

**Or keep typing, and just listen.** `/saymend read` makes the current session read each reply aloud when it finishes, so you can look away while Claude Code works. It is set per session: turn it on in the one you want to follow, and the others stay quiet. Code blocks and tables are skipped.

| Command | What it does |
| --- | --- |
| `/listen` | Listen to one prompt and send it when you pause |
| `/saymend read` | Read every reply in this session aloud |
| `/saymend loop` | Read the reply, listen, send, and repeat until you say "停止語音" (stop voice) |
| `/saymend off` | Turn voice off in this session |

It also works when Claude Code runs on a host you reach over SSH: the microphone and speakers stay on your Mac. See [docs/remote.md](docs/remote.md). To build your own integration, use the `saymend` CLI described in [docs/control-interface.md](docs/control-interface.md).

## Get started

There is no download yet, so you build it yourself. You need macOS 26 or later and the Xcode 26 toolchain.

```sh
git clone https://github.com/eugenechen0514/saymend.git
cd saymend
./Scripts/make-app.sh
open /Applications/Saymend.app
```

1. Allow Accessibility, Microphone and Speech Recognition when macOS asks.
2. Click into any text field, hold Right Command, speak, and let go.
3. For polishing and spoken corrections, choose a language model in Settings.

The app's interface is in Traditional Chinese, and speech recognition is set to Mandarin (zh-TW) by default. The [usage guide](docs/usage.md) covers every setting, along with [troubleshooting](docs/usage.md#troubleshooting).

## What it refuses to do

- **Dictate into a password field.** If focus moves into one mid-sentence, dictation stops at once. Nothing is inserted, copied or sent for polishing.
- **Type into the wrong field.** Focus is checked before each insertion. If it has moved, that sentence goes to the clipboard and Saymend tells you.
- **Rewrite what you typed yourself.** Type or click during dictation and the passage is frozen.
- **Insert a malformed model response.** A reply that breaks the required format is rejected before it reaches your text. This does not mean the model can never be misled; see [the known limitation](docs/usage.md#core-modes-and-safety-boundaries).

## Development

```sh
swift build
swift test
```

The website lives in `site/` and is deployed to GitHub Pages from `main`. The clips on it and in this README are recordings of the real app at normal speed, with a synthetic voice played in through a virtual microphone.

## License

MIT, see [LICENSE](LICENSE). The product concept was inspired by [Soink](https://www.soink.ai/), a voice keyboard for Mac.
