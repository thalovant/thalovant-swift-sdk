# Maintenance Report

## 2027-01-02: a release waits for an approval

Why: in the other SDKs the registry step asks the owner first. Here the tag itself is the release, so any merge that touches the library published a version with nobody asked.

Changed: `.github/workflows/auto-release.yml`, job `release`, runs in the environment `release` (created the same day: approval by the owner, branch `main` only). The tests of that job run after the approval.

Not run: the next release is the first test.

Transparency Report: AI model Claude Opus 5.6 (Claude Code). Actions: changed the workflow, created the environment and wrote this entry, at the owner's request. Oversight: reviewed through the pull request.

## 2027-01-01: no `ws://` to another machine without `allowCleartext`; `getProfile` and `listClients`

Why: a security and parity review found that the WebSocket link took `ws://` for any host while the access key is part of the URL, and that the Python SDK's `get_profile` and `list_clients` had no counterpart here.

Caveats: nothing was compiled or tested. This machine may not build, so the code and its tests are unproven until the pull request's CI runs, on macOS and on Linux. A `ws://` hub on another machine that connected yesterday is refused until it moves to `wss://` or the program passes `allowCleartext: true`: that is the point of the change.

Changed:

- `Wire.swift` (`authorizedEndpoint`, `isLoopbackHost`), `Errors.swift` (`ThalovantConnectionError.cleartextRefused`), `Transport.swift`, `Client.swift` and `Session.swift` (the option; `run()` stops on the refusal), `Question.swift` (a question does not wait for it), `Runtime.swift` (`doctor()` names it).
- `Account.swift` (new: `AccountProfile`, `getProfile`), `Connections.swift` (`listClients`).
- Follow-up, same day: a cleartext loopback link takes no proxy (`URLSessionHiveSocket.configuration(for:)`, `Transport.swift`). On Linux the system library may still read `http_proxy` itself; the test checks the setting, not the wire.
- Second follow-up: the delegate follows no redirect of the upgrade request (`WebSocketOpenDelegate`, `Transport.swift`), as the account client already did.
- `CleartextRefusalTests.swift` (19 tests) and `AccountTests.swift` (10 tests), both new.
- `contracts/sdk-parity.json`: new hashes of the changed files; `Account.swift`, `Connections.swift` and `AccountTests.swift` added under `control`, `Wire.swift` and `CleartextRefusalTests.swift` under `runtime`, the latter under `session` too. No reference digest added: the Python SDK's own change is recorded when it is published.
- `CHANGELOG.md`, `README.md`, `QUICK_FACTS.md`, `FAQ.md`, `AUDIT.md`, `SUGGESTIONS.md`.

Not changed: the version, the dependencies.

Verification:

- Run: `check-sdk-parity.py --consumer thalovant-swift-sdk`, which compares hashes and says nothing of whether the tests pass.
- Not run: `swift build`, `swift test`, the Node interoperability job, a real hub, any Apple platform. The contract wants the suites run before evidence is refreshed; here CI has to make up for it before the merge.
- Read, not run: the existing tests and `tools/interop` reach their `ws://` hubs on `localhost` or `127.0.0.1`, so none should meet the refusal.

Transparency Report: AI models Claude Fable 5.2 and Claude Opus 5.6 (Claude Code). Actions: wrote the change, the tests and these notes, at the owner's request. Oversight: reviewed through the pull request.

## 2027-01-01: the version commit is pushed by an app; main takes pull requests only

