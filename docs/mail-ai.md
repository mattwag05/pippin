# Mail AI

The mail AI commands classify, extract and index mail with a model from [ai-providers.md](ai-providers.md). They are normal MCP tools, so under MCP they run through the same policy gate as every other tool; their output is marked untrusted downstream because message bodies are third-party content ([safety-model.md](safety-model.md)).

## The commands

| Command | What it does |
| --- | --- |
| `mail index` | Build or update the semantic search index. `--account`, `--mailbox` (default INBOX), `--limit` (default 500), embedding `--provider` / `--ollama-url` / `--model`. |
| `mail search --semantic` | Semantic (embedding-based) search. Requires `mail index` first. `--embedding-model`, `--ollama-url`, `--provider` as for indexing. |
| `mail sanitize` | Scan a message for prompt-injection patterns. `--ai-assisted` adds an AI scan on top of the rule-based pass; takes the usual provider options. |
| `mail triage` | Classify and prioritize messages using metadata only, never bodies. `--limit` (default 20, min 1), `--skip-rules` to bypass the rule-based pre-pass and send everything to the model, `--rules` to point at a triage-rules file (default `~/.config/pippin/triage-rules.json`). |
| `mail extract` | Extract structured data from a message: dates, amounts, contacts, action items. Takes the AI options group. |

## Index and embeddings

The semantic index is built by `mail index`, embedding each message with the configured provider (`ollama` or `openai`; default model `nomic-embed-text`). Search over an empty index fails with `empty_embedding_index` and the message says to run `mail index` first. Vectors from a different embedding model live in a different space, so search only uses rows from the current model and reports `no_embeddings_for_model` when there are none: re-index after changing the model. Semantic search runs the same embedding call over the query, so the provider must be reachable for both indexing and searching.

## Triage and rules

Triage reads metadata first: a rule-based pass applies `~/.config/pippin/triage-rules.json` (bring your own), and only what the rules leave unclassified goes to the model. `--skip-rules` sends all messages to the model instead. The model returns a priority plus one of five categories: `urgent`, `action_required`, `informational`, `promotional`, `automated`.

## Metadata only

`mail triage` classifies using message metadata only. Bodies are never sent to the model by triage; `mail extract` and `mail sanitize` do read a single message's body by design, and `mail index` embeds message text for the local index. Point the provider at a local model (Ollama) when that matters; see [SECURITY.md](../SECURITY.md).
