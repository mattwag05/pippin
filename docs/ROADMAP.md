# Roadmap

Tracked in [beads](https://github.com/gastownhall/beads): run `bd ready` to see actively claimable work. Near-term candidates: pippin-lei9 (live-verify `pippin remote setup` LaunchAgent and Tailscale Serve path on a real tailnet) and pippin-2ajx (sign-in dialog spam cooldown, declined once but worth revisiting).

The original v0.x roadmap (mail watch, triage rules engine, MCP server, unified digest, REPL completion, contacts write, smart-create for calendar/reminders, plan-and-execute `pippin do`) all shipped before v0.22. There is no deferred-work section: everything once listed here is either shipped, closed as no longer applying, or tracked as a bead. The per-version record for the v0.16 to v0.22 era is in the [CHANGELOG](../CHANGELOG.md) and in [archive/roadmap/shipped-v0.16-to-v0.22.md](archive/roadmap/shipped-v0.16-to-v0.22.md); the CHANGELOG is authoritative for v0.23.0 onward.

## Past major versions

- **v2.0.0 (2026-12-07)**: MCP protocol 2026-07-28, remote access over Tailscale Serve with OAuth sign-in (`pippin remote setup`; the Funnel path was removed in 3.0.0), the Claude Desktop `.mcpb` extension, doctor exit semantics (pippin-ygdg), `search_incomplete` exit 7, contacts partial-scan honesty, notes stored title. See the [CHANGELOG](../CHANGELOG.md) for the full list.
- **v0.23.0**: the first version recorded only in the CHANGELOG.
- **v0.16.0 to v0.22.0**: [archive/roadmap/shipped-v0.16-to-v0.22.md](archive/roadmap/shipped-v0.16-to-v0.22.md).
