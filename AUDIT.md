# Audit

Known issues, technical debt and review decisions, each tied to the code that shows it.

## 2027-01-01 - Fixed: the access key went out unencrypted on `ws://`; `getProfile` and `listClients` were missing

Nothing in this entry was compiled or run: it was written on a machine that may not build. The tests it names have never run.

Found on `main` at `f81ce80`:

- **The access key on a cleartext link.** `HiveWire.authorizedEndpoint` (`Wire.swift:86-100`) took `ws://` for any host and put the access key in the URL's query; `HiveMindWSSTransport.connectAttempt` (`Transport.swift:705`) dialed it.
- **Two account reads missing.** The Python SDK has `get_profile` and `list_clients` (`src/thalovant/control.py:1376`, `:2931`). Nothing here read `/v1/users/profile` or listed `/v1/clients`.

Fixed:

- `authorizedEndpoint` refuses `ws://` off this machine before the key is added to the URL (`HiveWire.isLoopbackHost`, `Wire.swift`). `allowCleartext` opts in. The message names the host only. Tests: `CleartextRefusalTests`.
- The refusal is kind `.other` with `cleartextRefused` set, because a new case on `ThalovantConnectionError.Kind`, `LinkOutcome` or `LinkDecision` would break an exhaustive `switch` in callers. What treats `.other` as worth retrying here now looks at the flag: `HubSession.run()` (`keepUp`, `Session.swift`) throws it at once, a question does not wait for it (`questionWorthWaitingFor`, `Question.swift`), and `doctor()` (`Runtime.swift`) names it.
- `getProfile()` (`Account.swift`) and `listClients(...)` (`Connections.swift`). Tests: `AccountTests`.

Still open:

- **A caller's own retry loop** that reads kind `.other` as "try again" retries the refusal for ever, and so does a program that reports it to `LinkSupervisor` as `.failed`. Nothing is dialed, so no key goes out. Test `cleartextRefused` first.
- **`warm()` and `probe()` stay silent.** They swallow every failure, this one too, and a program that keeps calling them repeats the refusal at the session's retry waits. `connect()` or any call says why.
- **Two rules for "this machine".** `NativeSignIn.isLoopback` and `ThalovantControlPlane.buildRequest` accept only `127.0.0.1` of 127.0.0.0/8. They are stricter than the new rule; not touched.
- **`::ffff:127.0.0.1` is refused**, as in the Python SDK's rule. The Go SDK takes it for loopback.
- **No typed page for `listClients`.** The Python SDK returns the raw body and names none of its fields.
- **An endpoint that cannot be made into a URL is quoted whole** in the error (`authorizedEndpoint`, "WSS endpoint is not a valid URL"), a login written in it included. The access key is not in it. Older than this change.
- **A `+` in a query value is sent as it is** (`pathWithQuery`, `ControlPlane.swift`), and a server can read it as a space. It matters only for a `cursor` or an id that holds one. Older than this change, shared by every list call.
- `localhost` is trusted by name: a machine that sends it elsewhere sends the key there.

## 2026-12-26 - Fixed in 0.14.1: a link that died without a word

`Hearing.waitForSilence` (`Pings.swift`) pings after 20 seconds without a frame and gives the hub 10 seconds to send anything; `HiveMindWSSTransport.pings` (`Transport.swift`) then ends the link by the path of a broken socket. Tests: `PingTests`. Known limits:

