# FAQ: thalovant-swift-sdk

**Why does connecting throw "Refusing ws:// to ..."?**
The hub's address is `ws://` on another machine, and the access key is part of the URL: anyone between you and the hub could read it. Nothing was sent. Give the identity a `wss://` endpoint. If the hub has none and you trust the network, pass `allowCleartext: true` to `ThalovantClient`, `HubSession` or `HiveMindWSSTransport`. `localhost`, 127.0.0.0/8 and `::1` need nothing; any other name for your own machine does, because no name is resolved. To catch it, test `error.cleartextRefused` on `ThalovantConnectionError`: its `kind` is `.other`, and trying again never helps. `HubSession.run()` throws it at once. Code: `HiveWire.authorizedEndpoint` and `isLoopbackHost` (`Sources/ThalovantSDK/Wire.swift`). Tests: `CleartextRefusalTests`.

**`emit` returned. Did the hub act on the message?**
Not necessarily. Returning from `emit`, `reply`, `sendUtterance`, `sendAction`, `sendCode`, `propagate`, `escalate` or `broadcast` means the message was written and the hub holds the session. A hub can still drop or deny a message without closing, and a refusal later than 750 ms after the handshake is not seen. If you call `close()` while the call waits, it returns without the hub's confirmation. Use `ask` when the answer matters. Code: `sendConfirmed` and `LinkLifetime` (`Sources/ThalovantSDK/Transport.swift`).

**Why does `emit` or `sendUtterance` throw "The hub refused this client's Noise key"?**
The hub pins the first Noise key a connection shows it and refuses any other. An identity copied without its key folder gets a new key, and the hub closes the link when it sees it. Until 0.13.9 these calls returned as if the message had gone out. The error's `keyFolder` and `otherKeyFolder` say where to look: point `ThalovantFileNoiseStore(directory:identityScope:)` at the folder that holds the key the hub trusts, or pair again.

**Why is the first `emit` on a new connection slower than the next ones?**
Only with a key the hub has not seen. The hub accepts such a key with silence and refuses it by closing, so the first send returns about 750 ms after the handshake, or as soon as the hub sends anything. The message is written before the wait. Later connections use KK, whose answer is the hub's verdict.

**`connected` is true. Is the link healthy?**
Only if `confirmed` is true as well. `connected`, `handshakeComplete` and the phase `ready` say this side finished the handshake; the hub may still close the link. `healthcheck` (`Sources/ThalovantSDK/Runtime.swift`) waits for the hub's side and throws the refusal.

