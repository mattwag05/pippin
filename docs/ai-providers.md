# AI providers

Several commands call an AI model: `pippin do`, `memos summarize`, `memos capture`, `calendar smart-create`, `calendar agenda`, `reminders smart-create`, `actions extract` and the mail AI commands ([mail.md](mail.md#ai-commands)). In a terminal each takes `--provider`, `--model` and, for Claude, `--api-key`; flags override the config file, and the config file overrides defaults. `mail index` has no `--api-key`.

## Who chooses the backend

The **owner** chooses where text goes, in `~/.config/pippin/config.json`. Over MCP, and for any scoped agent, the `--provider`, `--model`, `--api-key` and base-URL options are gone from the tool schemas: a call that passes them is refused with `provider_locked`.

An agent's text may only go to a backend that runs on this Mac (Ollama on loopback, Apple Foundation Models, the local transcription backends), or to a backend the owner listed in `ai.allowForAgents` as a name or host. Anything else is refused with `provider_not_local`, and the message says to point `ai` at a local model or list the backend under `ai.allowForAgents`. `ai.allowForAgents` may hold a provider name (for an on-device backend) or a host such as `api.anthropic.com`; naming `openai` does not allow every address, the host is what counts.

## The four providers

| Provider | Endpoint | Notes |
| --- | --- | --- |
| `ollama` (default) | `ai.ollama.url`, default `http://localhost:11434` | Local. `ollama serve` must be running; run `ollama pull <model>` for the model you name. |
| `claude` | `https://api.anthropic.com/v1/messages` | Remote. Needs an API key: `--api-key`, `ANTHROPIC_API_KEY`, or Vaultwarden. |
| `openai` / `openai-compatible` | `ai.openai.baseURL`, default `http://localhost:11434/v1` | Remote only if you point it at a remote host. |
| `apple` | Apple Foundation Models, on-device | Needs macOS 26 or later. Free text uses a plain session response. `jsonMode` calls with a schema use guided generation, so the reply always matches the feature's JSON shape; without a schema the reply is prompt-based JSON, as on Claude. |

`apple` reports `not_available` with the reason when the model cannot run (older macOS, device not eligible). `pippin doctor` shows each provider's availability.

## Config file

`~/.config/pippin/config.json`, or the path in `PIPPIN_CONFIG`. Keys:

| Key | Meaning |
| --- | --- |
| `ai.provider` | Default provider. |
| `ai.ollama.url` | Ollama base URL. |
| `ai.ollama.model` | Default Ollama model. |
| `ai.openai.baseURL` | OpenAI-compatible base URL. |
| `ai.openai.apiKey` | API key; `OPENAI_API_KEY` is the fallback. |
| `ai.openai.model` | Default model. |
| `ai.openai.structuredOutputs` | Native JSON mode (`response_format`). Off by default; when off, replies are prompt-based JSON. |
| `ai.embeddings.provider`, `ai.embeddings.model` | Embeddings for `mail index` and semantic search (`ollama` or `openai`; default model `nomic-embed-text` for ollama). |
| `ai.allowForAgents` | Backends an agent's call may send text to, by name or host. Absent means only backends on this Mac. |

A config file that does not parse is refused with the path and the parse error; Pippin leaves the file untouched.

## Timeouts

An AI request has a per-call budget. Under MCP (`PIPPIN_MCP=1`, set on children the MCP server and `pippin do` spawn) the budget is 50 seconds, well under the server's child timeout, so a slow provider cannot wedge a tool call. Ollama gets a 2-second preflight ping first.

## Errors

AI failures are typed and carry a remediation hint (`network_error`, `rate_limited`, `timeout`, `provider_unreachable`, `decoding_failed`, `missing_api_key`, `model_not_found`, `remote_model_not_found`, `invalid_provider`, `incomplete_completion`, `not_available`, `guardrail_refusal`, `context_exceeded`). The hints name the exact fix: `Start Ollama with 'ollama serve', or set ai.ollama.url…`, `Run 'ollama pull <model>'…`, `Set ai.openai.model … to a model served by <baseURL>`.

## Data leaving the machine

Only `claude` and a remote `openai` base URL send prompts off this Mac. Check [SECURITY.md](../SECURITY.md) ("What can leave the machine") before pointing mail or messages features at them.
