# Experimental commands

Two command families are registered only with `PIPPIN_EXPERIMENTAL=1` in the environment: `audio` and `browser`. Without the flag they do not appear in the command list, and they are not MCP tools. The gate is read once at startup ([pippin-entry/Pippin.swift](../pippin-entry/Pippin.swift)); `pippin agent-info` reports the live command list, so an experimental command shows up there only when the flag is set.

```bash
PIPPIN_EXPERIMENTAL=1 pippin audio speak --text "hello"
PIPPIN_EXPERIMENTAL=1 pippin browser open --url https://example.com
```

These commands are experiments. They have narrower test coverage than the rest of Pippin and may change or be removed without a deprecation cycle. [cli-reference.md](cli-reference.md) lists only the public surface, so they are absent there too.

## audio

| Subcommand | What it does |
| --- | --- |
| `audio speak` | Text to speech. |
| `audio transcribe` | Transcribe an audio file to text with an STT model (default `parakeet`; formats `text`, `srt` or `json`). |
| `audio voices` | List available voices. |
| `audio models` | List available transcription models. |

Transcription runs through the `mlx-audio` Python package (`pip install mlx-audio`). Pippin probes for it before use and tells you how to install it when missing. Model weights download on first use, so the first transcription can take a while and can touch the network; see [SECURITY.md](../SECURITY.md).

## browser

A headless WebKit browser ([pippin/BrowserBridge/](../pippin/BrowserBridge/)).

| Subcommand | What it does |
| --- | --- |
| `browser open` | Open a URL and return page info. |
| `browser snapshot` | Accessibility snapshot of the current page, with @ref ids for click and fill. |
| `browser screenshot` | Capture the current page as an image. |
| `browser click` | Click an element by @ref id. |
| `browser fill` | Fill an input element by @ref id. |
| `browser scroll` | Scroll the page in a direction. |
| `browser tabs` | List open tabs. |
| `browser close` | Close the session. |
| `browser fetch` | Plain HTTP fetch of a URL, no browser needed. |

`browser fetch` is plain HTTP, so it reaches any URL, including ones a browser would refuse; treat its output as untrusted content.