**What happens to a question when the connection drops?**
If the link was up and drops, `ThalovantClient.ask` waits up to 6 seconds (less if the caller's timeout is shorter) for it to come back and sends the question then. If the link goes after any part of the question was written, the call fails and the question is not sent again: it may already have run. Ask again only if running it twice is harmless.

**How long until a dead connection is noticed?**
About 30 seconds at most, once the last message has come in. The client pings the hub after 20 seconds without a message and gives it 10 seconds to send anything (`Sources/ThalovantSDK/Pings.swift`). A handler of yours that blocks puts this off until it returns, and nothing runs while the system keeps the app suspended.

**What happens when the computer or phone sleeps or changes network?**
`HubSession.run()` (`Sources/ThalovantSDK/Session.swift`, `Moves.swift`) replaces the connection. Measured on a laptop: about 2 to 3 seconds after a new network, and about one second after a sleep of more than 20 seconds. A VPN counts when it changes the address the computer goes out from. It waits for a question under way to end first. It looks only while it runs, so an app that iOS has suspended notices when it runs again. A `ThalovantClient` on its own, or a session you keep with `probe()`, finds out by its ping, within about 30 seconds of running again. Looking sends nothing and does not raise the iOS local network prompt. Tested in `MovesTests`.

**Can I manage chat apps (Telegram, Discord, Matrix, Mattermost, Twitch bridges) with this SDK?**
No. Chat apps are managed from the console, the Python, Node, Go and Rust SDKs, or the MCP server. `contracts/sdk-parity.json` records the `chat-apps` capability as not applicable here.

**Why does this repository change when the Python SDK adds a feature?**
The Python SDK is the parity reference. Each consumer records the reference digest it has reviewed, and answers every capability, in `contracts/sdk-parity.json`; the reference cannot release until every consumer has.

**How does a command-line tool or a Mac app sign in?**
`try await api.interactiveLogin()`. On a machine that can show a browser (macOS, or Linux with `DISPLAY` or `WAYLAND_DISPLAY`, and never with `CI`, `SSH_CONNECTION` or `SSH_TTY` set) it calls `browserLogin()`: PKCE on a loopback redirect to `http://127.0.0.1:<port>/callback`. Otherwise it uses a device login. `InteractiveLoginOptions(method: .browser)` or `.device` forces one. See `Sources/ThalovantSDK/BrowserLogin.swift`.

**Why browser sign-in instead of the device code?**
A device code can be passed on: somebody reads it off one screen and types it in anywhere (device-code phishing). With a loopback redirect, the browser that approves hands the code to its own computer's `127.0.0.1`, so a link or code sent to someone on another computer delivers nothing to the sender. A forwarded callback port (`ssh -L`) or another user of the same computer can still complete one.

**Does browser sign-in work on iOS?**
No. `browserLogin()` is unavailable on iOS, tvOS, watchOS and visionOS, and `interactiveLogin()` uses a device login there. An app signs in with `NativeSignIn` and `ASWebAuthenticationSession`, as `thalovant-ios` does.

**The browser did not open. What now?**
The URL is always shown as well. Without a `prompt` it is printed, the URL on the next line: `Opening your browser to sign in to Thalovant. If it does not open, visit:` when the browser is opened, or `To sign in to Thalovant, visit:` with `openBrowser: false`. Open it in any browser on the same machine. `BrowserLoginOptions(prompt:)` receives the URL instead of the print, so a tool that passes one must show it; `opener:` opens it your own way.

**My sandboxed Mac app's browser sign-in fails before the browser opens.**
Listening on `127.0.0.1` needs the `com.apple.security.network.server` entitlement in a sandboxed macOS app. Without it the listener cannot start, so `browserLogin()` throws, and so does `interactiveLogin()` (`method: .auto`, the default) whenever it picks browser sign-in (the API offers it, so its configuration is usable). When it picks a device login instead (a 404 or an unusable configuration), no listener is started and the entitlement is not needed. The shared contract keeps a listener that cannot start an error rather than a silent device login. Add the entitlement, or use `InteractiveLoginOptions(method: .device)`, or `NativeSignIn` with `ASWebAuthenticationSession`.

**How do I keep my hostname off the consent page?**
Pass an empty `deviceName` (`""`). Nil gets the default, `thalovant-swift-sdk on <hostname>`; an empty name sends none, to a browser sign-in or, through `interactiveLogin`, to a device login.

**What does a browser sign-in throw?**
Denied: `ThalovantDeviceLoginError.denied`. No answer within the timeout (300 s by default): `ThalovantDeviceLoginError.expired`. These are the device login's own types, and their messages still say "device sign-in". A refused exchange: `ThalovantApiError` with status 400 and detail `invalid_grant`. An API without browser sign-in: `ThalovantApiError` with status 404, which `interactiveLogin()` (`method: .auto`, the default) turns into a device login before anything is opened.

**Is a tab from another sign-in a problem?**
No. A callback with a missing or wrong `state` gets a 400 and the wait goes on. Only the first callback with this sign-in's state is accepted. After that the port stops listening.

## Does `print(result)` of a create result show the access key?

Not from 0.13.3: `"\(result)"`, `String(reflecting:)` and `dump()` show the redacted view. 0.13.2 printed the raw hub and client records. Use `result.asJSON(includeSecrets: true)` on purpose to persist an identity.

**Managed hub recovery.** `ask` normally waits 12 seconds. Only a matching recovery notice before any answer grants up to 45 additional seconds once. An explicit `timeout` or cancellation still limits the call. On a `HubSession` that includes waiting for the call before it and connecting: a question whose `timeout` passes first is not sent. The client never repeats the command.
