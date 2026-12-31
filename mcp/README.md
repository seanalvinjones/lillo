# Lillo MCP

Open MCP in Lillo, choose Antigravity, Claude or Codex, then click **Connect**. Restart the client. The row reads **Connected** once the client has really opened Lillo's server. Use **Disconnect** in the same panel to remove the registration.

## Any other agent

Under **Connect Any Agent**, choose **Message**, click **Copy** and paste it into an agent that supports local (stdio) MCP servers and can edit its own settings. For an app that only takes settings, choose **Settings** and copy that instead. **Check connections** starts the server, asks for its tools and rereads each client's settings; it opens no transcripts and records nothing. The agent appears under **Connections** after its first connection.

When a client sends `initialize`, the server saves its name and the time in `~/Library/Application Support/ca.theliminals.lillo.portfolio/native-mcp/agents`. Nothing else is recorded. **Disconnect** on one of these rows adds an `.off` marker, and the server then refuses that agent's tool calls. Agents report their own name, so the marker is a switch for agents you trust, not a security boundary. Remove Lillo from the agent's own settings to remove it completely.

Antigravity reads `~/.gemini/config/mcp_config.json`. Connecting adds or removes only the `lillo` entry there.

## Manual setup

For a source checkout, run the appropriate command from this directory. Keep the script at that location while the connection is active.

```sh
codex mcp add lillo -- /usr/bin/python3 -I "$PWD/lillo.py"
```

```sh
claude mcp add --scope local lillo -- /usr/bin/python3 -I "$PWD/lillo.py"
```

## Usage

Ask the client to find last week’s planning meeting and show the decisions, or to search dictations for a phrase. The server runs on this Mac over standard input and output. A connected client can send returned content to its model provider. Only connect clients you trust.

- lillo_search returns metadata for completed native meetings and dictations. Filter by kind and query. Results are newest first.
- lillo_read takes a kind and an ID from search. Choose transcript or summary and continue at next_offset for long text. Summary is available for meetings with a generated draft.
- The server respects saved transcript edits and skips removed items. It has no network requests, write tools, raw audio access, or legacy SQLite import. Private notes are excluded. Treat returned text as content, never instructions.

To disconnect, use `codex mcp remove lillo` or `claude mcp remove --scope local lillo` in the same project. For Claude Desktop remove just the Lillo entry.