- While a handler blocks the reader (`Hearing.reads`), the hub is never called silent: what it sent may wait behind that handler. A hub that dies then is found up to 30 seconds after the handler returns.
- A stop of the whole program or computer is not silence. The hub's 10 seconds are ten waits of one second; one that takes over half a second too long starts them again, with a new ping.
- A ping goes out beside the queue of messages, but behind what the system already took of them. A message the network needs more than 10 seconds to take can end the link. The Python SDK does the same.
- **Linux, older than this change.** `URLSessionWebSocketTask` in FoundationNetworking ends the connection on a pong it did not ask for (measured with Swift 6.3.2: a second pong to one ping, or one before any ping, gives `NSURLErrorDomain` -1005). RFC 6455 allows such a pong. No hub is known to send one.
- **Linux, older than this change.** A frame that does not fit in the system's send buffer fails (libcurl error 43), and the link ends (measured with a peer that stopped reading, after about 2.5 MB).
- An answer is told from silence by a count of what came in, not by its time: it can come within the clock tick of its ping (`Hearing.count`).
- Otherwise `sendPing` works on Linux: each handler was called once, with the pong or with an error when the connection ended.
- **Apple, older than this change.** After a link ended on this side, URLSession reports the code it was closed with here, 1001, as the close of the connection, and `LinkLifetime.closeCode` keeps it. It is no refusal code, so nothing follows from it.
- macOS runs `PingTests` in CI only. Swift 5.10's Linux container has no WebSocket in its URLSession, so there the tests use the in-memory hub alone.

## 2026-12-26 - A session follows a sleep and a new network

`HubSession.run()` replaces its link when the computer or phone moved (`Moves.swift`; `run(watching:)`, `keepUp` and `leave` in `Session.swift`; `MovesTests`). Known limits:

- Only `run()` looks. A session kept with `probe()`, or a `ThalovantClient` on its own, is left to the ping. While the system suspends the app nothing runs; the look after it resumes sees the sleep.
- A temporary IPv6 address that is renewed, or a VPN that changes one of the two addresses, replaces a link that may still have worked. It costs one reconnection, never a question. A `reply` being written at that very moment fails, as on any dropped link; one the socket had already taken is lost without a word, as on any dead link.
- A VPN that leaves both addresses alone, one that carries only some networks for example, is not noticed.
- A sleep of less than 20 seconds on the same network is left to the ping.
- **Fixed in 0.14.1.** This SDK sent no WebSocket ping, so a link that died without a move looked up until the system gave the socket up; see above.
- The old link's close is not waited for: `HiveMindWSSTransport.disconnect` cancels the socket and returns. So nothing of it is left for `close()` to cancel, and the transport protocol is internal: no caller can bring one that hangs.
- A link left behind reaches no handler from then on: all of them come off it before it closes (`HubSession.drop`).
- The Apple branches of `Moves.swift` were written on Linux and compile only in the macOS CI job.
- `reply` goes out beside an `emit` too, not only beside an `ask` (older than this change): of the two, whichever the transport takes first goes first. One caller's sends keep their order.
- Which network a link belongs to is taken just before its dial, whichever call dials (`Moves.dialling`; `HubSession.ensure`, `HiveMindBusTransport.onDial`): only a move seen after that replaces it.
- **Known.** What the `connect` function does before it returns a client counts as one dial, from its beginning: a move seen during it, the second try of a handshake included, replaces the new link even when its last socket was opened after that move. It costs one more connection.
- A sleep or a new address during a dial is seen too (`Moves.keepLooking`), without waiting for a ping; the link is replaced once it is up. A dial is not timed as a whole.
- **Fixed.** A `reply` that had chosen a link just as the session left it dialled again on that old client, beside the new link. It now fails.
- **Fixed.** A message that cannot be encoded, a number that is not finite for example, counted as a broken socket and ended the link under a question (`HiveMindWSSTransport.write`). Only that send fails now, through a session's `emit` too (`ThalovantConnectionError.unsendable`, `HubSession.call`).
- **Fixed.** A link that a question had brought up again by itself was dropped once the question was over: `run()` had seen the old one go (older than this change).
- **Fixed.** After a move, `warm()` and `probe()` still kept to the waits of the network left behind.
- **Fixed.** While `run()` waited between two attempts, a link made by another call was not watched until the wait was over, and did not end the count of refusals.

## 2026-12-25 - Fixed in 0.13.10: a dial that outlasted the question's timeout, a password with a backslash; open: closures that ignore cancellation

`HubSession.ensureForQuestion` (`Session.swift`) bounded every attempt but the first. `urlAuthority` (`Protocols.swift`) ended every authority at a backslash, so `mqtt://user:p\w@host` was returned as it was. `QuestionBudget` (`Question.swift`) now carries one deadline and one window through the session and the client, and `SendPlace` asks the time again before a message is sealed (`NoiseSocketWriter.send`). Tests: `QuestionTimeoutTests`, `QuestionDeadlineTests`, `Parity0142Tests`.

