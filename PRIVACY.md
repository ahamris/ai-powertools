# Privacy

AI PowerTools has no server and collects nothing. This is everything that can leave your Mac, and only if you turn it on:

| What | Where to | When |
|---|---|---|
| Your question, attachments and Mac status | The AI provider you chose | When you send a message |
| Calendar, tasks, notes, memory | The AI provider you chose | Only with "May use my calendar, tasks, notes and memory" on, and only when the assistant needs it |
| A request for your public IP address | Cloudflare | Only with "Show my public IP address" on |
| VPN traffic | Your NetBird server | Only with VPN profiles on |

- Conversations with a local model are never sent to an online provider, even if you switch later.
- Apple Intelligence uses the on-device model only, never Private Cloud Compute.
- A model server counts as local only when its address is this Mac itself.
- Dictation, transcription and text recognition use Apple's on-device recognition.

## Where your data is

- Conversations, memory, settings and saved tabs: `~/Library/Application Support/AI PowerTools`
- Sticky notes and voice memos: the folder you choose, by default `~/Documents/AI PowerTools`
- API keys: the macOS Keychain
- Log, without message contents: `~/Library/Logs/AIPowerTools.log`

Delete these and nothing is left.
