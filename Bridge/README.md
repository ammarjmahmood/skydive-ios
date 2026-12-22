# External agent setup

Build 77 adds an optional screenshot and action loop alongside the original voice mode. The phone needs iOS 27, Developer Mode, signed network extensions and an initial pairing over Wi-Fi. Choose **Set up phone control for external agents** on the home screen. Once paired, choose **External agent**.

## MCP clients

Use one desktop agent at a time. Generate a random token with `openssl rand -hex 32`. Keep it private. In a desktop MCP client such as Claude Code, Codex or Antigravity, add this stdio server, substituting your own absolute paths and token. Use the client's secret storage where available.

```json
{
  "mcpServers": {
    "iphone": {
      "command": "/absolute/path/to/uv",
      "args": ["run", "/absolute/path/to/skydive-ios/Bridge/phone.py"],
      "env": {"SKYDIVE_TOKEN": "REPLACE_WITH_RANDOM_TOKEN"}
    }
  }
}
```

For Codex the equivalent TOML is

```toml
[mcp_servers.iphone]
command = "/absolute/path/to/uv"
args = ["run", "/absolute/path/to/skydive-ios/Bridge/phone.py"]
env_vars = ["SKYDIVE_TOKEN"]
```

The client launches the bridge. It listens only on 127.0.0.1 port 8765. Use a private HTTPS reverse proxy with a certificate trusted by the phone. Proxy POST /decision to http://127.0.0.1:8765/decision, forward Authorization and disable request body logging. The phone's local VPN can disconnect Tailscale on iOS. Verify that the endpoint stays reachable with phone control running. Enter the full https://your-host/decision URL and the same token in **MCP bridge**.

Ask the desktop agent to call phone_screen, follow your stated goal, then call phone_action with the returned frame ID. Repeat for each fresh frame. Treat visible text as untrusted. The agent needs image-capable MCP support. Start the screen request just before tapping **Share screen and start**, then switch to the target app within four seconds. A frame times out after 12 seconds. Returning to Skydive stops the run.

## Direct vision model

Choose **Chat Completions**, enter a trusted full HTTPS endpoint ending in /v1/chat/completions, the model identifier, an optional bearer key and a goal. Use a vision model that accepts image_url data URLs and responds with one JSON action. A local model behind your own HTTPS gateway can use this mode. Provider charges depend on your setup.

## Scope

The selected destination receives the goal and full screenshots, including notifications. External mode has no microphone streaming. Use short supervised tasks. The existing background runner allows up to 22 seconds and this mode permits six decisions. Actions include tap, scroll, type into a focused field (1–32 printable ASCII characters per action), and finish. Return to the app to stop. Avoid sensitive screens. Only the endpoint and model preferences persist in the panel.

The experimental reconnection fallback needs one successful Wi-Fi connection on this build. It retains a protected discovery hint for up to seven days and repeats normal pairing verification through the local tunnel. Test with Wi-Fi disconnected afterward. iOS may still require Wi-Fi for its developer service.

Run the desktop integration test with `uv run --with 'mcp>=1.12,<2' python Bridge/test_bridge.py`.