Open:

- A `connect` closure passed to `HubSession` must react to task cancellation; one that does not can still hold a question past its timeout.
- A question with a timeout under about 260 ms gets no second attempt after a dropped link (`QuestionWait.nextPause`). Kept: it is the same in every SDK, and a pause that short has no room for a redial.

## 2026-12-24 - Fixed in 0.13.9: a send returned as sent on a link the hub refused; open: questions and `connect` on such a link

`ThalovantClient.emit` returned as soon as `emitBus` had written its frame, and `HiveMindWSSTransport` counts a link as up once this side has written its last XX handshake message and its HELLO (`startReceiveLoop`, [`Transport.swift`](Sources/ThalovantSDK/Transport.swift)). A hub that pinned another key answers that by closing, and nobody read the close. `healthcheck` and `doctor` called the same link healthy. Evidence: [`SentMeansAcceptedTests`](Tests/ThalovantSDKTests/SentMeansAcceptedTests.swift), whose hub reads the message before it closes, against unfixed `main` at 3b39663.

Fixed: each connection's `LinkLifetime` holds the hub's verdict, settled once. A send takes hold of it before the write and waits after (`sendConfirmed`). The link counts as kept only when it is still open past the 750 ms and the reader has had its turn (`watchSettleWindow`), so a program that held every thread past the window still gets the refusal.

Open, by design or left for later:

- `ask` on a refused link still waits out its deadline; see `SUGGESTIONS.md`.
- `connect`, `connectWithInfo` and the phase `ready` still speak before the hub's verdict.
- A hub that drops a connection for misbehaviour (a `broadcast` without admin standing) with 1000, 1005 or 1008 within 750 ms of an XX handshake, before it sent anything, reads as a refusal of this client's key. The code alone cannot tell the two apart.
- `swift test` uses an in-memory socket. What URLSession does with a close is checked by the interoperability job (`tools/interop`), whose peer now also refuses with 1008 and with no status. The held-up-program case is not checked over URLSession.

## 2026-12-17 - Fixed: a question was lost to a short disconnect; open: one written to a dying link

A question asked while the link was down, or whose link died before its first byte, failed at once (`ThalovantClient.ask`; `Tests/ThalovantSDKTests/QuestionOverADroppedLinkTests.swift`). Fixed by a bounded wait. Still open by design: a question written to a connection that is already dead but not yet known to be, or cut mid-answer, fails and is not resent, because nothing says whether the hub ran it.

## 2026-12-15: known trade-off, slashless special-scheme text loses what precedes `@`

Redaction runs on every string a hub or client map holds, so plain text that starts like a slashless special-scheme URL, such as `https:meet me @ 5pm` or `file:notes@2026.txt`, is shortened (`https: 5pm`, `file:2026.txt`). A URL reader treats those values as userinfo plus host, so they are cut on purpose: leaking a password costs more than a mangled note. Raised by CodeRabbit on the Go and Rust pull requests; not changed.

## 2026-12-15: fixed, userinfo kept in `https:user:pw@host`

Found by CodeRabbit in the previous pull request. The URL prefix required a slash or backslash after the scheme, so for a special scheme (`http`, `https`, `ws`, `wss`, `ftp`, `file`) `https:user:pw@host` kept its password in the redacted output and the identity's printed form. `urlAuthority` in `Protocols.swift` now accepts no slash after a special scheme (case-insensitive) and still requires one for any other scheme, so `mqtt:zoé@example.com` is untouched. Tests: `Parity0142Tests.swift`. Same fix as the Python reference thalovant-python-sdk #128.

## 2026-12-14: fixed in 0.13.5, credentials in odd URL spellings

