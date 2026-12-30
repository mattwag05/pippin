# Privacy

Pippin runs on your Mac. There is no Pippin account, no Pippin server and no telemetry. The project's maintainer receives none of your data.

## What Pippin reads

Only the apps you allow in macOS: Mail, Calendar, Reminders, Notes, Contacts, Messages and Voice Memos. You can take each permission back in System Settings > Privacy & Security.

## Where it goes

- **To your agent.** Pippin answers the agent you connect. If that agent uses a cloud model, what it reads through Pippin goes to that model's provider, under that provider's terms. You can limit which apps, accounts, calendars, lists and conversations an agent sees.
- **To an AI provider, only for optional features.** Summaries, voice memo transcripts and similar features use a model on your own Mac by default. If you set up an outside service for them, it receives the text or recordings they work on. An agent can use an outside service only if you list it.
- **To people you write to.** Mail that you approve is sent by the Mail app, through your own mail account.
- **Over your own network, only if you turn it on.** Remote access is off by default and stays inside your own Tailscale network.

Pippin does not sell data or share it with anyone else.

## What Pippin keeps, and for how long

Everything it keeps is on your Mac, in your user folder:

- Settings, the safety policy and approved agents, until you delete them. Agent tokens are stored only as hashes.
- Copies of mail text, message details and voice memo transcripts, and an index of your contacts, kept to make later reads faster, until you delete them.
- Output of background jobs, and attachments you or an agent saved.
- A log of the changes agents asked for. It leaves out message bodies, but it does hold recipients, subjects, titles and ids.
- What an edit replaced, so that it can be undone.
- Results of recent changes, for 24 hours, so that a repeated request is not carried out twice.

The [security page](SECURITY.md#files-pippin-writes) lists the files. Deleting them deletes the data. Removing Pippin does not delete them for you.

## Questions

Open an issue on GitHub, without private details. To report a security problem, use the private report on the repository's Security tab.

Pippin is an independent open-source project and is not affiliated with Apple.
