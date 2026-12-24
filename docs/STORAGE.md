# Where your data is

| What | Where |
|---|---|
| Settings and bots | `~/Library/Application Support/AI PowerTools/Settings.json` |
| Conversations | `~/Library/Application Support/AI PowerTools/Assistant/conversations.sqlite` |
| Memory | `~/Library/Application Support/AI PowerTools/Assistant/memory.sqlite` |
| Copies made before an update | `~/Library/Application Support/AI PowerTools/Assistant/Backups/` |
| Sticky notes and voice memos | `~/Documents/AI PowerTools`, or the folder you chose |
| Keys and passwords | Keychain |

The databases, their copies and the settings file are readable only by you. Nothing here depends on where the app is installed.

## Updates

Each database has a version number (`PRAGMA user_version`). When a new version of the app needs another layout it checks the database, puts a complete copy in `Backups`, and then changes everything or nothing. Copies are never overwritten or removed by the app. An older app refuses data from a newer one, from the version that introduced this check on; 3.5 and earlier do not check.

Settings that cannot be read are kept next to the original as `Settings (unreadable …).json`.

These copies protect against a failed update, not against a lost or broken Mac. Use Backup in the app for that.

## Putting back a copy

Quit AI PowerTools and other programs that use its memory, then run:

```bash
"/Applications/AI PowerTools.app/Contents/Resources/powertools-assistant" --restore conversations   # or: memory
```

It takes the newest copy that passes SQLite's own check. What was there moves to `Backups` as `replaced-…`; it is not deleted. Everything after the copy was made is only in that file.

## Changing the layout (developers)

Add one step at the end of `steps` in `STORE` (`engine/src/db.rs` or `memory.rs`). Never edit a released step.
