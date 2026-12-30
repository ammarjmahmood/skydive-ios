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

## Reconnecting on cellular

Build 86 keeps the local VPN and pairing verification on both network paths. On Wi-Fi, run **Settings → Test phone control** on the unlocked iPhone to save a verified discovery record. The app keeps this record in its protected cache for up to seven days. Clearing the cache or changing the pairing can require another Wi-Fi test.

On cellular, a valid record lets Skydive try verification without waiting for Bonjour. A corrupt, expired or mismatched record cannot make the device reachable. iOS can still refuse the connection. The [LocalDevVPN cellular issue](https://github.com/jkcoxson/LocalDevVPN/issues/31) describes a similar limitation. If the cellular test fails, connect to Wi-Fi or try another device’s hotspot. Keep the existing pairing.

To test on a phone, end the Wi-Fi session, switch Wi-Fi off in Settings, wait for LTE or 5G, then run **Test phone control** again. Reconnect Wi-Fi and repeat. The phone check opens a local screen capture session without starting a voice session.

On cellular, the app checks the VPN route again after 900 ms if the route is missing or points to another interface. It never retries authentication failures. A connection failure is classified using changes in the tunnel’s handshake counters during this attempt. The Debug app stores only the latest cellular result label in `Library/Caches/LastCellularCheck.txt`. This file contains no pairing data, addresses, screen or audio.

## Testing changes

After bootstrap on a Mac, run `bash Scripts/test-cellular-discovery.sh` and `bash Scripts/test-reconnect.sh`. To run both suites inside a booted simulator, use `bash Scripts/test-simulator.sh <simulator-UDID>`. The tests exercise discovery and reconnect logic with simulated network and device responses. They cannot confirm carrier behavior.

A Debug launch with the environment variable `SKYDIVE_PAIRING_TEST` set to `wifi` or `cached` checks the selected discovery path on a paired iPhone. Both use the embedded tunnel and stop after Pair Verify. The cached check disables Bonjour fallback so live discovery cannot mask a cache failure. The result in `Library/Caches/LocalPairingCheck.txt` contains the test mode and a status or error code. Relaunch normally after the check.

Run the desktop integration test with `uv run --with 'mcp>=1.12,<2' python Bridge/test_bridge.py`.
