# Remote access: agents on your own network

Pippin runs on your Mac, because that is where Mail, Calendar and the rest live. Claude Code, Claude Desktop and Cowork sessions on your Mac start Pippin directly (see [mcp-server.md](mcp-server.md)). So do any MCP client on the Mac that starts the stdio server.

Agents on another machine need a URL that reaches this Mac. `pippin remote` sets that up inside your own [Tailscale](https://tailscale.com) network, never on the public internet.

| Where the client runs | How it reaches Pippin |
| --- | --- |
| On this Mac (Claude Code, Claude Desktop, Cowork on your Mac, any stdio client) | Local: the plugin or extension, or a stdio entry |
| Another machine in your tailnet (an agent with its own token) | Remote: `pippin remote setup --agent-tokens` and `pippin remote agent add` |
| A browser client on your own network | Remote: `pippin remote setup` and an OAuth sign-in approved on this Mac |

Cloud services (claude.ai, cloud Cowork sessions, phone apps) cannot reach Pippin. Publishing to the internet is not supported: see "Making it public is not supported" below.

## What you need

- Pippin installed with `make install` or Homebrew, and `pippin permissions` answered once. macOS ties those permissions to the binary's path, and `brew upgrade` changes it, so Homebrew users run `pippin permissions` again after each upgrade. `make install` keeps one path.
- Tailscale on the Mac, signed in and connected. `tailscale serve` publishes a port on this Mac to your tailnet; it needs no admin-console setting beyond the tailnet itself.
- Your Mac awake and online when an agent calls Pippin. A sleeping Mac answers nothing.

## Set it up

```bash
pippin remote setup
```

Setup installs a LaunchAgent (`com.mattwag05.pippin.remote`) that runs `pippin mcp-server --http 8790 --public-url https://<your-mac>.<your-tailnet>.ts.net:8448` and publishes it with `tailscale serve --bg --https=8448 http://127.0.0.1:8790`. It prints `https://<your-mac>.<your-tailnet>.ts.net:8448/mcp`.

- The HTTPS port is 8448 by default. `--serve-port` picks another (1 to 65535). Setup refuses a port that already serves something else on this Mac, or that is published with Funnel.
- Setup turns off what an earlier setup published, including a public Funnel address that Pippin versions before 3.0 could turn on.
- Who in your tailnet may reach the port is up to your tailnet's access rules.

Then, for a browser client on your network:

1. Add `https://<your-mac>.<your-tailnet>.ts.net:8448/mcp` as an MCP server over HTTP.
2. Sign in. The browser shows a code, and a dialog opens on this Mac.
3. Type the code from the browser into the dialog and click **Connect**. If a dialog appears when you did not start a sign-in, click **Deny**.

By default remote clients get the read-only tools: they can read mail, events, reminders, contacts, notes, messages and memos, but they cannot send, create, change or delete anything. To allow writes:

```bash
pippin remote setup --allow-writes
```

Protected writes still require approval. See [the safety gate](safety-model.md) for forms and Terminal rules.

## Manage it

```bash
pippin remote status          # URL, whether the server runs, how many clients signed in
pippin remote list            # clients you approved, with when they last called
pippin remote revoke <id>     # disconnect one client; it must be approved again
pippin remote revoke --all
pippin remote disable         # stop the server, turn Serve off, disconnect every client and agent
```

## How it is protected

The endpoint is reachable only from your tailnet. Every layer assumes the network is not enough on its own.

- **Private network only.** The server listens on 127.0.0.1 and Tailscale Serve terminates HTTPS. A request that came through a public Funnel is refused with 403 `pippin does not answer requests from the public internet`, even with a valid token. A request addressed to another host name is refused (421).
- **Approval on the Mac.** An OAuth client gets access only after someone types, into a dialog on this Mac, the random code that the sign-in page shows in the browser. A stranger who starts a sign-in sees the code but not your dialog, and you see the dialog but not their code, so a stray click cannot let them in. One sign-in can wait at a time; a second gets 429 and is told to try again in a minute. A wrong code, a denial or a timeout makes new sign-ins wait. If the dialog cannot be shown at all (macOS refuses dialogs to some background launches, AppleScript error -1713), that is not counted as a denial: the client gets `temporarily_unavailable` and the server log names the cause.
- **Claude clients only, by default.** Sign-ins are accepted only from clients whose metadata lives on `claude.ai` or `claude.com`, and Pippin fetches nothing from other hosts. `--client-hosts` adds others (`*` allows any public host).
- **Agent tokens.** An agent can use its own bearer token instead of OAuth (see "Agents on your own network"). The server accepts them only with `--agent-tokens`, which `pippin remote setup --agent-tokens` sets. `--agents-only` (or `--no-oauth`) serves no OAuth sign-in at all, so nobody on the network can raise a dialog on this Mac, and OAuth tokens are refused.
- **Standard OAuth.** Sign-in uses OAuth 2.1 with PKCE (S256), client identity from a Client ID Metadata Document fetched over HTTPS, and tokens bound to this server. Access tokens last one hour. Refresh tokens rotate on every use. Reusing an older one revokes the client; a second refresh with the token just replaced, within 30 seconds, is only refused, since a client can refresh twice at once.
- **Nothing reusable on disk.** `~/.config/pippin/remote-grants.json` holds only SHA-256 hashes of tokens (mode 0600). `~/.config/pippin/remote-agents.json` holds only hashes of agent tokens, with each agent's name, expiry and limits.
- **Read-only by default**, as above. `--apps` narrows the tool groups further.
- **Per-caller limits.** One remote caller can have at most 16 calls running at once and defaults to 240 calls a minute. Set `PIPPIN_AGENT_RATES` on the server to a JSON object such as `{"research":60}` to customize the minute limit by agent. Each new batch reserves one call per item. Each approval response also counts as a request. An invalid ceiling blocks that agent, and malformed JSON blocks all agents. Remote setup carries the setting forward. Excess calls return `rate_limited`. A request with a wrong token is answered slowly, the delay grows with the number of recent wrong guesses, and a good token is answered at once. Past 32 held wrong-token requests in a minute, the server answers them 429 for 30 seconds.
- **Request checks.** Requests addressed to another host name or sent from a web page (an `Origin` header) are refused, bodies are capped at 1 MB, and MCP headers must match the request body.
- **Untrusted content.** Tool results that carry text written by other people are marked untrusted, as on every Pippin transport ([mcp-server.md](mcp-server.md), [safety-model.md](safety-model.md)).

What it does not protect against: someone who can see your browser and type into your unlocked Mac, or a compromised account that already has a token. Revoke clients you no longer use.

## Agents on your own network

Agents that run on another machine in your tailnet, such as [Hermes](https://hermesagent.com) profiles, don't need a browser sign-in. Give each one its own token:

```bash
pippin remote setup --serve-port 8448 --agent-tokens --agents-only
pippin remote agent add agent-a --token-file /tmp/agent-a.token
pippin remote agent add agent-b --apps calendar,reminders --allow-write reminders_create --token-file /tmp/agent-b.token
```

Move each token into your password manager and delete the file. Pippin keeps only a hash and shows the token once (`--print-token` prints it instead of writing a file).

- **One token per agent.** Grant `--allow-write batch` and each required write tool. Agents can use `calls` only. Each call still needs the applicable app and data scopes. Rotating or revoking a token invalidates its saved approvals even if cleanup fails.
- **Limits per agent.** `--mail` (an account, or `Account/Mailbox`), `--calendar`, `--list`, `--chat` and `--read-tool` repeat to narrow what an agent can reach. They apply to `add` and to `limit`. `pippin remote agent limit <name> --mail inbox --clear chat` replaces the limits it names and clears the ones named with `--clear`. Changing limits keeps the token and applies from the next request. An agent reads your Messages conversations if you name `messages` in `--apps`, or with `--chat all`; `--chat "Sam Rivera"` holds it to the ones you name, and clearing `chat` hides them all again. An agent added without `--apps` reads none. A client signed in with OAuth reads none until you run `pippin messages visible all --remote` or `visible add` with a name. There is no limit by Notes folder. See [safety-model.md](safety-model.md) section 8.
- **No dialog.** `--agents-only` serves no OAuth sign-in, so nobody on the network can raise a dialog on the Mac, and OAuth tokens are refused.
- **Expiry.** Tokens last 90 days (`--days` sets 1 to 365). An expired token gets 401 with `token expired`, and `remote.log` names the agent. `pippin remote agent rotate <name> --token-file <path>` issues a new one at once; the old one stops working.
- **Revoke.** `pippin remote agent revoke <name>` cuts an agent off on its next request. `pippin remote disable` stops the server, turns Serve off and removes every token.

A Hermes profile points at it in `config.yaml`, with the token in that profile's `.env`:

```yaml
mcp_servers:
  pippin:
    url: "https://your-mac.your-tailnet.ts.net:8448/mcp"
    headers:
      Authorization: "Bearer ${PIPPIN_TOKEN}"
```

The Mac must be awake and online. When it is not, calls fail with a connection error; Pippin has no queue and nothing runs later. Agents should treat a write whose answer never arrived as unknown and check before trying it again (Pippin's idempotency keys make a retried write safe).

## Making it public is not supported

Publishing Pippin to the internet is not supported. Tailscale Funnel is gone, and the server refuses any request that came through one (403), even with a valid token. Cloud services cannot reach Pippin. Use a client on this Mac, or an agent on your own network.

`--public-url` still exists for an owner who runs a private HTTPS proxy of their own in front of `http://127.0.0.1:8790`:

```bash
pippin remote setup --public-url https://pippin.internal.example.com
```

Pass `--public-url` instead of `--serve-port`: they are two ways to publish, and setup refuses both together. The URL must be an `https://` origin with no path. Setup then prints the next step, "Point your private HTTPS proxy at http://127.0.0.1:8790", and does not touch Tailscale. The address works only as long as the proxy keeps it private. Pointing a proxy at the public internet is not supported.

## Run it by hand

The LaunchAgent runs:

```bash
pippin mcp-server --http 8790 --public-url https://your-mac.your-tailnet.ts.net:8448
```

With `--serve-port`, setup publishes with `tailscale serve --bg --https=<port>` and adds `--agent-tokens` (and `--no-oauth` with `--agents-only`). Logs go to `~/.config/pippin/remote.log`. The server speaks MCP Streamable HTTP at `/mcp` (protocol versions 2025-03-26 through 2026-07-28; 2024-11-05 clients used the older HTTP+SSE transport, which it does not serve) and serves its OAuth metadata at `/.well-known/oauth-protected-resource` and `/.well-known/oauth-authorization-server`.
