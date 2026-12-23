# Privacy

AI PowerTools has no server and collects nothing. This is everything that can leave your Mac, and only if you turn it on:

| What | Where to | When |
|---|---|---|
| Your question, attachments and Mac status | The AI provider you chose | When you send a message |
| Calendar, tasks, notes, memory | The AI provider you chose | Only with "May use my calendar, tasks, notes and memory" on, and only when the assistant needs it |
| A request for your public IP address | Cloudflare | Only with "Show my public IP address" on |
| Your chosen folders, encrypted on your Mac first | The S3 storage you entered | Only after you set up a backup |
| A download of the backup program restic | GitHub | Once, when you set up a backup |
| A request for shared benchmark results | GitHub | Only with "Get shared results automatically" on |
| A benchmark result: model, chip, memory, macOS version, scores | GitHub, public under your name | Only when you click Share and confirm on GitHub |
| What is on the screen of the apps you picked | The AI provider you chose | Only when a bot with that right works there and you use an online provider with access to personal data |
| Your memory, except private items | The provider of the AI tool you connected | Only with "Other AI tools on this Mac may use this memory" on |
| What a tool of your own is given | Wherever that tool sends it | Only for tools you turned on, with internet access you approved |
| VPN traffic | Your NetBird server | Only with VPN profiles on |

- Conversations with a local model are never sent to an online provider, even if you switch later.
- Apple Intelligence uses the on-device model only, never Private Cloud Compute.
- A model server counts as local only when its address is this Mac itself.
- Dictation, transcription and text recognition use Apple's on-device recognition.

## Where your data is

- Conversations, memory (`memory.sqlite`), your own tools, settings and saved tabs: `~/Library/Application Support/AI PowerTools`
- Sticky notes and voice memos: the folder you choose, by default `~/Documents/AI PowerTools`
- API keys, the storage secret and the recovery key of your backup: the macOS Keychain
- Log, without message contents: `~/Library/Logs/AIPowerTools.log`

Delete these and nothing is left.
