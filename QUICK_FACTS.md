# Quick facts: thalovant-swift-sdk

| Fact | Value |
| :--- | :--- |
| Package | ThalovantSDK (Swift Package Manager) |
| Version | 0.13.10 (VERSION) |
| Public surface | ThalovantClient, ThalovantControlPlane (Sources/ThalovantSDK) |
| Parity | consumer of the Python reference; newest acknowledged digests `3d1da709c8ed` (Python main) and `afabee10879a` (thalovant-python-sdk #134) in `contracts/sdk-parity.json` |
| Chat apps (`/v1/bridges`) | not covered (`chat-apps` not applicable); see the Python, Node, Go or Rust SDK or the MCP server |
| Release | merge to `main` with release-relevant changes -> `auto-release.yml` |
| Sign-in | `interactiveLogin()` (browser when the machine has one, else device login), `browserLogin()` (PKCE on `http://127.0.0.1:<port>/callback`), `loginWithBrowser()` (device login, unchanged), `NativeSignIn` (apps) |
| Browser sign-in files | `Sources/ThalovantSDK/BrowserLogin.swift` (API, URL, config, chooser), `Sources/ThalovantSDK/Loopback.swift` (POSIX listener, callback rules) |
| Browser sign-in platforms | macOS and Linux; unavailable on iOS, tvOS, watchOS, visionOS (device login, or `NativeSignIn` + `ASWebAuthenticationSession`) |
| SDK client id | `thalovant-sdk` (`BrowserLogin.sdkClientId`); device name `thalovant-swift-sdk on <hostname>` |
| Shared vectors | `Tests/ThalovantSDKTests/Fixtures/*.json`, `browser-login-vectors.json` included (119 cases); results in `contracts/conformance-results.json` |

**Managed hub recovery.** `ask` normally waits 12 seconds. Only a matching recovery notice before any answer grants up to 45 additional seconds once. An explicit `timeout` or cancellation still limits the call. On a `HubSession` that includes waiting for the call before it and connecting: a question whose `timeout` passes first is not sent. The client never repeats the command.

## A send that waits for no answer (0.13.9)

| Fact | Value |
| :--- | :--- |
| Calls | `emit`, `reply`, `sendUtterance`, `sendAction`, `sendCode`, `propagate`, `escalate`, `broadcast` on `ThalovantClient`; the sends of `ThalovantConversation`; `HubSession.emit`, `reply`; `HiveMindWSSTransport.send`, `emitBus` |
| Returning means | the frame is written and the hub holds the session, not that the hub acted on it. One exception: a call the caller cuts short with `close()` returns without the hub's confirmation, unless a refusal had arrived |
| Session known to be held | KK handshake; a frame from the hub under the session's keys; link still open 750 ms after the handshake |
| Hub refused this client's key | `ThalovantConnectionError`, `.refused`, `clientKeyRejected` (`keyFolder`, `otherKeyFolder`) |
| Hub refused otherwise / link closed otherwise | kind `.refused` / kind `.other` |
| Added wait | about 750 ms from the handshake on a silent link just opened with XX; 0 otherwise; never more than 11 s, then an error |
| Health | `healthcheck` throws the refusal; `doctor` fails `connect` with it; `ThalovantHealth.confirmed` |
| Code | `sendConfirmed`, `LinkLifetime`, `HiveMindWSSTransport.watchSettleWindow` (`Transport.swift`); `ThalovantClient.publish` (`Client.swift`) |
| Tests | `SentMeansAcceptedTests`, `LinkVerdictTests` |