Why: since 2027-01-01 every default branch of the organisation refuses a direct push (rule "pull request required", after the intruder's pushes of 2026-12-31). Auto Release pushed its version commit to `main` with the workflow token, so every release would have stopped at that push.

Changed: `.github/workflows/auto-release.yml`, job `plan`. The commit is made as before and pushed with a GitHub App token (`actions/create-github-app-token`, pinned to a commit). The app's client id and key are the variable `VERSION_COMMIT_APP_CLIENT_ID` and the secret `VERSION_COMMIT_APP_PRIVATE_KEY` of the new environment `release-commit`, which hands them to runs on `main` only. The token is made only when there is a commit to push and is limited to this repository. The commit message ends with `[skip ci]`: an app's push starts workflows, the workflow token's did not, and the `release` job already tests that commit. The checkout no longer keeps the workflow token.

Not changed: what is released and when.

Verification: the workflow parses and its plan script compiles (checked on a cluster pod). Not run: Actions is off in this repository since 2026-12-31, and the environment has no key yet. The first release after both is the real test.

Transparency Report: AI model Claude Fable 5.2 (Claude Code). Actions: rewrote the push, wrote this entry. Oversight: the owner's decision of 2027-01-01 on who pushes the version commit; pull request review.

## 2026-12-26: a ping that needs an answer (0.14.1)

Why: a link that died without a word, a router that restarts for example, looked up until the system gave its socket up, which can take many minutes. The owner asked for the ping `SUGGESTIONS.md` proposed, with the times of the Python SDK (`WSS_HEARTBEAT_SECONDS`).

Changed: `Pings.swift` (new: `PingTimes`, `Hearing`), `Transport.swift` (`HiveSocket.ping`, `HiveMindWSSTransport.pings`, the reader tells `Hearing` when it reads and when it listens), `PingTests.swift` (new, with the in-memory hub behind a real socket), `HomeLinkTestSupport.swift` and `LinkKeepingVectorTests.swift` (their sockets take a ping), the version, `README.md`, `CHANGELOG.md`, `FAQ.md`, `AUDIT.md`, `SUGGESTIONS.md` (the entry is gone), `QUICK_FACTS.md`, `contracts/sdk-parity.json` (hashes; the Python reference stays `ebc9e9832711`).

Verification: on Linux with Swift 6.3.2, `PingTests` (13 tests), most of them once in memory and once through URLSession's own WebSocket on loopback, passes 10 times in a row. Eleven parts were switched off in turn and each time a test failed; the one test nothing was switched off for is `testPingsBreakNoFrame`, as the frames are URLSession's. The full suite passes (624 tests), and so do the source hashes, the tools tests (13) and the Node interoperability run. With Swift 5.10, in the container the release uses, it builds and 83 ping, link and session tests pass, the ping ones in memory alone: its URLSession has no WebSocket. Measured with the real times in a debug build, over a real socket on this laptop: a link muted one second after its last message ended 29.0 and 29.1 s later, and `run()` had a new one less than 0.04 s after that; a quiet link stayed up for 65 s on 3 pings, and through a stop of the whole program of 45 s. Not tried: Apple platforms (CI only), a real hub, a phone.

Transparency Report: AI model Claude Opus 5.6 (Claude Code). Actions: measured `sendPing` on Linux, wrote the change, the tests and these notes. Oversight: task set by the owner; no line-by-line human review.

## 2026-12-26: a session follows a sleep and a new network (0.14.0)

Why: after a sleep or a change of network the old link still looks up. The Python, Rust and Kotlin SDKs find out when their ping goes unanswered; this one sends no ping (see `SUGGESTIONS.md`). Ports thalovant-python-sdk `docs/follow-the-computer-porting.md`.

Changed: `Moves.swift` (new: `Moves`, `OwnAddresses`), `Session.swift` (`run(watching:)`, `keepUp`, `wait(for:atMost:)`, `leave`, `startAfresh`, `LinkSupervisor.moved`), `Transport.swift` (a message is encoded before its turn; `onDial`), `Errors.swift` (`unsendable`), `Client.swift` and `HomeLink.swift` (`dials`), `MovesTests.swift` (new), `HomeLinkTestSupport.swift` (a socket that goes silent), the version, `README.md`, `CHANGELOG.md`, `FAQ.md`, `AUDIT.md`, `SUGGESTIONS.md`, `QUICK_FACTS.md`, `contracts/sdk-parity.json` (Python reference `ebc9e9832711`). `reply` already did not wait for a question; it now also refuses to dial again on a client the session has left.

After the review of #71: a link belongs to the network of its own dial, whichever call made it, so one made on the new network is no longer replaced for the move before it; a link a question brought up again is not dropped after it; a session's `emit` of a message that cannot be encoded leaves the link up; `warm()` starts its waits again after a move. The test of a silent link closes its socket, and tests wait for what they need instead of for a time: one had failed on GitHub's Mac. The rules added by the second review of the Python reference (#139) already held here. Three now have tests: an emit keeps its link, no handler stays on a link left behind, and a dial that ends the session ends it after a move too. The fourth, `close()` cancelling an old link's close, has nothing to cancel here (see `AUDIT.md`).

Verification: on Linux with Swift 6.3.2, `MovesTests` (26 tests) passes 10 times in a row. Each of these fixes was switched off in turn, and the test written for it failed; before that, with the look switched off, 8 of the first 11 tests failed. The full suite passes (611 tests); with Swift 5.10.1, in the container the release uses, it builds and the session and link tests pass; and so do the source hashes, the tools tests (13) and the Node interoperability run. Measured with a release build in a separate process, over a real socket to a hub on this laptop: frozen for 25 s, a new link 1.09 and 1.07 s after it woke up; after a move whose old connection stayed open and silent behind a proxy, a new link in 1.0 to 2.9 s, of which up to 2 s is the wait for the look, about 0.3 s the handshake and 0.75 s the settle wait. Not tried: Apple platforms, a real sleep, a real hub, a phone.

After the second review: an utterance that cannot be encoded no longer counts as one the hub may still refuse (`ThalovantClient.emit`, `forgetUntrackedSend`; tested in `testAReplyThatCannotBeEncodedLeavesTheLinkToTheQuestion`). Before, a question in the next ten seconds could miss a refusal of its own. The move and refusal tests pass (32).

Transparency Report: AI model Claude Opus 5.6 (Claude Code). Actions: wrote the change, the tests and these notes. Oversight: task set by the owner; no line-by-line human review.

## 2026-12-25: review findings on merged pull requests (0.13.10)

Before: 4 automated review comments on #60, #61 and #66 had no answer. Each was checked against `main` (5fbfcb7). Three were still true and are fixed here: the first connect of a session's question, a backslash in a password, and a test that opened a socket to port 1. The fourth (a combining mark after `@`) was fixed in 0.13.6. Found on the way: `MqttBrokerCredentials` printed the login in its `endpoint`; it no longer does. The last rules of the Python reference (thalovant-python-sdk #135, `docs/question-deadlines-porting.md`) are ported with them: one window for the session and its client, the time asked again before a message is sealed, newer proof of a link, bounded closes, redaction, printed forms and the identity's port.

An older comment on #57 (a login in `default_master` shown when a create result is printed) was fixed in 0.13.5; `ReflectionRedactionTests` now covers it.

Changed: `Question.swift`, `Session.swift`, `Client.swift`, `Transport.swift`, `Protocols.swift`, `Identity.swift`, `ControlPlane.swift`, their tests, `contracts/sdk-parity.json` (hashes of this repository's files; reference digest 6b71813d4c50 added).

Verification: on Linux (Swift 6.3.2), the 10 tests of `QuestionTimeoutTests` and `Parity0142Tests` pass; against unfixed `main` 3 of them fail, one for each fix (the question outlasted its 0.5 s timeout by 7.5 s there). The queued-question test passes on both and pins what must not change. 109 tests of the session, link, runtime, redaction and version classes pass. Of the tests taken from Python for this round, 8 fail on the branch before the port, 1 passes on both and 2 cannot compile there. The full suite passed after the port, 581 of 581; small changes came after it (a question given up before it got in line or before the writer saw it, the error of a redial that hangs until the window ends, and a finished question that was never freed), their four tests fail without them, and the 120 tests of the classes they touch pass on the final code. Swift 5.10 and macOS run in CI. No production hub, no device.

Transparency Report: AI model Claude Opus 5.6 (Claude Code). Actions: checked each comment against the code, wrote the fixes, the tests and these notes. Oversight: delegated task; CI and automated review on the pull request; no line-by-line human review before it was opened.

## 2026-12-24: a send that returns means the hub holds the session (0.13.9)

Before: the fire-and-forget sends returned once their frame was written. On a first-contact (XX) link the hub answers this client's key only after the handshake, by keeping the link or closing it, so a send made right after `connect` returned as sent on a link the hub was closing. `healthcheck` and `doctor` called that link healthy.

Now: `LinkLifetime` holds the hub's verdict on its connection, and a send writes its frame once, then waits for it (`sendConfirmed`, `Transport.swift`). KK, a frame from the hub, or a link still open 750 ms after the handshake confirm it; a close with 1000, 1005 or 1008 first is thrown as the refusal, any other as a connection error. `healthcheck` and `doctor` wait the same way. Ports thalovant-python-sdk #134.

Verification, Linux (Fedora, Swift 6.3.2), loopback and in-memory hubs only:

- `SentMeansAcceptedTests` (22) and `LinkVerdictTests` (14): 36 pass. The first file against unfixed `main` (3b39663), without the lines that name the new verdict type: 17 of 22 fail, 48 times because the call returned as sent on a refused link, every public send among them.
- `tools/interop/run.sh`, over a real URLSession socket: the peer reads the event and closes with 1008, with no status, or not at all. Fixed: refusal, refusal, return after 765 ms. Unfixed `main`: "1008: the send returned as sent".
- A window that believes its timer alone fails `testAProgramHeldPastTheWindowStillReadsTheHubsClose`.
- Review round on the PR: a task cancelled while a late close code is awaited throws `CancellationError`; the hub's close code is recorded in the same step that lets go of the socket, so a `disconnect` in between cannot lose it (by reading; no test shows that race); the caller hanging up and the health snapshot are tied to one connection.
- The existing runtime, session, link, Noise, home-link, vector and security suites pass. Not finished here: `SessionInventoryTests.testCacheKeysHashFullNormalizedHostsAndOversizedRecordsAreMisses` and `PythonParityTests.testEmbeddedAudioIsStrictBoundedAndCollected` (the two did not finish in 170 s on unfixed `main` either), and `ListingTests`. Left to CI, with Swift 5.10 and macOS. No production hub, no device.

Transparency Report: AI model Claude Opus 5.6 (Claude Code). Actions: read the reference change, wrote the implementation, the tests and these notes, ran the checks above. Oversight: delegated task; CI and automated review on the PR; no line-by-line human review before the PR was opened.

## 2026-12-17: records Python reference 3518b4993cd9

Changed: `contracts/sdk-parity.json` only. In the Python SDK a connection attempt no longer holds the session's lock, so a redial that hangs blocks neither later questions nor `close()` (thalovant-python-sdk #131). Read, not reproduced: `warm`, `connect` and `run` hold the `busy` gate across `ensure`, and `call` and `close` acquire it with no bound of the question's own (`Session.swift`). No code change in this entry; it is listed for a follow-up.

Verification: `check-sdk-parity.py --workspace` with all eight consumers; CI.

Transparency Report: AI model Claude Sonnet 5.5 (Claude Code). Actions: read the reference change and this SDK's session, appended the digest, this entry. Oversight: task set by the owner; CI; no line-by-line human review.

## 2026-12-17 - A question waits for a connection that dropped

Before: a question asked while the link was down for a second or two (a hub restart, a wifi roam), or whose link died before its first byte went out, failed at once and was lost. Now `ThalovantClient.ask` and `HubSession.ask` wait for the link, at most 6 s, and send it then. Nothing is sent again once any byte of it may have been written: the hub does not deduplicate by request id, and a second copy could switch a light twice or set two timers.

Verification: `Tests/ThalovantSDKTests/QuestionOverADroppedLinkTests.swift` cuts a real local connection (down for a while, dead before the first byte, dead after the question arrived, never back), plus the full test suite. `contracts/sdk-parity.json` records Python reference `74308d18b1bf` and the new evidence hashes. Not tried against a production hub or on a device.

Transparency Report: AI model Claude Sonnet 5.5 (Claude Code). Actions: implementation, tests and these notes. Oversight: task delegated by the owner; CI on the PR; no line-by-line human review before merge.

## 2026-12-15: records Python reference 1d789d9a59ea

Changed: `contracts/sdk-parity.json` only. Python now also reads `defaultPort` (thalovant-python-sdk #129); this SDK already defaults to 5679 and reads every spelling, so its behavior is unchanged.

Verification: `check-sdk-parity.py --release` over all eight consumers.

Transparency Report: AI model Claude Sonnet 5.5 (Claude Code). Actions: read the port default and aliases in this SDK, appended the digest. Oversight: decision confirmed by the owner; PR review and CI.

## 2026-12-15: `https:user:pw@host` kept its password in redacted output

Changed: `urlAuthority` in `Protocols.swift`, `Parity0142Tests.swift`, `contracts/sdk-parity.json` (evidence digests and the Python reference `1e106dbdbdbb`), `CHANGELOG.md`, `AUDIT.md`. A special scheme needs no slash for URL readers, so the password stayed; it is now removed. A non-special scheme still needs a slash.

Also changed after review (CodeRabbit, #62): `cuttingUserinfo` and `redactedCredentials` search by Unicode scalar, so `@` followed by a combining mark no longer hides the userinfo; three cases added to `testLenientURLSpellingsLoseTheirCredentialsToo`.

Verification: the new test cases pass with the rest of the suite; `check-sdk-parity.py --consumer thalovant-swift-sdk` verifies against the Python branch of #128.

Transparency Report: AI model Claude Sonnet 5.5 (Claude Code). Actions: ported the Python pattern change, wrote the tests, refreshed the parity record and notes. Oversight: PR review and CI; not merged by the agent before checks pass.


## 2026-12-15 - Records Python reference 2638e2de626f

thalovant-python-sdk#127 fixed `repr(ThalovantIdentity)` printing `user:password@` from `default_master` and `_redact_credentials` missing `https:/user:pw@host` and `https:\\user:pw@host`. Re-reviewed here: the identity's printed form redacts `default_master`, and its URL redaction cuts userinfo from `scheme://`, `https:/user:pw@host` and `https:\\user:pw@host` (read, not run). Not covered: `https:user:pw@host`, a special scheme with no slash, which URL parsers read as `https://user:pw@host`; the same gap is in Python 0.14.2 and the Node SDK covers it. No code changed; `contracts/sdk-parity.json` records the new reference digest so Python's release gate can pass.

Verification: `check-sdk-parity.py --workspace . --release` over all eight local consumers: "SDK parity reference and all consumers acceptance records verified". Tests of this SDK were not run for this change (no code touched).

Transparency Report: AI model Claude Sonnet 5.5 (Claude Code). Actions: read this SDK's identity printing and URL redaction, recorded the digest. Oversight: none yet; PR review pending, not merged by the agent.

## 2026-12-14: Python 0.14.2 parity round (0.13.5)

Ported the six items of thalovant-python-sdk `docs/0.14.2-porting.md` (main `4c1bf61`, digest `1c4d9d53a07d`): detail from `message` and `fields` (`Errors.swift`), the port in `NativeSignIn.sameTarget` (`NativeSignIn.swift`), `default_master` redaction (`Identity.swift`) and the raw-authority cut in `redactedCredentials` (`Protocols.swift`), which `strippingURLUserinfo` (`ControlPlane.swift`) now uses. Intercom is not applicable; the unreachable-API item already held. `api-error-vectors.json` is re-vendored byte for byte. `contracts/sdk-parity.json` acknowledges the digest with recomputed hashes, and `contracts/conformance-results.json` was re-recorded with `THALOVANT_CONFORMANCE_OUT`.

Verification on Linux (Fedora, Swift 6.3.2): `swift test` passes, new `Parity0142Tests`; `check-sdk-parity.py --consumer thalovant-swift-sdk` against python main prints verified. Not verified on Apple platforms or against a live API.

Transparency Report: AI model Claude Opus 5.5; actions: ported the changes, wrote the tests, updated the parity and conformance files and docs; oversight: PR review and CI.

## 2026-11-29: an ask the hub finishes without speaking (0.13.4)

Ported thalovant-python-sdk #119. `ThalovantTimeoutError.kind` is `.noReply` only after `ovos.utterance.handled` (`ask`) or `hive.query.complete` (`query`) with no speech and no failure, and `HubSession` keeps its link on it. `ask` now records the handled turn's conversation state before it wakes the waiting call. `no-reply-vectors.json` is vendored byte for byte and all six of its cases run in `NoReplyVectorTests`. `contracts/sdk-parity.json` holds the digests of the Python reference before and after #119.

Verification on Linux: `swift build` and `swift test` in the `swift:5.10` container, 513 tests, 0 failures; `swift build` and the runtime, session and vector suites in the `swift:6.3.3` container; the parity check against both references. Not verified on Apple platforms, with the WSS interoperability script, or against a live hub.

Transparency Report: AI model Claude Sonnet 5.5; actions: ported the behaviour, wrote its tests, updated the version, changelog, README and parity file; oversight: PR review and CI.

## 2026-11-15: reflection of a create result, a control plane and a begun sign-in (0.13.3)

Resolved `thalovant-swift-sdk` 0.13.2 from SwiftPM into a consumer package and printed the connector-flow result four ways. `ThalovantIdentity`, `MqttBrokerCredentials`, `DeviceAuthorizationGrant` and `DeviceLoginResult` were already redacted; `BootstrapIdentityResult` (`ControlPlane.swift`), `ThalovantControlPlane` (`dump`) and `NativeSignIn.Begun` (`NativeSignIn.swift`) were not. Fix: redacting description, debugDescription and customMirror on each, `strippingURLUserinfo` in `asJSON()`. `contracts/sdk-parity.json` hashes refreshed for the two changed files; the parity check passes. The version is bumped by the release workflow.

Verification: `swift test` on Linux (Swift 6.3.2) with the new `ReflectionRedactionTests` (3 tests) and the security, connector and request suites passing; the full suite was run as well. Not verified against a live API or on Apple platforms.

Transparency Report: AI model Claude Sonnet 5.5; actions: reproduced the leaks from the tagged package, wrote the conformances, tests and docs; oversight: PR review and CI only.

## 2026-11-14: connector-connections (0.13.0)

Ported the Python reference's `connector-connections` capability (digest `8687c8429e2827ce098a22bfcdeee6545b8bfdf4a18d2ff4c1371eeb477b487c`): the `connector` kind, replay detection that throws `ThalovantCredentialsNotReplayedError`, `serves` on the create result and the typed connection refusals. Own tests in `Tests/ThalovantSDKTests/ConnectorConnectionsTests.swift`; no shared vectors exist for it. Depends on thalovant-api #521 (not deployed); additive against the old API.

Transparency Report: AI model Claude Sonnet 5.5; actions: ported the capability, wrote its tests and updated the version, changelog and parity file; oversight: none yet, review pending.

## 2026-11-12: Python reference digests acknowledged on the intercom branch

`contracts/sdk-parity.json` lists five reference digests that thalovant-python-sdk `feature/intercom-v1` (PR 114) published while it moved. Each is the digest of the `reference` object of that repository's `contracts/sdk-parity.json` (`scripts/check-sdk-parity.py`, `digest(reference)`), and each was reviewed by reading the Python diff of the `intercom` capability for impact on this SDK, then confirmed with `check-sdk-parity.py --workspace <checkouts> --consumer thalovant-swift-sdk`. This SDK has no control-plane announce client, so the `intercom` capability stays `not-applicable` (the reason is in the file) and every acknowledgement is a review, not a port:

| Digest | Python commit | What moved in the Python reference | Review here |
|---|---|---|---|
| `690784dbb9af` | `a07ed9f` | the `intercom` capability: announce, speakers and settings on the control plane (0.12.0) | no control-plane announce client in this SDK: `not-applicable` |
| `66bfb1ac5879` | `6e4e9da` | review round 1: `wait` and targets and DND validated before the POST, docs | Python diff read for impact on this SDK: none; no file here changed |
| `a82b669bc2cb` | `375b822` | amendment 2: `cancel_announcement`, safe ids, the announce timeout, key replay docs | read; none; no file here changed |
| `69badc4fb072` | `577cb4b` | the final API: `intercom:urgent`, speaker `kind`, `can_play`, `policy_synced`, typed problem codes, one text rule | read; none; no file here changed |
| `a0722fec2c54` | `cc33f67` | review round 2: a requests-style session read off the event loop, the urgent-scope code before the generic scope refusal, nested problem members, docs aligned with the API | read; none; no file here changed |

The first digest, `690784dbb9af`, was recorded on 2026-11-11 (below); the other four are recorded here. No source, test or version file changed, so no release is made from this change.

Transparency Report: AI model Claude Sonnet 5.5; actions: added the digest `a0722fec2c54` to `contracts/sdk-parity.json` and recorded the revision and review of every added digest in this report; oversight: none yet, review pending.

## 2026-11-11: intercom (no SDK impact)

The Python reference moved to digest `690784dbb9af` (thalovant-python-sdk 0.12.0, the `intercom` capability). This SDK records the digest and marks `intercom` `not-applicable` in `contracts/sdk-parity.json`, with the reason written there: announcements are sent from the console, the Python, Node, Go and Rust SDKs and the MCP server (intercom contract, section F), never from this SDK. No source, test, documentation or version change; `scripts/check-sdk-parity.py --workspace <checkouts> --consumer thalovant-swift-sdk` passes.

Transparency Report: AI model Claude Sonnet 5.5; actions: edited `contracts/sdk-parity.json` and this report; oversight: none yet, review pending.

## 2026-11-08 — Browser sign-in: last CodeRabbit round on #52 (0.12.0)

**What changed:** CodeRabbit's eight threads on `25b2047`.

- **Fixed in code (2):**
  - The connection cap now counts the accepted tab waiting for its page (`held` in `Loopback.swift`). Before, serving a ready callback while making room could let one more connection in, 65 in all. `testACallbackThatHasArrivedIsServedBeforeAnyConnectionIsClosed` now checks the cap.
  - `TinyHTTPServer.stop()` shuts its connections down under the lock a worker takes to deregister one, so it can never shut down a descriptor another socket has reused.
- **Fixed in the docs (3):**
  - AUDIT.md's links now point at the lines they name; all 21 were checked against the code.
  - The FAQ uses `interactiveLogin()`, which compiles, instead of `interactiveLogin(.auto)`.
  - README, FAQ and CHANGELOG give both printed notices, `Opening your browser …` and, with `openBrowser: false`, `To sign in to Thalovant, visit:`.
- **Answered (3):**
  - A hex numeric label (`auth.0x1`) and a scoped IPv6 host (`[fe80::1%25eth0]`) stay usable. The reference's verdicts are the contract, and Swift's must match them.
  - A JSON number is not scrubbed. The API mints codes with `secrets.token_urlsafe(32)`, and verifiers and states are base64url strings, all sent as JSON strings and echoed as such, so none can arrive as a number. The reference's `_scrub` reads strings alone.

**Verification:**

- `swift build` and `THALOVANT_CONFORMANCE_OUT=contracts/conformance-results.json swift test` (Linux, Swift 6.3.2): **490 tests, 0 failures**.
- The CI's `swift:5.10` image (5.10.1), full `swift build` and `swift test` with the recorder: **490 tests, 0 failures**. It recorded a file identical to the committed one.
- The conformance record is unchanged: `browser-login-vectors.json` 119/119 equals the reference's.
- `check-sdk-parity.py`: verified against Python `39e31d8` (still the PR head) and `main` `44b6e2b`.
- Evidence hashes were refreshed for `Loopback.swift` and `BrowserLoginTests.swift` only (browser-login); every other recorded hash was asserted unchanged.
- macOS: decided by the hosted `test-macos` job on the pushed commit.

### Transparency Report

- **AI Model:** Claude Opus 5.5 (claude-opus-5-5), as a Claude Code agent working for the lead's cross-SDK rollout.
- **Actions Taken:**
  - Checked each thread against the code, the reference's verdicts and the API's code minting.
  - Changed `Loopback.swift`, `BrowserLoginTests.swift` and the docs.
  - Re-ran the suites and the recorder, and refreshed the changed files' hashes.
  - Replied to and resolved each thread, and watched CI.
- **Oversight:** hosted CI (macOS, Linux), the SDK parity workflow and the PR review gate the merge; only the lead merges.

## 2026-11-08 — Browser sign-in: the macOS CI failure on `bf70147` (0.12.0)

**What failed:** `test-macos`, in both CI runs (push and pull request). Linux, `interop-linux`, CodeQL and SDK parity passed. The job log has one failure, the same in both runs: `BrowserLoginTests.testAnAuthorizationEndpointNoBrowserCanOpenIsUnusable` — `XCTAssertFalse failed - https://01.2.3.4/authorize`. Every listener, drain and eviction test, and every vector, passed on macOS.

**Cause:** `isRealHost` used the platform's `inet_pton` to read IP hosts. On macOS, `inet_pton(AF_INET, "01.2.3.4")` succeeds; glibc refuses a leading zero, and so does the reference's `ipaddress.IPv4Address`. So the same configuration was unusable on Linux and usable on a Mac. A Mac's `auto` would have picked browser sign-in where every other SDK picks device login. The IPv6 path had the same dependence, its embedded IPv4 included.

**Fix:** `ipv4Value` and `ipv6Hextets` in `Sources/ThalovantSDK/BrowserLogin.swift` port Python's `ipaddress` parsing exactly: four octets of 1-3 digits, no leading zero, at most 255; up to eight hextets of 1-4 hex digits, `::` once and standing for at least one, an IPv4 address in place of the last two. Nothing calls `inet_pton` any more.

**Test:** `testIPHostsAreReadAsTheReferenceReadsThem` checks 39 IP hosts against verdicts taken from the reference itself (`_usable_authorization_endpoint` at `39e31d8`): leading zeros, short and long forms, `::` rules, embedded IPv4, zones and brackets. The failing assertion stays as it was.

**Verification:**

- `swift build` and `THALOVANT_CONFORMANCE_OUT=contracts/conformance-results.json swift test` (Linux, Swift 6.3.2): **490 tests, 0 failures** (one new test).
- The CI's `swift:5.10` image (5.10.1), full `swift build` and `swift test` with the recorder: **490 tests, 0 failures**. It recorded a file identical to the committed one.
- The conformance record is unchanged: `browser-login-vectors.json` 119/119 equals the reference's.
- `check-sdk-parity.py`: verified against Python `39e31d8` and `main` `44b6e2b`.
- Evidence hashes were refreshed for `BrowserLogin.swift` and `BrowserLoginTests.swift` only (browser-login); every other recorded hash was asserted unchanged.
- macOS: decided by the hosted `test-macos` job on the pushed commit (recorded in the PR).

### Transparency Report

- **AI Model:** Claude Opus 5.5 (claude-opus-5-5), as a Claude Code agent working for the lead's cross-SDK rollout.
- **Actions Taken:** read the failing macOS job logs; traced the failure to `inet_pton`; ported the reference's address parsing and pinned its verdicts in a test; re-ran the suites and the recorder; refreshed the changed files' hashes; pushed and watched CI.
- **Oversight:** hosted CI (macOS, Linux), the SDK parity workflow and the PR review gate the merge; only the lead merges.

## 2026-11-08 — Browser sign-in: third CodeRabbit round on #52 (0.12.0)

**What changed:** CodeRabbit's 14 minor threads on `facb532`.

- **Fixed in code, with tests (5):**
  - an IPv6 zone must be non-empty, with no second `%`, which aligns with the reference;
  - the scrub matches secrets across an existing `[redacted]`, so a code that contains the marker is still taken out;
  - an oversized `HEAD` head's 400 has no body;
  - at the connection cap, connections that have something to read are served before one is closed;
  - the reset test asserts each case's exact status.
- **Fixed in the test helpers (3):** `TinyHTTPServer` closes its socket on a failed setup and shuts down every accepted connection on `stop()`, and `sendWhileReading` never closes a descriptor its sender may still use.
- **Fixed in the docs (4):** the CHANGELOG's exchange status, its cleartext rule and its `.auto` conditions; the FAQ, README and doc comment on when `.auto` needs the entitlement.
- **Answered without a change (2):**
  - A hex last label (`auth.0x1`) stays usable, as the reference's `_real_host` reads it, because the cross-SDK contract decides which configurations are usable. The gap is reported to the lead and pinned by a test.
  - The device-login `acceptDeviceToken` stays unchanged, as before.

The scrub and HEAD changes are stricter than the reference on inputs no vector covers. They follow the brief's own rules, and are recorded in AUDIT.md and SUGGESTIONS.md for the producer.

**Verification:**

- `swift build` and `THALOVANT_CONFORMANCE_OUT=contracts/conformance-results.json swift test` (Linux, Swift 6.3.2): **489 tests, 0 failures** (841 s; two new tests).
- The CI's `swift:5.10` image (5.10.1), full `swift build` and `swift test` with the recorder: **489 tests, 0 failures** (224 s).
- The conformance record is unchanged and equal to the reference (`browser-login-vectors.json`: 119/119 case digests and the file digest), and the 5.10 run recorded the same file.
- `check-sdk-parity.py --workspace <checkouts> --consumer thalovant-swift-sdk`: verified against Python `39e31d8` (still the PR head), and against Python `main` `44b6e2b` (the expected rollout note).
- `python3 tools/check-source-hashes.py` and `python3 -m unittest discover -s tools/tests`: pass.
- Evidence hashes were refreshed for `BrowserLogin.swift`, `Loopback.swift`, `BrowserLoginTests.swift` and `BrowserLoginVectorTests.swift` only (browser-login); every other recorded hash was asserted unchanged.
- **Not run:** no macOS or iOS build was done locally.

### Transparency Report

- **AI Model:** Claude Opus 5.5 (claude-opus-5-5), as a Claude Code agent working for the lead's cross-SDK rollout.
- **Actions Taken:** checked the reference's behaviour on each thread's input against Python `39e31d8` itself; changed `BrowserLogin.swift`, `Loopback.swift`, the two browser test files and the docs; re-ran the suites and the recorder; refreshed the changed files' hashes; replied to and resolved each thread.
- **Oversight:** hosted CI, the SDK parity workflow and the PR review gate the merge; only the lead merges.

## 2026-11-08 — Browser sign-in: CodeRabbit round and the final producer (0.12.0)

**What changed:**

- **The 13 CodeRabbit threads on #52.** Nine were fixed with tests:
  - bracket junk around an authorization host;
  - the callback `error` kept only as an RFC 6749 code;
  - the token id read from the exchange answer;
  - a one-pass, overlap-proof scrub;
  - the device fallback's opener run off the polling task;
  - accept batches bounded, and the oldest idle connection evicted;
  - the wait's deadline checked when a callback is accepted;
  - desktop-only tests gated to macOS and Linux;
  - the README/FAQ/CHANGELOG wording on `prompt`, and the AUDIT evidence line.

  One was resolved by the producer's change 6 (no tab deadline). Two were answered as the cross-SDK contract: a listener that cannot start still raises in `auto`, and the printed URL carries the state. The pre-existing device-login `acceptDeviceToken` read-back was reported to the lead, not changed.
- **The final producer, thalovant-python-sdk #113 at `39e31d8`.**
  - `browser-login-vectors.json` was re-vendored byte for byte (sha256 `b0c73f808c4f26328c27dd4d04eebfbbc3e7c0c81b8d63a666f63737d0259e73`, 119 cases).
  - Its ten changes, all ported:
    - every request is checked against the API's origin (`buildRequest`);
    - `token_endpoint` refuses a colon and a broken `%`-escape;
    - `authorization_endpoint` refuses port 0 and anything above 65535, and the host must be an IPv6 address in brackets, an IPv4 address or an ASCII DNS name;
    - only RFC 6749 error codes are kept from a callback;
    - only a nil `deviceName` gets the default;
    - the accepted tab's 60 s bound is dropped;
    - a HEAD answer has no body;
    - the exchange's answer is redacted before its message is built, then a fresh error is made;
    - every answer is drained (2 s / 1 MiB) before close;
    - the wording is "a link or code sent to someone on another computer delivers nothing to the sender".
  - The exchange now goes out on a session of its own (`performOnce`), so it is never sent on a reused connection.
- **`contracts/sdk-parity.json`:** the interim candidate `49744ee385bf` was replaced by the final `6dfb3bb31ac7` beside the current `57c7e71f6456`. Evidence hashes were refreshed only for the files that changed (`BrowserLogin.swift`, `Loopback.swift`, `ControlPlane.swift` and the two browser test files), with every other recorded hash asserted unchanged. `ControlPlane.swift` also moves for api-errors, connection-admission, connection-kinds, control and device-login, because the origin check and `performOnce` live there.

**Why:** the review found real gaps, and the producer revision folds in every port's findings. The parity gate needs each consumer to run the final vectors and acknowledge the final digest before Python merges.

**Verification:**

- `swift build` and `THALOVANT_CONFORMANCE_OUT=contracts/conformance-results.json swift test` (Linux, Swift 6.3.2): build complete, **487 tests, 0 failures** (879 s).
- `browser-login-vectors.json` results: **119/119** case digests and the file digest equal the reference's at `39e31d8`. The 98 earlier cases recorded exactly what they did before, and every other vector file's results are unchanged.
- The CI's `swift:5.10` image (5.10.1), full `swift build` and `swift test`: build complete, **487 tests, 0 failures** (222 s).
- `check-sdk-parity.py --workspace <checkouts> --consumer thalovant-swift-sdk`:
  - against Python `39e31d8`: verified, no gaps;
  - against Python `main` `44b6e2b`: verified, with "declares capabilities the reference does not know yet: browser-login", the expected rollout state.
- `python3 tools/check-source-hashes.py` and `python3 -m unittest discover -s tools/tests` (13 tests): pass.
- **URLSession retry check.** On Linux, with the exchange sent on the shared session, the POST reused the configuration's keep-alive connection, and its libcurl sent it once even when that connection died after the server read it. In `swift:5.10`: with the shared session the POST also reused connection #1, was sent once, and URLSession did not notice the hang-up. The exchange hung until the 60 s request timeout (`-1001`), so the tab waited a minute. With the dedicated session it failed at once on a new connection (the full 5.10 run above). The dedicated session takes the reuse away on every platform. `testTheExchangeIsSentOnceEvenWhenItsConnectionDies` pins one POST, on a new connection, against a real keep-alive server.
- **The live API.** `https://api.thalovant.com/v1/auth/native/config` answered 200 with `authorization_endpoint` `https://dash.thalovant.com/authorize`, `token_endpoint` `/v1/auth/native/token`, `sdk_client_id` `thalovant-sdk` and S256. Through the SDK, `browserLogin(openBrowser: false, timeout: 2)` read that configuration, bound the listener, built `https://dash.thalovant.com/authorize?response_type=code&client_id=thalovant-sdk&redirect_uri=http%3A%2F%2F127.0.0.1%3A<port>%2Fcallback&code_challenge=<43>&code_challenge_method=S256&state=<32>&device_name=…`, opened nothing, and expired as expected.
- After the full runs, two doc comments were reworded (comment-only, in `BrowserLogin.swift` and `ControlPlane.swift`). `swift test --filter "BrowserLogin|DeviceLogin|NativeSignIn|ApiErrorVector|AdmissionVector|ConnectionKindsVector|RequestBuilding|ControlPlaneSecurity"` then ran **134 tests, 0 failures**, recording results identical to the committed ones, and those two files' hashes were refreshed.
- **Not run:** no macOS or iOS build was done locally. Hosted CI builds and tests macOS, and nothing builds iOS.

### Transparency Report

- **AI Model:** Claude Opus 5.5 (claude-opus-5-5), as a Claude Code agent working for the lead's cross-SDK rollout.
- **Actions Taken:**
  - Read the 13 review threads and the producer's diff and brief at `39e31d8`.
  - Changed `BrowserLogin.swift`, `Loopback.swift` and `ControlPlane.swift`, and the two browser test files, adding tests for every fix and every row.
  - Re-vendored the vectors and re-recorded the results, refreshed the changed-file hashes, and updated the docs and these records.
  - Replied on and resolved each thread.
- **Oversight:** hosted CI (macOS, Linux), the SDK parity workflow and the PR review gate the merge, and only the lead merges.

## 2026-11-08 — Browser sign-in (0.12.0)

**What changed:**

- `browserLogin(options:)` and `interactiveLogin(options:)` (`Sources/ThalovantSDK/BrowserLogin.swift`): browser sign-in with PKCE on a `127.0.0.1` loopback redirect, and the auto/browser/device chooser, ported from thalovant-python-sdk #113 (`e3999cb`, Python 0.11.0).
- `Sources/ThalovantSDK/Loopback.swift`: the listener (POSIX sockets and `poll(2)`) and the callback rules.
- An internal `deviceLogin(options:launch:)` in `Sources/ThalovantSDK/DeviceLogin.swift`, which `loginWithBrowser` now delegates to, so the chooser's device fallback can take the injected opener. Device login's behaviour is unchanged.
- `browser-login-vectors.json` vendored byte for byte, with `Tests/ThalovantSDKTests/BrowserLoginVectorTests.swift` (all 98 cases) and `Tests/ThalovantSDKTests/BrowserLoginTests.swift` (27 edges).
- `contracts/sdk-parity.json`: the candidate digest `49744ee385bf` beside the current `57c7e71f6456`; `browser-login` bound to its implementation and test hashes; `device-login`'s `DeviceLogin.swift` hash moved after its vectors were re-run.
- `contracts/conformance-results.json`: recorded by the full suite.
- Version 0.12.0 (`VERSION`, `defaultThalovantUserAgent`, the README install snippet, `CHANGELOG.md`).
- Updated `README.md` (Sign in), `AGENTS.md` (sign-in rule), `QUICK_FACTS.md`, `FAQ.md`, `AUDIT.md` and `SUGGESTIONS.md`.

**Why:** a device code can be relayed to somebody else (device-code phishing). A loopback redirect cannot, because the browser that approves hands the code to its own computer. The cross-SDK contract (`browser-login`, Python reference) makes it required here.

**Verification:**

- `swift build` (Linux, Swift 6.3.2): build complete.
- `THALOVANT_CONFORMANCE_OUT=contracts/conformance-results.json swift test` (Linux, Swift 6.3.2): **469 tests, 0 failures** (846 s). That is 428 on `main` before the change, plus 41 new: 14 vector tests and 27 edge tests.
- The recorded `browser-login-vectors.json` results match the Python reference's: 98/98 case digests, and the same file digest (`b17cb43466c0`). Every other vector file's recorded results are unchanged.
- `swift build` and `swift test --skip-build --filter "BrowserLogin|DeviceLogin|NativeSignIn|VersionTests"` in the CI's `swift:5.10` image (5.10.1): build complete, **78 tests, 0 failures**.
- `python3 tools/check-source-hashes.py` and `python3 -m unittest discover -s tools/tests` (13 tests): pass.
- `check-sdk-parity.py --workspace <checkouts> --consumer thalovant-swift-sdk` passes against the Python PR head `e3999cb`, which carries the candidate digest `49744ee385bf`, and against Python `main` `44b6e2b`, where `browser-login` is reported as not known yet, the expected rollout state.
- The vendored vectors' sha256 is `9058adf2ad30fd8b7f255882ce718865170d0d4b84d36f8fbfa23bde51d1651e`, identical to the reference's file.
- **Not run:** no macOS or iOS build was done locally. Hosted CI builds and tests macOS, and nothing here builds iOS. The `@available(iOS/tvOS/watchOS/visionOS, unavailable)` path and the `#else` branches are compiled only there.

### Transparency Report

- **AI Model:** Claude Opus 5.5 (claude-opus-5-5), as a Claude Code agent working for the lead's cross-SDK rollout.
- **Actions Taken:**
  - Read the contract, the Python reference and its porting brief.
  - Wrote the Swift implementation, the listener, both test files and the scripted API and raw-socket browser harness.
  - Vendored the vectors.
  - Ran the suites on Linux (Swift 6.3.2, and the CI's `swift:5.10` image) and recorded the conformance results.
  - Bound the parity record and wrote the docs and these records.
- **Oversight:** no human review yet. Hosted CI (macOS and Linux), the SDK parity workflow and the PR review gate the merge, and only the lead merges. macOS and iOS were not built locally.

## 2026-11-03 — Chat apps parity acknowledgment

**What changed:** `contracts/sdk-parity.json` records the Python reference digest `1e56099da5db` (thalovant-python-sdk#108) and answers its new `chat-apps` capability as not applicable, with the reason the reference gives:

> The iOS SDK is the app's data plane to its hubs. The API's impact records for chat apps record no Swift obligation: an owner connects and manages chat apps from the console, the Python, Node, Go and Rust SDKs or the MCP server, never from the phone app.

No source, test or version file changes, so `auto-release.yml` publishes nothing.

**Why:** the reference's release gate refuses to publish while any consumer has not answered a capability. Chat apps (the `/v1/bridges` owner routes) ship in the Python, Node, Go and Rust SDKs and the MCP server.

**Verification:** `check-sdk-parity.py --workspace <checkouts> --consumer thalovant-swift-sdk` verifies this acceptance against the reference branch, and against `main` (where the new digest is only a candidate). The language suite runs in hosted CI on this PR.

### Transparency Report

- **AI Model:** Claude Opus 5.5 (claude-opus-5-5), as a Claude Code agent.
- **Actions Taken:** added the digest and the `chat-apps` entry; wrote this entry and the quick facts, FAQ and suggestions files.
- **Oversight:** hosted CI and the CodeRabbit review gate the merge; the platform owner's coordinating agent merges.

## 2026-11-03 — CodeRabbit follow-up (#42)

One review thread was still open on merged #42: the 0.10.4 changelog entry said `NSHomeDirectory()` "is the same user folder on macOS and Linux". In a sandboxed macOS app it is the app's container, as on iOS. The entry now says so: the user's home folder on Linux and unsandboxed macOS, the app's container on iOS and sandboxed macOS. Code is unchanged: `Sources/ThalovantSDK/Noise.swift` and `Sources/ThalovantSDK/Inventory.swift` still fall back to `NSHomeDirectory()`, and `FileManager.homeDirectoryForCurrentUser`, which they used before, also answers the container in a sandboxed macOS app, so no default folder moved.

### Verification

- Wording-only change to `CHANGELOG.md`; no source or test file changed, so no new test applies. CI runs the full suite on the pull request.

## Transparency Report

- **AI Model**: Claude Opus 5.5.
- **Actions Taken**: Checked the thread against `main` (81acc01), rewrote one sentence of the 0.10.4 changelog entry, wrote this report and `AUDIT.md`, and replied on the thread.
- **Oversight**: Run by an agent on the repository owner's request to handle every open CodeRabbit thread; merged through the normal CI gates. No release: `CHANGELOG.md` is not a release-relevant path for `auto-release.yml`.

**Managed hub recovery.** Keep the deadline and correlation cases in Tests/ThalovantSDKTests/PythonParityTests.swift alongside the shared vectors.
