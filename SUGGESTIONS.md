# Suggestions: thalovant-swift-sdk

## Ping the hub, as the other SDKs do

- **Problem:** `HiveMindWSSTransport` (`Transport.swift`) sends no WebSocket ping. A link that dies without a word looks connected until the system gives the socket up, which can take many minutes. `HubSession.run()` now covers a sleep and a new network, not a router that restarts.
- **Proposal:** `URLSessionWebSocketTask.sendPing` every 30 seconds while a link is up, and end the link when no pong comes. Check it on Linux, where FoundationNetworking's version has had faults.
- **Impact:** medium. It closes the last silent dead link in this SDK.

## Let an app tell the session that the network changed

- **Problem:** `HubSession.run()` finds a new network by looking every 2 seconds (`Moves.swift`). An app on Apple platforms can hear of it at once from `NWPathMonitor`, but has no way to pass it on: `LinkSupervisor.moved()` only serves a program that drives its own link.
- **Proposal:** a public `HubSession.moved()` that ends the look under way, in the same round in every SDK.
- **Impact:** low. Up to 2 seconds sooner, and an app could then do without the look.

## Decide whether this SDK should manage chat apps

- **Problem:** chat apps (`/v1/bridges`) are not covered here; they are recorded as not applicable.
- **Proposal:** if an app or service built on this SDK needs to connect or pause chat apps, record the obligation in the API's impact file first, then port the Python reference's `chat-apps` capability (models, `SecretValue`, the twelve owner routes, `fields` on the API error).
- **Impact:** low today; avoids a silent gap if such an app appears.

## Browser-specific wording for a denied or expired browser sign-in

- **Problem:** `browserLogin` reuses `ThalovantDeviceLoginError.denied` and `.expired`, as the porting brief requires. Their messages are fixed and name the device sign-in: "... Call loginWithBrowser() again to request a new code." That advice is wrong after a browser timeout.
- **Proposal:** at the next major version, give `ThalovantDeviceLoginError` neutral messages ("The sign-in was denied in the browser.", "The sign-in expired before it was approved."). Or add a `message` that the browser path can set, without a new case, which would break an exhaustive `switch`. Coordinate with the reference, whose errors carry per-call messages.
- **Impact:** low; wording only, no behaviour change.

## Update the Swift page on docs.thalovant.com

- **Problem:** the README now documents `browserLogin` and `interactiveLogin`. The docs page at `docs.thalovant.com/developers/sdks/swift/` lives in another repository.
- **Proposal:** add a "Sign in" section there in the same release train as 0.12.0, mirroring the README's.
- **Impact:** medium for discoverability.

## Say the refusal from `ask` too

- **Problem:** a question written on a link the hub then refuses waits out its deadline and throws a timeout, although the refusal was read milliseconds after the write. `ask` (`Sources/ThalovantSDK/Client.swift`) watches the link only once the hub has queued the turn.
- **Proposal:** let `ask` hold the session's verdict (`LinkLifetime.awaitVerdict`) beside its answer, and throw the refusal when it is read. The Python reference would need the same change.
- **Impact:** a wrong key is said at once instead of after 12 s; no added wait on an accepted link.

## Drop the old reference digest after the Python merge

- **Problem:** `contracts/sdk-parity.json` accepts both `57c7e71f6456` (current) and `6dfb3bb31ac7` (the final candidate) during the rollout.
- **Proposal:** once thalovant-python-sdk `main` carries `6dfb3bb31ac7`, the record can stay as it is: the checker needs the current digest among the acknowledged ones, and this list has always kept every digest acknowledged so far. Prune superseded entries only if the checker or the lead asks.
- **Impact:** low; housekeeping.

## Read the device login's token id from its own answer

- **Problem:** `acceptDeviceToken` (`Sources/ThalovantSDK/DeviceLogin.swift`) returns `tokenId: self.tokenId`, read back after `keepSignIn` stored it. A sign-in finishing on another task in between could hand back the other sign-in's id beside this one's token. Browser sign-in reads the id from its answer (`browserTokenResult`); device login was left unchanged in this port.
- **Proposal:** build the device login's result the same way, with the id from the token answer. It is a device-login change, so it needs its own review.
- **Impact:** low; only concurrent sign-ins on one control plane can see it.

## Fall back to device login when the listener cannot start?

- **Problem:** in a sandboxed macOS app without `com.apple.security.network.server`, `interactiveLogin()` (`.auto`) throws when it picks browser sign-in, though a device login would work.
- **Proposal:** the porting brief (`39e31d8`) decided to keep this an error in every SDK, and that is the contract. If it is revisited, it changes for all SDKs at once, with a vector that injects a bind failure. Until then, README and FAQ tell such an app to add the entitlement or pass `method: .device`.
- **Impact:** medium for sandboxed Mac apps; none elsewhere.

## Make `DeviceLoginResult` `Sendable`

- **Problem:** `DeviceLoginResult` is a public struct of `Sendable` members, but it does not conform, so a caller cannot return it from a `Task` without copying it out. The browser tests project it into a record for that reason.
- **Proposal:** declare `extension DeviceLoginResult: Sendable {}` (checked conformance; every stored property is `Sendable`).
- **Impact:** low; additive.

## Raise three reference gaps with the producer (Python #113)

- **Problem:** the Swift port found three places where the reference's behaviour and its own brief part ways. None is covered by a vector.
  1. `_real_host` treats only a decimal last label as numeric, so `https://auth.0x1/authorize` is usable. The brief says "whenever the last label is a number, it must be one, as a browser reads it", and a WHATWG browser reads `0x1` as a number. Swift keeps the reference's verdict, because it decides `auto`'s method.
  2. `_scrub` splits at `[redacted]` before matching, so a secret that contains the marker survives. The brief's first rule is that the code never appears in an error. Swift takes it out.
  3. The 400 for an oversized `HEAD` head carries a body, where the brief says a HEAD answer carries none. Swift sends none.
- **Proposal:** decide each in the brief, add a vector where it changes a verdict, and let every port follow.
- **Impact:** low; these are pathological inputs. (1) is the only one that can change which sign-in method `auto` picks.

## Hub-side deduplication of questions by request id

- **Problem:** a question cut after its first byte cannot be resent safely, because the hub would run a second copy (a light switched twice, two timers).
- **Proposal:** the hub remembers the `request_id` of each utterance it dispatched for a minute and drops a repeat, and says so in its HELLO; only then may the SDKs resend a written question.
- **Impact:** medium effort, hub and all SDKs; closes the remaining case.

**Managed hub recovery.** Keep the late-answer and cancellation checks when changing request deadlines.
