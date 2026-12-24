# Quick facts: thalovant-swift-sdk

| Fact | Value |
| :--- | :--- |
| Package | ThalovantSDK (Swift Package Manager) |
| Version | 0.13.6 (VERSION) |
| Public surface | ThalovantClient, ThalovantControlPlane (Sources/ThalovantSDK) |
| Parity | consumer of the Python reference; acknowledges `57c7e71f6456` (current) and `6dfb3bb31ac7` (final candidate, browser-login; Python #113 at `39e31d8`) in `contracts/sdk-parity.json` |
| Chat apps (`/v1/bridges`) | not covered (`chat-apps` not applicable); see the Python, Node, Go or Rust SDK or the MCP server |
| Release | merge to `main` with release-relevant changes -> `auto-release.yml` |
| Sign-in | `interactiveLogin()` (browser when the machine has one, else device login), `browserLogin()` (PKCE on `http://127.0.0.1:<port>/callback`), `loginWithBrowser()` (device login, unchanged), `NativeSignIn` (apps) |
| Browser sign-in files | `Sources/ThalovantSDK/BrowserLogin.swift` (API, URL, config, chooser), `Sources/ThalovantSDK/Loopback.swift` (POSIX listener, callback rules) |
| Browser sign-in platforms | macOS and Linux; unavailable on iOS, tvOS, watchOS, visionOS (device login, or `NativeSignIn` + `ASWebAuthenticationSession`) |
| SDK client id | `thalovant-sdk` (`BrowserLogin.sdkClientId`); device name `thalovant-swift-sdk on <hostname>` |
| Shared vectors | `Tests/ThalovantSDKTests/Fixtures/*.json`, `browser-login-vectors.json` included (119 cases); results in `contracts/conformance-results.json` |

**Managed hub recovery.** `ask` normally waits 12 seconds. Only a matching recovery notice before any answer grants up to 45 additional seconds once. An explicit `timeout` or cancellation still limits the call. The client never repeats the command.
