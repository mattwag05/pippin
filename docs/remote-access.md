# Remote access: Claude Cowork, Claude Duet and claude.ai

Pippin runs on your Mac, because that is where Mail, Calendar and the rest live. Claude Code, Claude Desktop and Cowork sessions that run on your Mac start Pippin directly (see [mcp-server.md](mcp-server.md)). Claude Duet, cloud Cowork sessions and claude.ai run on Anthropic's servers, so they need a URL that reaches your Mac. `pippin remote` sets that up.

| Client | How it reaches Pippin |
|---|---|
| Claude Code, Claude Desktop | Local: plugin, `.mcpb` extension or `claude mcp add` |
| Cowork running on your Mac | Local: the Pippin plugin or extension |
| Cowork in the cloud, Claude Duet, claude.ai, Claude mobile | Remote: `pippin remote setup` and a custom connector |

## What you need

- Pippin installed with `make install` or Homebrew, and `pippin permissions` answered once. macOS ties those permissions to the binary's path, and `brew upgrade` changes it, so Homebrew users run `pippin permissions` again after each upgrade. `make install` keeps one path.
- [Tailscale](https://tailscale.com) on the Mac, signed in. On the free plan you can turn on Funnel, which publishes one port of your Mac at an `https://<name>.ts.net` address. In the Tailscale admin console, turn on **MagicDNS** and **HTTPS certificates** (DNS page), and allow **Funnel** for this device (Access controls). The first `pippin remote setup` prints a link to that page if Funnel is still off.
- Your Mac awake and online when Claude calls Pippin. A sleeping Mac answers nothing.

## Set it up

```bash
pippin remote setup
```

It prints a URL like `https://your-mac.your-tailnet.ts.net/mcp`. Then:

1. In Claude, open **Settings > Connectors**, choose **Add custom connector**, and paste the URL.
2. Click **Connect**. A browser page shows a six-character code, and a dialog opens on your Mac.
3. Type the code from the browser into the dialog and click **Connect**. If a dialog appears when you did not start a sign-in, click **Deny**.

The connector now works in claude.ai, Cowork, Duet and the Claude apps that share your account.

By default remote clients get the 45 read-only tools: they can read mail, events, reminders, contacts, notes, messages and memos, but they cannot send, create, change or delete anything. To allow changes:

```bash
pippin remote setup --allow-writes
```

Writes still go through Pippin's [safety gate](safety-model.md): rate limits, the action log and undo apply, and sends and deletes need a second call with a confirm token. That token goes back to the same model, so it forces a preview but is not a human check: with `--allow-writes`, Claude can send mail without asking you on the Mac. Use it only if you trust the agent with that.

## Manage it

```bash
pippin remote status          # URL, whether the server runs, how many clients are connected
pippin remote list            # clients you approved, with when they last called
pippin remote revoke <id>     # disconnect one client; it must be approved again
pippin remote revoke --all
pippin remote disable         # stop the server, turn Funnel off, disconnect everyone
```

## How it is protected

Your Mac's data becomes reachable from the internet, so every layer assumes the URL is public.

- **Approval on the Mac.** A client gets access only after someone types, into a dialog on this Mac, the random code that the sign-in page shows in the browser. A stranger who starts a sign-in sees the code but not your dialog, and you see the dialog but not their code, so a stray click cannot let them in. One sign-in can wait at a time, and a wrong code, a denial or a timeout blocks new ones for 30 seconds. If the dialog cannot be shown at all (macOS refuses dialogs to some background launches, AppleScript error -1713), that is not counted as a denial: the client gets `temporarily_unavailable`, the server log names the cause, and the same 30-second wait applies.
- **Claude clients only, by default.** Sign-ins are accepted only from clients whose metadata lives on `claude.ai` or `claude.com`, and Pippin fetches nothing from other hosts. `--client-hosts` adds others (`*` allows any public host).
- **Standard OAuth.** Sign-in uses OAuth 2.1 with PKCE (S256), client identity from a Client ID Metadata Document fetched over HTTPS, and tokens bound to this server. Access tokens last one hour. Refresh tokens rotate on every use. Reusing an older one revokes the client; a second refresh with the token just replaced, within 30 seconds, is only refused, since Claude can refresh twice at once.
- **Nothing reusable on disk.** `~/.config/pippin/remote-grants.json` (mode 0600) holds only SHA-256 hashes of tokens.
- **Local only.** The server listens on 127.0.0.1. Only the tunnel reaches it, and the tunnel provides HTTPS.
- **Read-only by default**, as above. `--apps` narrows the tool groups further.
- **Request checks.** Requests addressed to another host name or sent from a web page (an `Origin` header) are refused, bodies are capped at 1 MB, and MCP headers must match the request body.
- **Untrusted content.** Tool results that carry text written by other people are marked untrusted, as on every Pippin transport ([mcp-server.md](mcp-server.md#untrusted-content)).

What it does not protect against: someone who can see your browser and type into your unlocked Mac, and a Claude account that is itself compromised. Revoke clients you no longer use.

## Another tunnel

Funnel publishes a whole port. If port 443 on your Tailscale name already serves something (`tailscale serve status` shows it), `pippin remote setup` stops rather than publish that service too. Then use any HTTPS tunnel that forwards to `http://127.0.0.1:8790`, such as a [Cloudflare Tunnel](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/) on a domain you own, and pass its address:

```bash
pippin remote setup --public-url https://pippin.example.com
```

Claude only connects on port 443, so the tunnel must serve the default HTTPS port.

## Run it by hand

`pippin remote setup` installs a LaunchAgent (`com.mattwag05.pippin.remote`) that runs:

```bash
pippin mcp-server --http 8790 --public-url https://your-mac.your-tailnet.ts.net
```

Logs go to `~/.config/pippin/remote.log`. The server speaks MCP Streamable HTTP at `/mcp` (protocol versions 2025-03-26 through 2026-07-28; 2024-11-05 clients used the older HTTP+SSE transport, which it does not serve) and serves its OAuth metadata at `/.well-known/oauth-protected-resource` and `/.well-known/oauth-authorization-server`.