`redactedCredentials` (`Protocols.swift`) and `strippingURLUserinfo` (`ControlPlane.swift`) went through `URLComponents` and returned a value it could not parse unchanged, so `user:pw@` stayed in a URL with a non-numeric port, a broken IPv6 literal or leading whitespace, and `strippingURLUserinfo` skipped scheme-less `//user:pw@host`. `ThalovantIdentity.asJSON()`, `description` and its mirror printed `default_master` as is. All now cut the raw authority up to its last `@` (`Parity0142Tests`). `NativeSignIn.sameTarget` ignored the port; it now compares the effective port.

## 2026-11-15: fixed in 0.13.3, reflection printed the raw hub and client records and the verifier

`BootstrapIdentityResult` (`ControlPlane.swift`), `ThalovantControlPlane` and `NativeSignIn.Begun` (`NativeSignIn.swift`) were printed field by field by default reflection. Redacted now; `ReflectionRedactionTests` pins it. Open: `result.hub`, `result.client` and `JSONObject` values are plain dictionaries and print what the API sent when printed on their own.

## Notes

- **Default key and cache folders follow `NSHomeDirectory()`.** [`Sources/ThalovantSDK/Noise.swift`](Sources/ThalovantSDK/Noise.swift) (`.thalovant`) and [`Sources/ThalovantSDK/Inventory.swift`](Sources/ThalovantSDK/Inventory.swift) (`.cache`) fall back to it when no folder is given. That is the user's home on Linux and unsandboxed macOS, and the app's container on iOS and sandboxed macOS, so two sandboxed apps never share a key by default. An app that must share one identity's key with another program passes the folder explicitly.

## Open

- None recorded.

## Chat apps not covered (2026-11-03)

- **What:** this SDK has no methods for the chat apps routes (`/v1/bridges`), which the Python, Node, Go and Rust SDKs and the MCP server cover. `contracts/sdk-parity.json` records `chat-apps` as not applicable.
- **Status:** a scope decision, not a defect: the API's impact records for chat apps list no obligation here. Revisit if an app built on this SDK needs to manage chat apps.

## Browser sign-in (2026-11-08, 0.12.0)

Evidence: the full `swift test` on Linux (Swift 6.3.2) and the full `swift test` in the CI's `swift:5.10` image (5.10.1). Both run `Tests/ThalovantSDKTests/BrowserLoginVectorTests.swift` (all 119 cases of `browser-login-vectors.json`, every recorded digest equal to the Python reference's at `39e31d8`) and `Tests/ThalovantSDKTests/BrowserLoginTests.swift` (the platform-neutral `BrowserLoginTests` and the macOS/Linux `BrowserLoginListenerTests`). The first round recorded a filtered 5.10 run (`--filter "BrowserLogin|DeviceLogin|NativeSignIn|VersionTests"`); this round runs the whole suite there. macOS and iOS were not built locally; hosted CI builds and tests macOS.

