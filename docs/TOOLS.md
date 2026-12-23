# Build your own tool

A tool gives the assistant something new it can do. It is a folder with a `tool.json` and a program in any language, or an existing [MCP](https://modelcontextprotocol.io) server. You do not need to change or build the app.

Open **Tools > Your own tools** and click **Add Example** to get a working one.

## A folder

```
text-count/
  tool.json
  run.sh
```

```json
{
  "id": "text-count",
  "name": "Text count",
  "version": "1.0",
  "author": "Your name",
  "description": "Counts the words and characters of a text.",
  "command": ["run.sh"],
  "access": {},
  "tools": [
    {
      "name": "count",
      "description": "Count the words and characters of a text exactly",
      "parameters": {
        "type": "object",
        "properties": { "text": { "type": "string", "description": "The text to count" } },
        "required": ["text"]
      }
    }
  ]
}
```

| Field | Meaning |
|---|---|
| `id` | Same as the folder name: lowercase letters, digits, `-` and `_`, at most 32 |
| `command` | Program and arguments. A file in the folder, a full path, or a program found on the usual paths |
| `mcp` | Instead of `command` and `tools`: the command that starts an MCP server (stdio) |
| `tools` | 1 to 20 functions. `parameters` is JSON Schema. Write the description for the model: say when to use it |
| `access` | What the tool needs, see below. Leave out what you do not need |

The program starts again for every call. It gets one JSON object on **stdin**:

```json
{ "tool": "count", "arguments": { "text": "Hello there" } }
```

It writes plain text to **stdout**; the model reads at most the first 6,000 characters. If something goes wrong, write one clear sentence to **stderr** and exit with a code other than 0. A call may take 60 seconds.

## Access

A tool runs in a macOS sandbox. Without `access` it has no internet, cannot read the user's files, the Keychain or other apps, and can only write in its own data folder.

```json
"access": { "network": true, "read": ["~/Documents/Invoices"], "write": ["~/Desktop"] }
```

| Key | Gives | Asks permission during use |
|---|---|---|
| nothing | Only what the model passes in | No |
| `read` | Reading these files and folders | No |
| `write` | Reading, changing and deleting there | Yes |
| `network` | The internet and the local network | Yes |
| `full` | No sandbox at all. Users get a strong warning; avoid it | Yes |

MCP servers always ask permission. The user sees this list before turning the tool on.

Useful variables: `AIPT_TOOL_DATA` (own folder to keep data, also `HOME` inside the sandbox) and `AIPT_LANG` (`en` or `nl`). A program installed inside the home folder, such as Node through nvm, needs that folder in `read`.

## An MCP server

Add it under **Your own tools > Add an MCP server**, or make a folder with:

```json
{ "id": "weather", "name": "Weather", "mcp": ["npx", "-y", "@example/weather-mcp"], "access": { "network": true } }
```

Both the current protocol and the older one with `initialize` work. Only local servers over stdio are supported, not remote ones.

## Good to know

- A new tool is **off** until the user turns it on. If any file changes, it turns off until it is approved again. Keep caches in `AIPT_TOOL_DATA`, not in the tool folder.
- An online provider only gets tools when the user allows personal data for that provider.
- A bot only gets your tool when the user gives it that right.
- Links (symlinks) in a tool folder are refused.
- Test without the app: `echo '{"tool":"count","arguments":{"text":"a b"}}' | ./run.sh`

## Share it

Put the folder in a public GitHub repository with the topic **`aipt-tool`** and say in the README what it does and which access it needs. Users download it and choose **Install from Folder**. Your tool is yours: pick your own licence.

Tools are not reviewed by us. Only turn on what you trust.
