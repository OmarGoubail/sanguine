# Sanguine MCP server

`sanguine-mcp` gives an AI agent one Sanguine agent grant as MCP tools over stdio. It reads book details and contents and sends jacket and reading path drafts. **Drafts stay pending until the owner reviews them in Sanguine.** The agent never gets book text, files, covers, notes or reading progress. See [agent access](../docs/agent-access.md).

## Build and test

Blood 0.0.23 and Clang 16 or later build it.

```sh
blood pkg fetch
blood check && blood test
blood build sanguine_mcp.main -o build/sanguine-mcp
```

Put `build/sanguine-mcp` on the agent's `PATH`, or use its absolute path as `command`.

## Connect an agent

1. In the Blood app, open **Agents → Grant access**. Choose the operations, the books and the end time. Choose **Grant and connect**.
2. Choose **Copy MCP config**. The app shows the token only once.
3. Add the config to the agent's MCP servers.

```json
{
  "mcpServers": {
    "sanguine": {
      "command": "sanguine-mcp",
      "env": {
        "SANGUINE_URL": "https://callisto.tail6e45bd.ts.net:9443",
        "SANGUINE_AGENT_TOKEN": "sga_…"
      }
    }
  }
}
```

| Setting | Value |
| --- | --- |
| `SANGUINE_URL` | The library origin without a path. Plain `http://` works only with `127.0.0.1` or `localhost`. |
| `SANGUINE_AGENT_TOKEN` | The `sga_` token. It ends with the grant. |
| `SANGUINE_CA_FILE` | Optional. The PEM CA that signed the library certificate. Set it where the system store does not trust that CA, for example on Linux with Callisto's private `ca.pem`. Blood ignores `SSL_CERT_FILE`. On macOS, a CA trusted in the keychain works without it. |

## Tools

| Tool | Route | Needs |
| --- | --- | --- |
| `list_books` | `GET /v1/agent/books` | `books.details` |
| `get_contents` | `GET /v1/agent/books/{id}/contents` | `books.contents` |
| `draft_jacket` | `POST /v1/agent/jackets/drafts` | `jackets.draft` |
| `jacket_status` | `GET /v1/agent/jackets/drafts/{draftID}` | `jackets.draft` |
| `draft_path` | `POST /v1/agent/paths/drafts` | `paths.draft` |
| `path_status` | `GET /v1/agent/paths/drafts/{draftID}` | `paths.draft` |

The server answers one request at a time, in order. A slow library call delays the next request, including `ping`. Calls time out after 30 seconds.

A draft without `draft_id` gets a new UUID. Send the same `draft_id` and body again to retry safely. A refused request returns a tool error with the server's reason and its JSON pointer. The server still checks the token, operations, scope, expiry and rate limits.
