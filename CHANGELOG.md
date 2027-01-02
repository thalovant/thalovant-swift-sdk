# Changelog

## 0.14.2

- Automated patch release of the unreleased changes on `main` since v0.14.1.

## 0.14.2 — Unreleased

- **A `ws://` link to a hub on another machine is refused unless you allow it.** The access key is part of the WebSocket URL, so over `ws://` anyone on the path could read it. The connect now throws before a socket opens: "Refusing ws:// to <host>: the access key would travel unencrypted. Use wss://, or set allowCleartext: true if you trust this network."
  - Read first: an identity whose WSS endpoint is `ws://` to another machine worked before and no longer connects. Use a `wss://` endpoint, or pass `allowCleartext: true` to `ThalovantClient`, `ThalovantClient.fromIdentityFile`, `HubSession` or `HiveMindWSSTransport`.
  - `localhost`, 127.0.0.0/8 and `::1` need nothing. No name is resolved, so another name for this machine counts as remote. `wss://` is unchanged.
  - A `ws://` link to this machine takes no proxy from the system's settings: the proxy would read the key.
  - A redirect is no longer followed on a hub link: the next address could be a plain `http://` one.
  - The error is a `ThalovantConnectionError` of kind `.other` with the new `cleartextRefused` set. No public enum gains a case, so an exhaustive `switch` still compiles. `HubSession.run()` throws it at once instead of retrying, and `doctor()` gives it as the reason.
- **New: `ThalovantControlPlane.getProfile()`**, the signed-in account (`AccountProfile`: `id`, `email`, `displayName`, `role`, and the whole answer in `raw`).
- **New: `ThalovantControlPlane.listClients(hubId:limit:cursor:ownerId:includeSpec:)`**, the connections the account may see. It returns the API's `JSONObject` as it came, like `listHubs` and `getClient`.
- Tests: `CleartextRefusalTests`, `AccountTests`. They were written on a machine that may not build: their first run is the pull request's CI.

## 0.14.1

- **A connection that dies without a word now ends within about 30 seconds.** After a router restarted, or a hub lost its power, the client showed the link as up until the system gave the socket up, which can take many minutes. It now pings the hub when it has heard nothing for 20 seconds, and ends the link when nothing at all comes in the next 10. `HubSession.run()` then connects again, as after any drop. The Python SDK keeps the same times.
  - Read first: a quiet connection now carries a ping every 20 seconds, also on a phone. A message so large that the network needs more than 10 seconds to take it can hold the ping up, and end the link.
  - A handler of yours that blocks for long does not end the link. Until it returns, a hub that has gone silent is not noticed either.
  - Nothing to set, and no change to any call. Tests: `PingTests`.

## 0.14.0

- **`HubSession.run()` connects again as soon as the computer or phone wakes up or changes network.** The link is gone then, but nothing says so. This SDK sends no ping, so the session looked connected until the system gave the socket up, which can take many minutes. Measured on a laptop, a new link now came about 2 to 3 seconds after a new network, and about one second after a sleep. A question under way is not cut; the link is replaced after it. With no link, a wait between attempts ends at once and the waits start again at the first step.
  - Read first: `run()` looks every 2 seconds at the addresses the computer goes out from. Nothing is sent. Another address, a renewed temporary IPv6 one or a VPN that changes it included, replaces the link once. A sleep of less than 20 seconds on the same network is not noticed, nor is anything while the system keeps the app suspended.
  - New: `LinkSupervisor.moved()`, for a program that keeps its own link with it.
  - `reply` already went out beside a question; a test now holds that during a move too. One caught by the change of link fails, and no longer dials again on the old client.
- **`HubSession.run()` watches a link another call made.** When an `ask` or `connect()` brought the link up while `run()` waited between two attempts, `run()` noticed a drop of it only once that wait was over, up to two minutes later. It now sees the link at once, and stops counting the refusals from before it. A link made on the new network is kept: only a move after its dial replaces it. A link a question brought up again by itself is kept as well, once the question is over.
- **A message that cannot be encoded no longer ends the link.** A number that is not finite made the send fail as if the socket had broken, and cut a question under way. Now only that send fails, through a session's `emit` too.
- **After a move, `warm()` and `probe()` start their waits again as well.**
- Same rules as thalovant-python-sdk (`docs/follow-the-computer-porting.md`). Tests: `MovesTests`.

## 0.13.10

Review findings on earlier pull requests that were still true.

- **A question's `timeout` bounds the first connect of a `HubSession` too.** Waiting for the call before it already counted; a dial that hung did not, so the question could outlast its timeout by as long as the dial took. It now throws `ThalovantTimeoutError` in time and is not sent. A `connect` closure of your own that ignores task cancellation can still hold it. Closing a dead link before the question counts too; a slow close goes on in the background.
- **One recovery window of 6 seconds per question.** The session and its client each opened one, so a question whose link dropped twice could wait 12 seconds. When a window ends in vain, the next question fails at once, unless a link came up since it opened.
- **A question that is still in line behind another message is never written late.** Out of time, past its recovery window or cancelled, it leaves the line, and the session keeps its link; so does one given up before it got in line. When only the window ended, the error is now a `ThalovantConnectionError`; at the timeout it stays a `ThalovantTimeoutError`.
- **An identity's port** is the first of `default_port`, `defaultPort`, `port` and `hub_http_port` that is not blank. An empty or null one hid the others, and `hub_http_port` came before `port`. **A port that is no number is now refused** with `ThalovantIdentityError`; it was replaced by 5679 without a word.
- **Redaction cuts `user:password@` and nothing else**, by the same rules as the Python SDK. Control characters before a URL no longer hide a login, tabs and line breaks stay, and `mqtt:///topic@name` keeps its path. In `https://user:pw@host\path@x` everything up to the last `@` now goes. A printed `SelectedHubEndpoint` shows no login.
- **A printed create result leaves `client` out**, as in the Python SDK. `asJSON()` still has it, without its secrets.
- **A backslash in a password no longer hides it from the redaction.** `mqtt://user:p\w@host` kept `user:p\w@` in `asJSON()` and in printed identities. After `//` a backslash is now read as part of the login, as in the Python SDK.
- **The MQTT `endpoint` of an identity printed without secrets** loses its `user:password@`, in `asJSON()`, `description` and the mirror, as `default_master` already did.

Tests: `QuestionTimeoutTests`, `QuestionDeadlineTests`, `Parity0142Tests`. The test of an unreachable API no longer opens a socket.

## 0.13.9

- **A send no longer returns as sent on a link the hub refused.** `emit`, `reply`, `sendUtterance`, `sendAction`, `sendCode`, `propagate`, `escalate` and `broadcast` on `ThalovantClient`, the sends of `ThalovantConversation`, `HubSession.emit` and `reply`, and `HiveMindWSSTransport.send` and `emitBus` returned as soon as their frame was written. After an XX handshake that is too early: this client's key travels in the last handshake message, a hub that accepts it says nothing, and a hub that pinned another key closes the link. The close arrived after the call had returned, and the message was lost without a word. Ports thalovant-python-sdk #134.
  - These calls now throw what the hub said: `ThalovantConnectionError` of kind `.refused`, with `clientKeyRejected`, `keyFolder` and `otherKeyFolder` when the hub refused this client's key, and of kind `.other` when the link closed some other way before the hub had confirmed the session. The message is never written a second time.
  - Returning now means the message was written **and** the hub holds the session. It still does not mean the hub acted on it, and a refusal later than 750 ms after the handshake is not seen. A send cut short by the caller's own `close()` returns at once, without the hub's confirmation, when no refusal had arrived; one whose task is cancelled throws `CancellationError`, and its message may still go out (when the write itself had failed, that error is thrown).
  - **Cost.** On a link just opened with XX (first contact, or a key the hub has not pinned) the first of these calls returns about 750 ms after the handshake, unless the hub sends something first. The message itself goes out at once. A link opened with KK, one older than that, and one the hub has already sent something on add no wait.
  - A write that lost the race against the hub's close failed with a plain "send failed" or "requires a completed Noise handshake"; it is now the refusal.