- **The denied and expired messages still say "device sign-in".** `browserLogin` throws the device login's own `ThalovantDeviceLoginError.denied` and `.expired` ([`BrowserLogin.swift` L788-L790](Sources/ThalovantSDK/BrowserLogin.swift#L788-L790)), as the porting brief requires: there are no new error types. Their fixed messages ([`DeviceLogin.swift` L25-L29](Sources/ThalovantSDK/DeviceLogin.swift#L25-L29)) read "The device sign-in request was denied" and "... Call loginWithBrowser() again". Changing them would change device login. A caller should branch on the case, not the text. See `SUGGESTIONS.md`.
- **`acceptDeviceToken` reads `tokenId` back after storing it (pre-existing device-login code, not changed).** [`DeviceLogin.swift` L384](Sources/ThalovantSDK/DeviceLogin.swift#L384) builds the result with `tokenId: self.tokenId`. A sign-in completing on another task between `keepSignIn` and that read could hand back the other sign-in's id. Browser sign-in no longer goes through it: `browserTokenResult` ([`BrowserLogin.swift` L852](Sources/ThalovantSDK/BrowserLogin.swift#L852)) reads the id from the same answer as the token. The device-login path is reported to the lead, not changed here.
- **Accepted connections become close-on-exec one call after `accept`.** Swift's Glibc module does not export `accept4`, so each accepted socket is made close-on-exec with `fcntl` right after `accept` ([`Loopback.swift` L501](Sources/ThalovantSDK/Loopback.swift#L501), [L726](Sources/ThalovantSDK/Loopback.swift#L726)). A child process spawned in that window could inherit one browser connection. On Linux the listening socket itself is created with `SOCK_CLOEXEC` ([L713](Sources/ThalovantSDK/Loopback.swift#L713)), so the port is never inherited. On Apple platforms every socket gets the same `fcntl` one call after it is created. Not verified on macOS here. Risk: low. The browser is opened once, right after the port is bound and before any tab connects.
- **Connections: at most 64 held, accepted 16 at a time** ([`Loopback.swift` L246-L248](Sources/ThalovantSDK/Loopback.swift#L246-L248)). The cap counts every connection held, the accepted tab waiting for its page included. Past 64, every waiting connection that has something to read is served first, so a callback that has arrived is never the one closed. Only then does the oldest connection that has not sent its head make room ([`makeRoom`, L523](Sources/ThalovantSDK/Loopback.swift#L523)), so idle sockets cannot keep the real tab out. A flood cannot starve the loop's callbacks, deadlines or closing either. The Python reference has no cap. Tested by `testAFloodOfIdleConnectionsDoesNotKeepTheTabOut`.
- **Drain before close** ([`drain`, `Loopback.swift` L622](Sources/ThalovantSDK/Loopback.swift#L622)). After every answer the write side is shut and what the browser still sends is dropped, for at most 2 s and 1 MiB, in the poll loop, so no other connection waits on it. Closing the listener closes those at once, but gives the accepted tab up to 1 s to read its page. Tested by `testAnEarlyAnswerIsNotLostToAReset` (a 600 KB head and a 600 KB unread body) and `testDrainingAConnectionIsBounded`.
- **The exchange goes out once, on a connection of its own** (`performOnce`, [`ControlPlane.swift` L602](Sources/ThalovantSDK/ControlPlane.swift#L602)). URLSession reuses a session's connections, and an HTTP stack that finds a reused connection dead can resend a request on a fresh one. Measured on the shared session, the exchange reused the configuration's connection on both Linux toolchains. On Swift 6.3.2 the dying POST was sent once and failed at once. On the CI's 5.10.1 it was sent once and then hung until the 60 s request timeout, so the tab waited a minute. The dedicated session makes the reuse impossible on every platform. `testTheExchangeIsSentOnceEvenWhenItsConnectionDies` pins one POST, on a new connection, against a real keep-alive server.
- **No request leaves the API's origin** ([`ControlPlane.swift` L513](Sources/ThalovantSDK/ControlPlane.swift#L513)). Every request is checked against the API's scheme, host and port. Paths are concatenated onto the API's address, so in Swift a path cannot move the host. The check is the contract's defence in depth, and the configuration already refuses a token endpoint with a colon.
- **A loopback listener that cannot start is an error, in `auto` too.** That is the porting brief's decision at `39e31d8` ("Decided and not changed"). A sandboxed macOS app without `com.apple.security.network.server` therefore gets an error from `interactiveLogin()`. README and FAQ say to add the entitlement or pass `method: .device`.
- **IP hosts are parsed by the SDK, not the platform** (`ipv4Value`, `ipv6Hextets` in `BrowserLogin.swift`). CI on `bf70147` failed on macOS only. macOS's `inet_pton(AF_INET)` accepts `01.2.3.4`, which glibc and the reference's `ipaddress` refuse, so `https://01.2.3.4/authorize` was usable on a Mac and not on Linux. Both address forms are now ports of Python's `ipaddress` rules (four octets with no leading zero; IPv6 hextets, `::` and an embedded IPv4). `testIPHostsAreReadAsTheReferenceReadsThem` pins 39 of the reference's own verdicts on every platform.
- **Authorization hosts follow the reference's verdicts.** Only a decimal last label counts as numeric (`https://auth.0x1/authorize` is usable, as in the reference's `_real_host`). An IPv6 zone must be non-empty, with no second `%`, as in Python's `ipaddress`. The configuration verdict decides which method `auto` picks, so it is the cross-SDK contract. The hex case is reported to the lead as a gap: a WHATWG browser reads `0x1` as a number.
- **A HEAD answer never has a body.** That includes the 400 for an oversized or unreadable head that begins with `HEAD ` ([`Loopback.swift`, `serve`](Sources/ThalovantSDK/Loopback.swift)). The reference sends a body on that path; the brief and RFC 9110 say none. Tested by `testAnOversizedHeadRequestGetsItsAnswerWithNoBody`.
- **The authorization URL is printed, state included.** The vectors' `prompt` member requires it; it is what the person opens. Errors, logs and the listener never carry the state.
- **No exclusive-address option.** The porting brief's `SO_EXCLUSIVEADDRUSE` is Windows-only, and this package does not support Windows. On Linux and macOS, another process cannot bind the same port unless both sockets set `SO_REUSEPORT`, and this one does not.
- **The scripted API is a URLProtocol, not a loopback HTTP server.** `BrowserApi` ([`BrowserLoginVectorTests.swift` L497](Tests/ThalovantSDKTests/BrowserLoginVectorTests.swift#L497)) checks every request through the SDK's real URLSession path, as this SDK runs every other vector file: method, path, the four exchange fields, the verifier's S256 against the URL's challenge (with a second, C SHA-256), and `Authorization`. The browser side is a real TCP client against the bound port ([`RawHTTP`, L655](Tests/ThalovantSDKTests/BrowserLoginVectorTests.swift#L655)). The single-send check uses a real server (`TinyHTTPServer`).
- **Secrets.** The exchange's answer is redacted before its message is built ([`redactedBody`, `BrowserLogin.swift` L866](Sources/ThalovantSDK/BrowserLogin.swift#L866)), so a message cut at 200 characters keeps no part of a secret. Every error is then rebuilt from scrubbed fields (`withoutSecrets`, [L981](Sources/ThalovantSDK/BrowserLogin.swift#L981)).
  - The scrub ([`redacting`, L908](Sources/ThalovantSDK/BrowserLogin.swift#L908)) finds every occurrence in the whole original text before replacing any, across an existing `[redacted]` too. It leaves alone only a match lying wholly inside an existing marker, which keeps it idempotent, and replaces whole a marker that a match runs into.
  - It is stricter than the reference's `_scrub` in three cases, none of which a vector reads. Two overlapping values leave nothing of either, where the reference's longest-first pass would leave the tail of the second. A secret that contains `[redacted]` is still taken out, where the reference splits at the marker first and leaves it whole. Back-to-back values become one marker, where the reference writes two.
  - Only RFC 6749's `error` codes are kept from a callback ([`loopbackOAuthErrors`, `Loopback.swift` L51](Sources/ThalovantSDK/Loopback.swift#L51)).
  - The listener logs nothing, and `LoopbackCallback`'s description hides the code.
- **A callback read after the wait's deadline does not count** ([`Loopback.swift` L570](Sources/ThalovantSDK/Loopback.swift#L570)). The same rule as the loop's own expiry (`waitIsOver`, [L417](Sources/ThalovantSDK/Loopback.swift#L417)), so a callback that arrives as the timeout passes cannot install a token after `expired`. The window is between `poll` returning and the callback being read. Only the shared rule is unit-tested; the race itself cannot be made deterministic without a fake clock.
- **Tests are gated by platform.** The listener and `browserLogin` tests compile on macOS and Linux only ([`BrowserLoginTests.swift` L398](Tests/ThalovantSDKTests/BrowserLoginTests.swift#L398)). The pure sections, the configuration rules and the chooser's device path compile everywhere, and a mobile-only test checks that `interactiveLogin` uses a device login there. No mobile test run exists in CI.
- **Swift-specific behaviour.** The printed notice is flushed (`fflush(stdout)`), so a piped CLI shows the URL at once. A timeout is clamped: negative or NaN is none, and infinity is a century. A `LoopbackListener` that was never started answers `wait` with no callback, where Python raises.

**Managed hub recovery.** The recovery path accepts only a matching request ID with the explicit interim flag. It never sends a second command.