- **`healthcheck` and `doctor` wait for the hub's side.** Right after an XX handshake they called a link healthy that the hub was about to close. `healthcheck` now waits as a send does and throws the refusal; a link that drops any other way is a snapshot that is not `ok`. `doctor` fails its `connect` check with the refusal as the detail. `ThalovantHealth.confirmed` and `HiveMindWSSTransport.confirmed` say whether the hub is known to hold the session; `connected` and `handshakeComplete` only speak for this side.
- **`intents` and the other inventory calls say the refusal** on a link the hub refuses, where they waited out their deadline and threw a timeout.
- Not changed: `connect`, `connectWithInfo`, `ask`, `query`, `waitForEvent`, `listen` and `HubSession.run` keep their timing.
- Tests: `SentMeansAcceptedTests` and `LinkVerdictTests`. The parity record acknowledges reference `afabee10879a` beside the current `3d1da709c8ed`.

## 0.13.8

- `ask` normally waits 12 seconds. Only a matching recovery notice before any answer grants up to 45 additional seconds once. An explicit `timeout` or cancellation still limits the call. The client never repeats the command.

## 0.13.7

- Automated patch release of the unreleased changes on `main` since v0.13.6.

## 0.13.7 — Unreleased

- **A question waits for a connection that dropped.** When the link was up and went down, `ThalovantClient.ask` waits for it to come back (at most 6 seconds, never past the caller's own timeout) and then sends the question, instead of failing it at once. The same when the link dies before the first byte of the question is written. A question of which any part may have reached the hub is never sent again, so a command cannot run twice. A hub that was never reached, a refused key and a changed hub key still fail at once. Same rule as the Python SDK (thalovant-python-sdk #130) and the Thalovant Mini. Tests: `Tests/ThalovantSDKTests/QuestionOverADroppedLinkTests.swift`.

## 0.13.6

- **Redaction of `https:user:pw@host`.** A special scheme (`http`, `https`, `ws`, `wss`, `ftp`, `file`) needs no slash for a URL reader, so the password stayed in redacted output and in the identity's printed form. It is now removed, in any letter case; other schemes still need a slash. Follows thalovant-python-sdk #128.
- **Redaction finds `@` by Unicode scalar.** `@` followed by a combining mark or a variation selector (`https://user:pw@\u{FE0F}host`) is one Swift `Character`, so the userinfo was not cut and the password stayed. Found by CodeRabbit on #62; the leak predates it.

## 0.13.5

Ports thalovant-python-sdk 0.14.2 (reference digest `1c4d9d53a07d`, `docs/0.14.2-porting.md`).

- `ThalovantApiError.detail` falls back to the problem's `message` when it has no `detail`.
- `ThalovantApiError.fields`: the field names of a validation error, in order. An empty top-level list wins over nested ones.
- Native sign-in compares the port too (80 for http, 443 for https when none is written), so a callback on another port of the same host is not this attempt's.
- `ThalovantIdentity.asJSON()`, its `description` and its mirror redact `default_master`. Every URL string loses its `user:password@` by its raw authority, so a value `URLComponents` cannot parse, a scheme-less `//user:pw@host`, leading whitespace, one slash or backslashes after the scheme are cut too; the host and the rest stay as written, and a trailing `/` is no longer dropped.
- Not applicable here: intercom error bodies (no intercom client). Already so: an unreachable API is a `.unreachable` `ThalovantApiError` that keeps no underlying error.
- Evidence: `Parity0142Tests`, and `ApiErrorVectorTests` over the re-vendored `api-error-vectors.json` (23 cases), which now records `fields`.

## 0.13.4

An ask the hub finishes without speaking, which is how "stop" ends, is told apart from a hub that never answered. Ported from the Python reference (thalovant-python-sdk #119).

- `ThalovantTimeoutError` gains `kind`: `.noReply` when the hub said the turn was over (`ovos.utterance.handled` for `ask`, `hive.query.complete` for `query`) with no speech and no failure, `.other` otherwise. Swift's SDK errors are value types, so this is a kind rather than a subtype: it is still a `ThalovantTimeoutError` with the same message, and existing handlers keep working.
- `HubSession` keeps its link on `.noReply`, as on a refusal. Before, every such ask closed the hub connection, and the next call built another; whatever the hub sent in between was lost.
- A hub that never says it finished is never `.noReply`. With no speech and no failure event, the deadline is still a plain timeout (`.other`).
- `ask` records what a handled turn says about the conversation before it throws, so the next ask over the kept link carries it. It was already recorded, but the waiting ask could be woken first.
- New shared cases, `Tests/ThalovantSDKTests/Fixtures/no-reply-vectors.json`, run by `NoReplyVectorTests`.

## 0.13.3

- Automated patch release of the unreleased changes on `main` since v0.13.2.

## 0.13.3

Security hardening: printing a create result, a control plane or a begun browser sign-in no longer prints secrets. Found by installing 0.13.2 from its git tag: `"\(result)"`, `String(reflecting: result)` and `dump(result)` of a `BootstrapIdentityResult` printed the raw `hub` and `client` records (`initial_identify`, the echoed spec `apiKey` and `password`), `dump(api)` printed the control plane's bearer token, and `print(begun)` of `NativeSignIn.Begun` printed the PKCE `verifier`. Upgrading from 0.13.2 is advised; 0.13.2 stays published.

- `BootstrapIdentityResult`, `ThalovantControlPlane` and `NativeSignIn.Begun` conform to `CustomStringConvertible`, `CustomDebugStringConvertible` and `CustomReflectable` and show `<redacted>` for secrets (the hub and client records go through `redactingSecretFields`). Stored values and `asJSON(includeSecrets: true)` are unchanged.
- `asJSON()` strips `user:pass@` from `selectedEndpoint` and from URL values inside the hub and client records; only `includeSecrets: true` keeps them.
- Doc comments name `jellyfin` and `music_assistant` as the connector ids.
- Evidence: `Tests/ThalovantSDKTests/ReflectionRedactionTests.swift`.

## 0.13.2

- Automated patch release of the unreleased changes on `main` since v0.13.1.

## 0.13.1

- A `connectors_invalid` refusal whose detail names `connection_type` keeps its `.connectorsInvalid` kind: the legacy text check that makes `.unsupportedConnectionType` no longer re-types it. Acknowledges the Python reference digest `45c675d31752`. The same holds for a `skill_config_private_hub_only` refusal, which keeps `.privateHubOnly`.

## 0.13.0

Home bridges and the refusals that came with them, ported from the Python reference's `connector-connections` capability (0.13.0). It depends on thalovant-api #521, which is not deployed yet; everything here is additive and safe against the current API (unknown fields are ignored, and an answer without them behaves as before).

- **`connectorConnectionType`** (`"connector"`) joins `homeAssistantConnectionType`: a home bridge, whose connector ids ride in `spec["connectors"]` (each once; the API validates them).
- **Platform-issued credentials.** The identity of a create is the one in the answer's `initial_identify`. An answer with none that is not a replay keeps the old fallback (the locally generated pair).
- **Replays fail.** An answer to a repeated `Idempotency-Key` (header `Idempotent-Replayed: true`, or a `replay` object with `code: "idempotent_replay"`) carries no credentials, so `createClientIdentity` throws the new `ThalovantCredentialsNotReplayedError` with the resource (`client`, secrets removed; `clientId`) and never returns an identity it made up. `BootstrapIdentityResult.replayed` is always false on a result you hold.
- **`serves`.** `BootstrapIdentityResult.serves` (`devices`, `count`, `warning`) and `servesWarning` expose what a new link will serve.
- **Typed refusals**, by status and code (at the top of the problem or inside an object `detail`), all still `ThalovantApiError` with every field kept. New `kind` cases: `.connectorsInvalid`, `.ownerOnlyBesideLink(linkClientId:)`, `.hubScaleOutBreaksLinks`, `.idempotencyKeySpent`, `.privateHubOnly`; 422 `connection_type_unavailable`, `connection_type_unknown` and `connection_type_ambiguous` are `.unsupportedConnectionType`, so existing handlers keep working. Accessors `reason`, `known`, `linkClientId`, `links` and `settings` read the members; `ConnectionProblemCode` exports the codes. A code the SDK does not list stays `.other`. `kind` already documents that new cases may be added, so a `switch` over it needs a `default`.

## 0.12.0

Browser sign-in, ported from the Python reference's final 0.11.0 producer (`browser-login`, thalovant-python-sdk #113 at `39e31d8`). A device code can be passed on: somebody reads it off one screen and types it in anywhere. With a loopback redirect, the browser that approves hands the code to its own computer's `127.0.0.1`, so a link or code sent to someone on another computer delivers nothing to the sender. A forwarded callback port (`ssh -L`) or another user of the same computer can still complete a sign-in. So on a machine with a browser the SDK now signs in through that browser, and device login stays the fallback for machines with none. Everything is additive: device login (`loginWithBrowser`, `beginDeviceLogin`, `pollDeviceLogin`, `describeDeviceLogin`, `revokeApiToken`) keeps its shapes, defaults, messages and behaviour.

- **`browserLogin(options:)`** signs in with the OAuth authorization code grant and PKCE (S256 only, RFC 7636) on a loopback redirect (RFC 8252 section 7.3), and returns a `DeviceLoginResult`. It reads `GET /v1/auth/native/config` and binds `127.0.0.1` on port 0 before building the URL. It then opens `{authorization_endpoint}?response_type=code&client_id=…&redirect_uri=http://127.0.0.1:<port>/callback&code_challenge=…&code_challenge_method=S256&state=…&scope=…&device_name=…`, in that order, RFC 3986 percent-encoded.
  - `scope` is left out when no non-empty scope is asked for.
  - `device_name` is cut to 120 code points. A nil name is `thalovant-swift-sdk on <hostname>`; an empty one is left out, so the hostname stays off the consent page.
  - The URL is always shown. Without a `prompt` it is printed, the URL on the next line: `Opening your browser to sign in to Thalovant. If it does not open, visit:` when the browser is opened, or `To sign in to Thalovant, visit:` with `openBrowser: false`. A `prompt` receives it **instead of** the print.
  - `BrowserLoginOptions` takes `scopes`, `deviceName`, `openBrowser`, `timeout` (300 s), `prompt`, and an `opener` in place of `open`/`xdg-open`. The browser is opened off the waiting task.
- **The listener** is POSIX sockets and `poll(2)` on a thread of its own, with no new dependency.
  - It serves only `GET /callback`: anything else is a 404, and a `HEAD`'s 404 has headers and no body. A head that cannot be read, or is over 16 KiB, is a 400.
  - A missing, repeated or wrong `state` (compared in constant time) is a 400, and the wait goes on.
  - The first callback with the right state is accepted, and the port stops listening.
  - Its tab waits as long as the sign-in takes, with no deadline of its own, and is answered once the sign-in has ended: `Signed in to Thalovant. You can close this tab.` or `Sign-in was not completed.`. Closing the listener answers it at once.
  - Every answer sends `no-store`, `no-referrer`, `default-src 'none'` and `nosniff`, and the page loads nothing.
  - After every answer the listener shuts its write side and drains what the browser still sends (at most 2 s and 1 MiB) before closing. Closing with bytes unread would reset the connection, and macOS would lose the answer.
  - A connection that sends nothing never holds the sign-in. Connections are accepted in bounded batches, and past 64 the oldest idle one makes room.
  - The listener writes nothing to a log.
- **The exchange** sends exactly `code`, `code_verifier`, `client_id` and `redirect_uri` to the configuration's `token_endpoint`, once, on a connection of its own, so no HTTP stack can resend it on a fresh one. It keeps the token as a device login does (`accessToken` and `tokenId`, through `keepSignIn`), so `revokeApiToken()` revokes it the same way. The returned `tokenId` is read from the same answer as the token. `ai_disclosure` stays in `raw`.
- **No request leaves the API's origin.** Every request the control plane builds is checked against the API's scheme, host and port, and refused with an error with no status otherwise.
- **Errors reuse the device-login types.**
  - Denied is `ThalovantDeviceLoginError.denied` and a timeout is `ThalovantDeviceLoginError.expired`.
  - A refused exchange is a `ThalovantApiError` with the answer's own HTTP status and its api-errors fields: the API answers every way an exchange fails with 400, detail `invalid_grant`, and another status (a 422, a 503) is kept as sent. A transport failure, or a 2xx that is not a token, is a `ThalovantApiError` with no status.
  - Another `error` from the consent page is a `ThalovantApiError` whose `errorCode` is kept only when it is one of RFC 6749's codes.
  - A 404 on the configuration means an API without browser sign-in.
  - A configuration that cannot be used safely is an error with no status:
    - a dashboard that is not https (or loopback http), or that carries credentials, a query or a fragment;
    - a dashboard on port 0 or above 65535;
    - a dashboard host that is not an IPv6 address in brackets, an IPv4 address or an ASCII DNS name (`xn--` for international names). Addresses are read exactly as the reference's `ipaddress` reads them, on every platform, never by the platform's `inet_pton` (macOS's accepts `01.2.3.4`);
    - a token endpoint that is not a path on the API (no colon, no broken `%`-escape);
    - a bad `sdk_client_id`, or no S256.
  - A cleartext API URL (neither https nor http on `localhost`, `127.0.0.1` or `::1`) is refused before anything is asked or opened, and a listener that cannot start is an error, in `interactiveLogin` too.
  - Cancelling the task closes the port.
  - The code, the verifier, the state and the token never reach an error. An API that echoes them back, as a 422 does, has them replaced by `[redacted]` before the message is built, in one pass that leaves no part of an overlapping value, in the message, body and problem. The error is always a new one.
- **`interactiveLogin(options:)`** chooses the method.
  - `LoginMethod.auto` (the default) uses the browser when this build has the listener (`BrowserLogin.isAvailable`: macOS and Linux), `BrowserLogin.canOpenBrowser()` allows it, and the configuration is usable. The `canOpenBrowser` rule: never with `CI`, `SSH_CONNECTION` or `SSH_TTY` set; macOS and Windows yes; elsewhere only with `DISPLAY` or `WAYLAND_DISPLAY`, an empty variable counting as unset.
  - Otherwise it uses a device login, with `deviceName` as its `client_name` (an empty name sends none), and opens the verification page with the caller's `opener` off the polling task.
  - `.browser` and `.device` force one. Once the browser has opened, its outcome stands.
  - `timeout` defaults to each method's own: 300 s for the browser, 900 s for a device login.
- **Platforms.** The listener runs on macOS and Linux. On iOS, tvOS, watchOS and visionOS, `browserLogin` is marked unavailable and `interactiveLogin` uses a device login (`.browser` throws). An app signs in with `NativeSignIn` and `ASWebAuthenticationSession`, as `thalovant-ios` does. A sandboxed macOS app needs `com.apple.security.network.server` to listen. The desktop-only tests are compiled for macOS and Linux only.
- `BrowserLogin` holds the pieces, so each can be checked on its own: `authorizationURL`, `loopbackRedirectURI(port:)` (1024-65535), `newVerifier()` (86 characters), `newState()` (192 bits), `challenge(for:)`, `canOpenBrowser(environment:platform:)`, `platformName`, `defaultDeviceName()`, `isAvailable`, `sdkClientId` (`thalovant-sdk`), `defaultTimeout`, `maxDeviceNameLength` and `callbackPath`. `NativeSignInConfig(payload:)` reads the configuration.
- **Vectors.** The suite runs `browser-login-vectors.json` (119 cases, byte-identical to the reference's).
  - The pure sections run against the functions that decide them, and the callback cases also run through a real listener.
  - `sign_ins` and `chooser` run for real, with a scripted API checking every request through URLSession and a raw TCP client playing the browser.
  - The results are recorded in `contracts/conformance-results.json`, and every case digest matches the reference's.
  - `contracts/sdk-parity.json` accepts the current reference digest `57c7e71f6456` and the final candidate `6dfb3bb31ac7`.

## 0.11.0

- **`intents()` lists in one of the hub's own languages when the language asked has no sentences there.** A hub loads its `lang` and `secondary_langs` (en-US and fr-FR on most public hubs) and lists nothing under any other tag. On 2026-10-11 a phone set to Spanish, Japanese, or German saw an empty "What you can say" on every public hub, even though the hub answered those people in its own language. With `nearest` on (the default), when the language and its usual form both have no enabled `template` row, `ovos.intent.list` is now asked once per inventory with no `lang` (with `include_definitions` only when describing). That listing names every language the hub loaded. The inventory lists in the nearest of them and `listedIn` says which one: the same language in another region first (`en-CA` takes `en-GB`), then the hub's own language (from `context.session.lang` on the reply), then the language with the most sentences, the first listed on a tie. Two asked languages that land on the same listing share one key. A timeout, a refusal, or `ok: false` on that query leaves the result as it was; cancellation still propagates. `nearestHubLanguage(_:listed:hubLang:)` is public, and `HubIntentInventory.fromJSON` now reads `listed_in` back.
- **Fallback skills come from `ovos.skills.list`.** `ovos.skills.fallback.list` was added in ovos-core #951 and reverted in #988 the same day, so no hub ever answered it. Every inventory waited 1.5 s on it and then reported fallbacks as unknown, and skills with no intents, such as Daily Desk's memory skill, never appeared. `listFallbacks` and the inventory now read the skills whose `capabilities` include `fallback` in the hub's own session (`session_id` absent, empty, or `default`), in skill id order, once each, still within 1.5 s. Unknown (`nil`, `fallbacksKnown == false`) and known-empty (`[]`) stay apart. The old query is no longer sent; `ThalovantEvents.fallbackList` and `fallbackListResponse` stay exported, and `ThalovantEvents.skillsList` / `skillsListResponse` are new. Connections need `ovos.skills.list` on their allow-list, which the control plane grants.
- **`HubFallback.priority` is now `Int?` and always `nil`.** No runtime serves an order, and this SDK will not make one up. `HubFallback(skillId:)` and `HubFallback(skillId:priority:)` still compile; code that read `priority` as an `Int` needs to unwrap it. `asJSON()` leaves the key out when there is none, and an older cached payload's whole-number priority is still read.
- The parity reference moves to `5b973a65ab58` (see `contracts/sdk-parity.json`; see thalovant/thalovant-python-sdk#105).

## 0.10.6

- Automated patch release of the unreleased changes on `main` since v0.10.5.

## Unreleased

- Listing rules are bounded by work, not time, so a slow machine writes the same sentences as a fast one. `asSentence` and `asks` gave each call a 100 ms wall-clock deadline and left a line bare when it ran out: a loaded macOS runner wrote "Como esta el tiempo" with no full stop, and a slow phone could have done the same. Now a text longer than `ListingRules.maxRuleText` (1,000 UTF-16 units) is cut before any rule runs, and one call's rules share `ListingRules.defaultStepLimit` (10,000) NSRegularExpression progress reports. ICU reports progress once per start position and once per 10,000 backtracking steps, never on a clock. An ordinary phrase uses about one report per character per rule. A pathological rule still throws `ListingRuleError.regexBudgetExceeded` and `asSentence` leaves that line bare, the same way on every machine.

## 0.10.5

- Automated patch release of the unreleased changes on `main` since v0.10.4.

## Unreleased

- **`intents()` asks the language's usual form when the first listing has no sentences, not only when it is empty.** `nearest` retried `en-CA` as `en-us` only on an empty listing, and a listing of keyword intents alone is not empty but has nothing a person can say: the Pop Culture hub lists five Source Scout keyword intents under `en-CA` (that skill registers keyword vocabulary in 63 regional tags) and 141 intents with sentences under `en-US`, so a phone in Toronto was shown five names. Now the usual form is asked whenever the first listing has no enabled `template` row, and its listing is taken when it has one, or when the first was empty. A listing with a template row is still asked once, keyword names are never traded for other names, and a retry that times out (`ThalovantTimeoutError`) or is refused (`ThalovantRuntimeError`, `ThalovantPolicyDeniedError`, `ThalovantUnansweredError`) keeps the names the first listing gave; it fails as before only after an empty first listing. A `CancellationError` always propagates. Ports the Python reference's change (thalovant-python-sdk #103).

## 0.10.4

Fixes the SDK failing to compile for iOS. `Noise.swift` and `Inventory.swift` called `FileManager.homeDirectoryForCurrentUser` for their fallback folders, which the iOS SDK marks unavailable, so every iOS build of a project depending on the package failed. Both fallbacks now use `NSHomeDirectory()`, which is the user's home folder on Linux and on an unsandboxed macOS app, and the app's container on iOS and in a sandboxed macOS app. The default folders are unchanged wherever the old call worked: a sandboxed macOS app got its container from `homeDirectoryForCurrentUser` too.

## 0.10.3

- Automated patch release of the unreleased changes on `main` since v0.10.2.

## 0.10.2

Acknowledges the Python reference's 0.9.2 contract: a skill may now positively assert that it genuinely answered from the shared fallback priority band (90-101), where a real fallback skill and the fleet's own generic "nothing matched" catch-all sit side by side and are otherwise indistinguishable by pipeline id alone -- the gap that let a satellite listening without a wake word read thalovant-skill-home's real answer as room noise. `ThalovantEvents.thalovantClaimedMetaKey` (`"thalovant_claimed"`) is the `data.meta` key a skill's own `speak` event may set to the literal `true`; `ThalovantReply.claimed` checks it across the reply's events, still after the existing `ok`/`handled`/no-failure gate, so it can only turn a would-be `false` into `true` and can never rescue a failed or unhandled reply. Only a literal `true` counts -- `false`, a string, a number, or the key missing are all inert. Additive: a reply or skill that never sets the key is judged exactly as before, and the fleet's real generic catch-all skill still comes back `claimed: false`. `reply-claim-vectors.json` re-vendored, now with eight new cases.

**Revision.** The assertion check originally scanned every collected event for `data.meta.thalovant_claimed`, not only the skill's own `speak` event -- a correlated event a reply happens to carry (e.g. `ovos.utterance.handled`) with the same meta shape would have wrongly asserted a claim too. The scan is now restricted to `ThalovantEvents.speak`/`ThalovantEvents.ovosUtteranceSpeak` -- the same two names `mediaEvents` already narrows to for `speak`-type events, never the wider set that also admits an audio-clip-only event. Reference digest moved to `841f3bbeec23`; `reply-claim-vectors.json` re-vendored again for the `names` array and the new `assertion-on-a-non-speak-event-is-ignored` case.

## 0.10.1

Acknowledges the Python reference's 0.9.1 contract (`d33dc2be8b00`): the four changed vector files re-vendored, 21 new cases recorded, and `link-carriers` declared not-applicable -- this SDK speaks only the WebSocket. Nothing existing changes shape: every addition is a new member, a new overload, or a flag beside a case that stays as it was.

- **Device sign-in as a registered app.** `beginDeviceLogin(scopes:clientName:clientId:)` and `DeviceLoginOptions(clientId:)` send `client_id` when given -- both new overloads beside the old signatures, so a reference to either old name still compiles; `homeAssistantClientId` (`thalovant-home-assistant`) is Home Assistant's. An id the API does not know is a 400 `unknown_client` with the api-errors fields. `describeDeviceLogin(userCode:)` reads a pending code as its approver sees it, as the new `DeviceLoginRequest`; `clientVerified` is true only when the API says so and names the app.
- **A hub that has spoken has accepted the key.** A close with 1000, 1005 or 1008 inside the 750 ms window is a refusal only while the hub has sent nothing that decrypts under the new session's keys. Any frame counts -- JSON, WIRE-1 binary, one chunk of a larger message, the hub's encrypted HELLO -- and a close after one is a drop.
- **The hub refusing this client's own key.** A refusal as an XX handshake ends, with nothing from the hub in between, means the hub pinned another key for this connection. It is still a `ThalovantConnectionError` of kind `.refused` -- adding a case to `Kind` would break an exhaustive `switch` -- with the new `clientKeyRejected` set, `keyFolder` naming this client's key folder (a `ThalovantFileNoiseStore`'s `directoryURL`) and `otherKeyFolder` the default folder when the store is elsewhere, and a message that says to re-pair, or share the key folder. After KK the same close is a plain refusal, and a KK handshake that completed is no longer followed by XX when the hub closes right after it. `HubSession.run()` stops on it at once: `LinkSupervisor.after(_:at:clientKeyRejected:)` gives up at once, and `giveUpReason` (a new `LinkGiveUpReason`) says `.clientKeyRejected` beside `LinkDecision.giveUp(.refused)`, since `LinkOutcome` and `LinkDecision` are public enums too.
- **A compressed part of a WIRE-1 frame that is truncated, or would inflate past 32 MiB, refuses the frame**, as does a part that is not a JSON object. It used to fall back to the raw bytes and read as empty metadata, handing a clip on stripped of its language and filename.
- **`speakable` is one pass.** Patterns come from hubs, and taking the innermost pair out and starting again cost a full scan per level of nesting; a pattern nested sixteen thousand deep now resolves at once, to the same sentence.
- `ThalovantFileNoiseStore` exposes `directoryURL` and `defaultDirectory`.

## 0.10.0

Home Assistant can link to a hub: sign in on a device, create a connection of its own kind, wait for the hub to admit it, answer the hub's requests, and keep the link up. Four new parity capabilities -- `device-login`, `connection-kinds`, `connection-admission` and `home-link`, the last with its own `link-keeping-vectors.json` -- run against the Python reference's shared vectors over the SDK's real paths, with every result recorded in `contracts/conformance-results.json`. Everything is additive: existing call sites compile unchanged, and every error they catch today is still the type they catch.

- **Device sign-in one step at a time.** `beginDeviceLogin(scopes:clientName:)` returns the grant to show; `pollDeviceLogin(_:)` asks once and, on approval, stores `accessToken` and the new `tokenId`; `revokeApiToken(tokenId:)` revokes a token -- by default the one signed in with, which may always revoke itself -- and forgets it. Revoking the token in use is idempotent: a 401 (it was revoked or expired already) counts as revoked, and revoking again sends nothing. A pending poll throws `ThalovantApiError` of kind `.deviceLoginPending(interval:)`, the interval five seconds longer for every `slow_down` and staying longer for that code; `.deviceLoginExpired` and `.deviceLoginDenied` end it. An empty scope list is left out of the request, as none is: the API answers `[]` with a 422. `homeAssistantScopes` is what a link asks for. `loginWithBrowser` now runs on these steps, keeps `tokenId` too, and still throws `ThalovantDeviceLoginError` as before. Every sign-in -- `login` and `completeNativeSignIn` included -- sets `tokenId` from its own answer, so a revoke never names a token that is no longer the one in use. The token and its id are kept as one value under a lock: a sign-in stores both in one write, and a revoke finishing on another thread forgets them only if they are still the ones it revoked, so it can never leave a new sign-in's token without its id, or clear it. `DeviceAuthorizationGrant` has a public initialiser, to poll a sign-in begun elsewhere.
- **`ThalovantApiError.kind`** says what sort of refusal an error is: `.auth` (401, 423, a 403 `Insufficient scopes`), `.plan` (402, a 403 `plan_limit`), `.alreadyLinked(clientId:)` (409 `home_assistant_already_linked`), `.unsupportedConnectionType`, the three device-login kinds, `.unreachable` (the API never answered), or `.other`. Every refusal is still a `ThalovantApiError`, so existing `catch` sites match all of them, with the status, code, detail and problem on each. `retryAfterSeconds` is the wait a 429 asked for: `retry_after_seconds` in the body, else the `Retry-After` or `RateLimit-Reset` header.
- **Connections of a named kind.** `CreateClientIdentityOptions(connectionType:)` sends `spec.connection_type`. The answer has to repeat it: one that does not is deleted and throws `.unsupportedConnectionType`, as does a 422 whose `detail`, `code`, or a validation error's `loc` or `msg` names the field -- never the `input` a validation error echoes back, which always carries it. The result has `clientId`, `connectionType` and `operation`. `getClient(_:)` and `deleteClient(_:etag:)` are new: delete reads the etag first when none is given, retries once on 412, and counts 404 as deleted.
- **Admission.** `waitForAdmission(_:timeout:pollInterval:)` follows the create's operation (180 s by default): `ready` returns, as do no operation and a 404; a 5xx is ridden out, and a 429 for the wait it names, never past the deadline, which bounds every read as well. `failed` and `timed_out` throw `ThalovantAdmissionFailedError(errorCode:)`, and so does any other refusal of the wait itself, keeping the API's answer as `apiError`. A 401 or 403 comes through as the `.auth` `ThalovantApiError` it is, and an API out of reach as `.unreachable`. The deadline throws `ThalovantAdmissionTimeoutError` ("...; it may still admit it later."), which is both a connection error and a timeout -- the new `ThalovantConnectionFailure` and `ThalovantTimeoutFailure` protocols, which `ThalovantConnectionError` and `ThalovantTimeoutError` also conform to, let a caller match it either way. An operation link on another origin -- scheme, host and port, the default port spelled out -- is never fetched.
- **Replies.** `ThalovantClient.reply(to:type:data:context:)` answers a message back along the route it came, built by `replyContext(_:)` (OVOS-MSG-1 §5.2); a request that named no source gets a reply with no destination.
- **The home link.** `HomeRequest`, `HomeAnswer`, `HomeResponseType`, `HomeErrorCode`, `HomeLink`, `plainSpeech`, `homeResponse(to:answer:)`, `answerHomeRequest(_:timeout:hubTimeout:handler:)` and `answerHomeRequests(timeout:handler:)` on both `ThalovantClient` and `HubSession`. Every request gets at most one answer, never after the hub's ten seconds counted from its arrival: the handler has nine or what is left, whichever is less, and a handler that throws, is too slow or answers outside the contract is answered `failed_to_handle`, `timeout` or `unknown` with empty speech -- at the deadline even if it ignores cancellation. The reply gets what the handler left; one that cannot go out in time is withdrawn, and `answerHomeRequest` returns nil. A withdrawn reply is never sent and leaves the link as it was -- `HubSession` no longer drops a link it had just opened for a reply that was then withdrawn; only a frame already being written is finished. Speech goes out as plain text by rules every SDK shares: real markup removed, numeric references, the five XML entities and `&nbsp;` decoded and nothing else, Unicode White_Space collapsed and trimmed -- and only White_Space: U+001C..U+001F stay, at the ends too.
- **`stripSsml` removes only real markup** -- a tag (`<` or `</` before an ASCII letter, up to the next `>` outside a quoted value), a comment, a processing instruction -- so "5 < 6 and 7 > 3" is no longer cut to "5 3" in `displayText` either. It is one linear pass: the text comes off the network, and a regular expression for the same rule backtracked (an unclosed tag and a few thousand spaces took minutes).
- **`HubSession` keeps a link.** `connect()` makes one attempt; `run()` stays connected until `close()`, as the new public `LinkSupervisor` decides: a 10-to-120-second ladder, a drop dialled again at once, refusals retried as "not admitted yet" for `refusalGraceSeconds` (600) before it throws, and a changed hub key stopping it at once. `stateChanges()` streams the link going up and down, `connected` says where it is, `debugLog` receives every attempt, and `HubSession(identity:)` builds its clients from an identity. `HubSessionPolicy` gains `refusalGraceSeconds` and `settleSeconds`, both defaulted.
- **The WSS transport tells a refusal from a drop, and a changed hub key from a wrong password.** `ThalovantConnectionError` gains a `kind`: `.refused` for a close without a status, with 1000 or with 1008 during the handshake or within 750 ms after it (a code URLSession reports up to 250 ms late still counting), a WebSocket upgrade answered 401 or 403, or a Noise answer that does not authenticate under the password's key; `.keyChanged` for a hub whose Noise key is not the pinned one. A KK handshake that fails is followed at once, inside the same `connect`, by one XX attempt: only XX tells a changed password from a changed hub key. XX checks the pinned key when it completes, and the pin is never replaced.
- **`HubSession.reply` does not wait behind a running turn.** `ask` and `emit` hold the session for their whole turn, so a reply queued behind them reached a hub that had stopped waiting. A reply now goes out on the live client at once.
- The conformance recorder spells a vector file's fractions as the reference does, so the file digests agree; what the SDK produced is still refused when it is not a whole number.

## 0.9.0

- `ThalovantApiError` carries what the API said, not only the line built from it. `problem` is the whole error body parsed, as a `JSONObject`, when it is a JSON object; `errorCode` is its machine-readable code; `detail` is its sentence whole, exactly as sent. The message was the only readable place for the sentence, and it is cut at 200 characters: a `platform_image_required` refusal names every image each refused key may be instead, which is longer than that, so the list a caller needed was the part cut off -- and `refused_images`, `allowed_images` and `allowed_repositories` could only be dug out of the raw `body` by hand. The same held for every structured refusal, `plan_limit`'s `resource`, `limit` and `used` included. The message itself is unchanged, and still never repeats a value the body echoed back from the request.
- `errorCode` follows the rule every SDK now shares: the body's `code` when it is a string with something other than whitespace in it, else the `code` inside a `detail` that is itself an object. A blank `code` used to be reported as `""`.
- `ThalovantApiError.init` takes `detail:` and `problem:` as well, both defaulted. Given a `body` and no `problem`, the error parses one from the body; a value passed explicitly wins. Existing call sites compile unchanged.
- Declares the parity contract's new `api-errors` capability, run against the Python reference's `api-error-vectors.json`: thirteen responses served through `URLSession` and read back from `getHub`, with the results recorded in `contracts/conformance-results.json`.

## 0.8.1

- A refusal ends an `ask` at once instead of letting it run to the deadline. The hub sends `hive.policy.denied` the instant it refuses, with no request id, and the collector's correlation gate dropped it: the ask waited out its whole budget while a caller told somebody their hub "did not answer in time" about a question it had refused and explained. A denial with no request id is taken when it names the type this ask sent and this ask is the only utterance the client has out; a second ask, a query, or a fire-and-forget utterance still inside the shared 10-second grace window makes it ambiguous, so neither takes it.
- `ask` throws `ThalovantPolicyDeniedError` with `quota` -- `period`, `limit`, `used`, `resetAfter` -- for a spent `intent_quota_exceeded`, and a message that fits the refusal rather than offering allow-list advice for a spent day or for `backend_unavailable`.
- An unmatched intent throws the new `ThalovantUnansweredError`.
- **Callers that catch `ThalovantRuntimeError` from `ask` should add the two new types.** This SDK's errors are distinct value types rather than a class hierarchy, so a refusal no longer matches `catch is ThalovantRuntimeError`.
- `ThalovantUnansweredError.said` carries what the person said. Both event names put the input in the event's text; the old read of `reason`/`error` left it empty.
- A fire-and-forget utterance whose publish never happened is dropped again, rather than suppressing a real refusal for the rest of the grace window.
- A refusal on a quota the hub sent no numbers for says a quota has run out, rather than claiming "all questions used".
- Quota counts read `.integer` as well as `.number` -- `JSONValue` keeps them apart, and a whole number off the wire decodes as the former -- are never negative, and a finite double past what an `Int` holds reads as 0 rather than trapping on conversion.
- Declares the parity contract's new `refusal` capability, run against the Python reference's `refusal-vectors.json`.

## 0.8.0

- Speak the rest of the HiveMind protocol. `onHive(_:handler:)` listens to the five hive kinds -- `broadcast`, `propagate`, `escalate`, `intercom`, `rendezvous` -- and `propagate`, `escalate` and `broadcast` send. A refusal is a disconnection rather than an error: a hub's HELLO says nothing about what a client may do, so nothing can check first.
- Receive binary frames. This is how a hub answers `speak:synth`: it renders the utterance and sends the audio back, so a client with no synthesiser of its own can still speak, and it is how a file arrives. The Noise framing marks each frame JSON or not, and a frame marked binary was refused outright -- "Hub sent binary content although this client negotiated JSON only" -- so every one of them was unreachable. `HiveWire.decodeBinaryFrame` reads WIRE-1 properly, including the four payload-type bits and the clip after them, and `onBinary(handler:)` delivers it.
- Read the metadata of a frame the hub chose to compress. The encoder picks per frame whichever of the two is shorter, so compressed metadata is not an edge case; zlib is linked for it, and the clip itself is never inflated whatever the flag says.

## 0.7.2

- Automated patch release of the unreleased changes on `main` since v0.7.1.

## 0.7.1 — 2026-09-13

- Expose advisory reply claim status and first-seen pipeline/skill identifiers, with shared conformance for fallback, mixed stages, legacy hubs and malformed stamps. Existing reply construction remains compatible.

## 0.7.0 — 2026-09-13

- Add managed hub sessions with persistent subscriptions, bounded background retry backoff, terminal close, and no automatic replay of admitted requests. Preferred-origin selection delegates address binding and failed-attempt cleanup to the transport builder.
- Add presentable skill/intent inventories, regional example selection, tri-state catalogue locale support, and private best-effort inventory caches. Explicit language order survives JSON serialization across SDKs; invalid cache records become misses.
- Match Python question detection, including unnamed-locale patterns and Unicode question marks, with shared executable conformance vectors.
- Require reviewed Python reference and consumer evidence in PR and publishing parity checks, with scheduled fresh-dependency conformance checks.

## 0.6.1 — 2026-09-12

- Refresh bundled listing rules to thalovant-languages 0.2.1, matching Python 0.6.8 across 270 languages. Preserve regional inheritance and the corrected French/Spanish trailing-word behavior.
- Regenerate public-reference cases for every shipped locale, including Spanish questions and French complete phrases.

## 0.6.0 — 2026-09-12

- Add locale-aware sentence listings, canonical slot examples, fuller phrase ranking and OVOS-compatible regional language selection.
- Preserve existing example signatures, selected locale and unique rendered limits.
- Snapshot custom rules and bound Foundation regex evaluation; keep zero third-party dependencies.

## 0.5.1 — 2026-09-12

- Reject non-finite or lossy floating-point values in guarded config/personas merges, including stored JSON integer overflow. Preserve native Int values exactly.

## 0.5.0 — 2026-09-12

- Match Python 0.6.3 request hints, location construction, ordered embedded audio replies, strict bounded hex decoding, and speakable intent examples with original phrase priority.
- Default runtime configuration updates to revision-guarded deep merges. Retry only HTTP 412 (three attempts maximum); fail before writing against older servers. Explicit replacement remains available. Merging now requires both hubs:read and hubs:write scopes, plus a paid plan.
- Add regression coverage for conflict preservation, retry limits, unsupported revisions, audio bounds, caller context preservation, and example ranking.

## 0.4.0 — 2026-09-12

- Add hub-addressed skill listing, history, install, update and removal.
- Add optional bounded polling and explicit operation resumption without repeating accepted writes.
- Document shared-runtime scope, authorization and cancellation behavior.

## 0.3.2

- Preserve a description timeout when earlier replies contain only empty or refused definitions; fully answered empty inventories still succeed.

- Redact recognized credential fields recursively in default bootstrap and identity metadata displays, including case, underscore, and hyphen variants; preserve explicit secret serialization and reference fields.

- Reject duplicate active Ask request IDs and Query IDs on the same client before subscribing or dispatching; preserve separate namespaces and remove reservations on collector cleanup.
- Document fresh correlation IDs for later operations and caller-retained idempotency keys for retryable hub creation.
- Isolate provisioning scenarios into named tests and verify the specific missing-token failure before I/O.

## 0.3.1

- Keep admitted physical writes independent of caller cancellation, with a
  separate 20-second write budget. Real write failure or expiry retires only
  the captured connection; successors wait until physical cleanup finishes.

- Apply one Ask timeout across connection admission, authentication, sending and
  reply collection. Clip fixed empty-reply and settling windows to that deadline.
- Freeze Ask collection on policy denial or query timeout, retaining only speech
  received before the hard failure, and interrupt optional waits immediately.
- Apply Query deadlines and terminal replies independently of a retiring send,
  preserving physical transport ownership without replay.
- Propagate non-cancellation write failures during Ask reply phases before
  terminal completion or phase expiry.
- Return the first correlated runtime session ID from Ask and Query while preserving strict request
  correlation and the original request ID.
- Add regressions for blocked connection/send, clipped reply phases, cancellation
  cleanup and explicit event-stream buffer overflow.

## 0.3.0

- Validate both device authorization URLs before displaying a prompt, invoking
  a browser callback, or polling. Accept only HTTP(S) URLs with a host and no
  userinfo, raw whitespace, or control characters; launch with a single URL argument.

- Reject control-plane redirects and credential-bearing HTTP outside explicit
  loopback development endpoints, including caller-supplied session configurations.
  Preserve supplied trust callbacks while retaining SDK redirect ownership.

- Add scoped conversations, direct HiveMind query/cascade replies, bounded event
  streams and waits, action/code input helpers, and local connection/health diagnostics.
- Fall back to engine intent names when the detailed listing is silent as well
  as denied. Discover fallback handlers with a bounded optional probe and expose
  known/unknown discovery plus conservative language answerability.
- Keep query collection open after soft intent misses, recover on later speech,
  and retain partial speech when a policy denial or query timeout terminates it.
- Ignore foreign correlated denials and describe replies; retain content-based
  describe matching only when a reply carries no request id.
- Bound connection timeout across socket open and handshake, and let send
  cancellation skip queued writes without affecting successors. A cancelled write
  that already began sealing retires its session and retains cancellation semantics.
- Propagate task cancellation to URLSession HTTP requests, exclude non-JSON
  response bodies from ordinary errors, and reject unsafe JSON numeric-to-Int conversions.
- Extend network-free inventory, runtime lifecycle, cancellation and security
  regressions while retaining macOS/Linux CI and independent Node Noise interop.

## 0.2.1

- Join concurrent WSS connection attempts instead of rejecting overlapping
  initial requests. Settle all admission waiters and isolate a joining caller's
  cancellation/deadline from the shared handshake.
- Consume the first-party C 0.4.1 pattern-specific handshake bounds fix and
  legacy key-entropy contract; expose AES declarations through the C module.
- Verify all shared C source/header and Swift module-header hashes before CI
  and release artifacts, and retain peer failure logs and startup exit status.
- Add network-free gate cancellation/timeout tests, an imported AES-GCM known
  answer, and XX/KK connection plus encrypted-send interop that verifies all
  three callers joined each pending handshake before releasing peer readiness.

## 0.2.0

- Connect to HiveMind v3 using Noise XXpsk2 or pinned KKpsk0 and the mutually
  advertised `25519_AESGCM_SHA256` suite. Implement exact Argon2id derivation,
  canonical negotiation binding, X25519, ordered AES256-GCM frames and chunks
  using first-party C code shared with the embedded SDK; no external package
  dependency. WSS remains the supported runtime transport.
- Persist static identity and authenticated hub pins in protected files by
  default. Expose `ThalovantNoiseStore` for application Keychain/secure storage.
  Create keys atomically under a separate process lock and reject existing empty
  or truncated state. Conflicting pins and failed authentication are terminal;
  no legacy downgrade.
- Send encrypted HELLO before readiness, serialize nonce assignment with socket
  writes, clear state on disconnect/failure, and isolate old socket callbacks
  during reconnect. Plaintext sends and sends before readiness fail closed.
- Add independent Node XX/KK transcripts, PSK vectors, wire negotiation and
  reconnect, framing/tamper/replay, and persistent-store security tests. Verify
  real Node peer exchanges on macOS and Linux with WebSocket-enabled libcurl.

## 0.1.9

- `listIntents(lang:options:)` throws `ThalovantRuntimeError` when the hub
  answers `ovos.intent.list` with `ok: false`, instead of reading the
  missing `intents` key as an empty list. A refused listing is not an empty
  hub, and reporting it as no intents showed a person a device that can do
  nothing; the engine-manifest fallback stays out of it, since a failed
  query is not a policy refusal.
  `describeIntent(skillId:intentName:lang:options:)` keeps returning an
  empty list for `ok: false`, which is a real answer: the hub does not know
  that registration. Reported by the Kotlin port's review, fixed in the
  reference as thalovant-python-sdk 0.4.40.
- `ThalovantPolicyDeniedError.allowed` keeps only string entries — already
  the case here, now pinned by a test alongside the other ports.
- README: listing an inventory needs `ovos.intent.list` alone;
  `ovos.intent.describe` is needed only when definitions are asked for
  (`IntentInventoryOptions(describe: true)`, the default).

## 0.1.8

- Add the intent inventory: `ThalovantClient.intents(languages:options:)` reads
  the hub runtime's intent manifest (OVOS-INTENT-4 §10) over the client's own
  session and returns a `HubIntentInventory` — every intent each skill
  registered, per language, with the sentences a person says to reach it as
  the skill's locale files wrote them, `{slot}` placeholders included. No
  control-plane credential is involved. `listIntents(lang:options:)` and
  `describeIntent(skillId:intentName:lang:options:)` expose the two underlying
  queries (`ovos.intent.list` / `ovos.intent.describe`) as `IntentRegistration`
  rows and `IntentDefinition`s; `IntentInventoryOptions`, `ListIntentsOptions`,
  and `DescribeIntentOptions` carry the deadline and switches.
- `HubIntentInventory`, `HubSkillIntents`, `HubIntent`, `IntentRegistration`,
  and `IntentDefinition` are `Codable` with the snake_case keys the sibling
  SDKs serialize (`asJSON()` gives the `JSONObject` form), and `HubIntentSource`
  names how an inventory was read (`intent-manifest` or `engine-manifests`).
  `HubIntent.phrasesFor(_:)` matches language tags case-insensitively with `_`
  and `-` folded (`sameLanguage`), and `examples(lang:limit:)` prefers whole
  sentences over ones with a slot, shorter first.
- Queries are correlated by `context.request_id` like every other request, and
  a reply delivered more than once is taken once. Describes are sent together
  and matched by request id, or by the definition's own
  `skill_id`/`intent_name`/`lang` for a hub that does not echo the id. A
  describe the hub never answers leaves that intent without sentences rather
  than failing the inventory.
- Add `ThalovantPolicyDeniedError`, thrown at once from the hub's
  `hive.policy.denied` with `deniedType`, `code`, `reason` and the `allowed`
  list, instead of waiting for a timeout. `IntentInventoryOptions.fallback`,
  on by default, falls back to the engines' own manifests
  (`intent.service.adapt.manifest.get` / `intent.service.padatious.manifest.get`)
  when `ovos.intent.list` is refused; the result then carries names only,
  `source: .engineManifests`, and `denied: ["ovos.intent.list"]`.
- A runtime that attaches each row's `definition` to `ovos.intent.list` when
  asked with `include_definitions` is used as such; one that does not is
  described row by row.
- Reads the same as the reference (Python SDK 0.4.37) on the four points the
  ports settled: `hasPhrases` is true only when at least one intent carries at
  least one sentence; `intents(languages:)` trims each tag and asks once per
  language whatever its spellings (`en-us`, `en-US`, `en_us`), keeping the
  first spelling in `languages`; an intent registered under both engines in
  one language keeps the template row's sentences — the keyword row, which
  carries none, never erases them — and the first row names its `engine`; on
  the names-only fallback the first engine to name an intent decides its
  `engine` (adapt is asked before padatious).
- Describes go out in batches of at most 32 (`defaultDescribeBatchSize`), each
  batch its own subscription window, instead of putting every request in flight
  at once. A hub with 69 intents in two languages is 138 requests and, with
  every reply delivered twice, 276 inbound events; an SDK whose reply queue is
  bounded drops replies past its capacity and returns an inventory missing
  sentences. The per-batch deadline also means a hub that answers nothing fails
  after one batch rather than holding every request open. A window that answered
  nothing contributes nothing rather than discarding what the earlier windows
  found — windows are contiguous slices, so a skill that stops answering can own
  a whole window — and the call fails only when no window produced anything, so
  a hub silent from the start still fails at the first window.
- Language tags are sent as the caller spelled them: the hub runtime folds the
  tag it receives (`standardize_lang` on both store and query in ovos-core's
  manifest), so `fr_FR` matches what `fr-fr` registered, and the SDK does not
  rewrite what the caller asked for.
- `ThalovantEvents` gains the eight intent-manifest and engine-manifest event
  names.
- Internal: `ThalovantClient` drives its transport through the
  `HiveMindBusTransport` seam so the test suite can run the request/reply paths
  against an in-memory hub; `HiveMindWSSTransport` is unchanged. The release
  literals that had drifted (`README.md` install snippet and
  `WireProtocolTests` at 0.1.4 while `VERSION` was 0.1.7) are realigned, which
  the auto-release bump requires.

## 0.1.4

- Automated patch release of the unreleased changes on `main` since v0.1.3.

## Unreleased

- **BREAKING:** removed the admin analytics path. `AnalyticsOverviewOptions` no
  longer has `admin` or `ownerId`, and `analyticsOverview` always calls
  `GET /v1/analytics/overview`; the `GET /v1/admin/analytics/overview` branch
  and its admin-only `owner_id` filter are gone. This SDK ships to non-admin
  customers, so the admin surface is removed rather than exposed.
- Security: `BootstrapIdentityResult.asJSON()` now redacts the `hub` and
  `client` resources by default, matching `identity`. The `client`
  (`POST /v1/clients` response) carries the provisioned credentials —
  `initial_identify` access_key/password/crypto_key/mqtt.username/mqtt.password,
  the `initial_identify_token`, and the echoed `spec` apiKey/password/cryptoKey —
  which previously appeared in the default serialization.
  `asJSON(includeSecrets: true)` is unchanged and still returns everything.
- Security: the secret-bearing types (`ThalovantIdentity`,
  `MqttBrokerCredentials`, `DeviceAuthorizationGrant`, `DeviceLoginResult`) now
  redact their credentials from string interpolation, `String(describing:)`,
  `String(reflecting:)`, and `dump()`. The `asJSON(includeSecrets:)` serializer
  and stored values are unchanged.
- Security: the WSS transport's `lastError` and surfaced connection error no
  longer interpolate the raw `URLError`, which embeds the connection URL and its
  `?authorization=` access-key query; they use the localized failure reason and
  scrub any `authorization=` query value that remains.
- Security: control API HTTP failures (including `POST /v1/clients`,
  `auth/token`, and `device/token`) no longer embed the raw response body in the
  error `message`/`errorDescription` that a UI alert renders — only the status
  and an allowlisted server detail (the error `code` and the server's own
  message), never a validation error's echoed request `input`. The full body
  remains on `ThalovantApiError.body` for `errorCode` decoding.

## 0.1.3

- Hub provisioning on `ThalovantControlPlane`: `createHub` (sends a generated
  `Idempotency-Key` unless you pass your own; retries must reuse the same
  explicit key and payload), `updateHub` and `deleteHub` (both take a **required** `etag`
  sent as `If-Match` — the API rejects a stale *or missing* value with HTTP
  412 and changes nothing), `releaseHub`, `setHubRating`/`clearHubRating`, and
  `getHubRuntimeCapabilities`.
- Runtime groups: `listRuntimeGroups`, `getRuntimeGroup`, `createRuntimeGroup`,
  `updateRuntimeGroup`, `getRuntimeGroupConfig`, `updateRuntimeGroupConfig`
  (the API merges `config` rather than replacing it; `personas` is sent only
  when provided), `releaseRuntimeGroup`, and `deleteRuntimeGroup` (HTTP 409 for
  the workspace default group and for a group that still has hubs attached).
  None of these routes use `If-Match` or an idempotency header.
- Skills: `installRuntimeGroupSkill` (defaults to the `catalog` source;
  `git` installs need a `sourceRef`), `uninstallRuntimeGroupSkill`,
  `listMarketplaceSkills`, `listRuntimeGroupMarketplace`, and
  `listRuntimeGroupInventory`.
- `ReleaseOptions`, `MarketplaceSkillListOptions`, and
  `InstallRuntimeGroupSkillOptions` option structs; every unset field is
  omitted from the request rather than sent as null.
- Scope and plan notes carried in the API docs: the provisioning writes need a
  paid plan plus `hubs:write` (HTTP 402 on the free plan), while the rating
  routes need `hubs:write` **without** a paid plan, the catalog reads need only
  `hubs:read`, and the runtime inspection reads need `hubs:inspect`. Neither
  `listRuntimeGroupInventory` nor `listRuntimeGroupMarketplace` fails when
  nothing is reporting — they answer with an empty list and a pending `source`,
  and `getHubRuntimeCapabilities` is the only route here that can answer HTTP
  409 for a quiet runtime.
- `createHub`/`updateHub` and `createRuntimeGroup`/`updateRuntimeGroup` accept
  the camelCase spellings of the API's snake_case body fields
  (`runtimeGroupId`, `capacityProfile`, `isLocked`, `ownerId`,
  `cloneFromDefault`) and send them as snake_case.
- README: a provisioning walkthrough (discover, create hub, create runtime
  group, install skill, release) with the paid-plan and scope notes.

## 0.1.2

- Documented the two token 429 responses in the README's Errors section: `token_rate_limited` (per-plan per-minute request rate, 60/min on the free plan) and `token_quota_exceeded` (per-plan daily/monthly call quota, with `quota`, `limit`, and `used`). Both carry a `Retry-After` header and a matching `retry_after_seconds`, which is authoritative; the SDK does not retry them, and `ThalovantApiError` exposes no response headers, so `retry_after_seconds` must be read from the body. `errorCode` decodes both codes out of the API's Problem+JSON `detail` object.

## 0.1.1

- `ThalovantControlPlane.loginWithBrowser(options:)`: browser device-flow
  sign-in (`POST /v1/auth/device/authorize` + `POST /v1/auth/device/token`)
  for accounts without a password. `DeviceLoginOptions` carries `scopes`,
  `clientName`, `openBrowser` (best-effort `/usr/bin/open` on macOS and
  `xdg-open` on Linux, skipped on iOS), a `prompt` closure (defaults to
  printing the verification URI and user code), and `timeout` (900 s).
  Polling honors the server `interval` and grows it by 5 s on `slow_down`;
  the approved token is stored on `accessToken` exactly like `login`.
- `ThalovantDeviceLoginError` (`.denied`, `.expired`) for terminal device-flow
  states; polling past `timeout` throws `ThalovantTimeoutError`.
- `DeviceAuthorizationGrant` and `DeviceLoginResult` types, and the
  `defaultDevicePollInterval` constant.
- README: documented device-flow sign-in and constructing
  `ThalovantControlPlane(accessToken:)` with a pre-made API token (CI).

## 0.1.0

Initial release of the Thalovant Swift SDK for iOS 15+, macOS 12+, and Linux.
Swift Package Manager package with zero third-party dependencies.

- `ThalovantControlPlane`: `login` with optional `scope`/`otpCode`/`recoveryCode`
  (MFA fields are sent as `otp_code`/`recovery_code` only when provided;
  MFA-enabled accounts receive HTTP 401 `mfa_required` without one), hubs and
  public hubs (public discovery is unauthenticated), typed `getOperation`,
  memory list/summary/create/get/update/delete with all documented filters,
  `analyticsOverview` with the 13 filters and the admin endpoint switch
  (`owner_id` admin-only), and `createClientIdentity` with an
  `Idempotency-Key` header, `active` option, and `initial_identify` parsing.
- `ThalovantIdentity` and `MqttBrokerCredentials` matching the API client
  identify schema, with JSON and secure-file loading.
- Hub protocol settings (`spec.protocols.{wss,http,mqtt}.enabled`, WSS enabled
  by default) and `data_plane_endpoints` selection with the `wss`, `https`,
  `mqtt` preference order.
- `ThalovantClient` data plane v0.1 over WSS (`URLSessionWebSocketTask`):
  authorization query credential, preshared-key handshake with plaintext
  `hello` reply, AES-128-GCM encrypted HiveMessage frames (pure-Swift cipher
  compatible with the Node and Go SDKs), `ask()` with request-id correlated
  reply aggregation, event handler registration, and `close()`. HTTPS and MQTT
  data-plane transports throw `ThalovantUnsupportedProtocolError`.
- `ThalovantApiError` with HTTP status code, raw body, and decoded error code.
