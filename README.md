# discover-jesus-ios

Code used to create iOS app for discovering Jesus.

## Canonical Xcode entrypoint

Use the workspace and scheme below for local development and CI:

- Workspace: `DiscoverJesusPlatform.xcworkspace`
- Scheme: `DiscoverJesus`
- Project resolved by the workspace: `DiscoverJesus/DiscoverJesus.xcodeproj`

## Local build and test

From the repository root:

```bash
mkdir -p TestResults
xcodebuild \
  -workspace DiscoverJesusPlatform.xcworkspace \
  -scheme DiscoverJesus \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -enableCodeCoverage YES \
  -resultBundlePath TestResults/ios-coverage.xcresult \
  CODE_SIGNING_ALLOWED=NO \
  clean build test
xcrun xccov view --report --json TestResults/ios-coverage.xcresult
```

Notes:
- The active simulator can vary by machine and Xcode version.
- `CODE_SIGNING_ALLOWED=NO` keeps CI and local simulator runs free of signing credentials.
- The coverage report includes app and test targets; use the `DiscoverJesus`
  app target's line coverage as the app baseline.

The reader uses `ReaderAPIBaseURL` from the generated Info.plist. Debug builds
default to the local API; Release builds target the development API over HTTPS.
For a physical-device Debug build against the hosted API, set the build setting
`READER_API_BASE_URL` to
`https://api-dev.onebreathpeople.com/api/content/pages`. The reader currently
requests the `en-US` locale.

## Registration preview

Debug builds include a registration preview; release builds do not. It can
simulate a duplicate warning or send the entered details to the development API
at `https://api-dev.onebreathpeople.com/api/registration/passkey/options`. A duplicate response
requires editing at least one detail; there is no continue-unchanged action.
The owner accepted Debug-only registration for EPIC-004 closeout; making it
available in Release builds remains future work.
The updated backend was deployed to development on 2026-12-27; a physical
iPhone check subsequently blocked a full-match registration. The old
confirmation override has not been independently tested against that
deployment. Use fictitious data with a development API. Self-registration is
disabled by default and requires the profile migration and explicit
configuration.

The preview validates the returned options and, in debug builds, connects
compatible options to Apple's platform-passkey flow. It requires the selected
`onebreathpeople.com` relying party and rejects unsupported options. The
native adapter completes one passkey attempt, sends the attestation response,
and keeps the same completion in memory for an identical retry after an uncertain
result. Leaving the preview cancels an outstanding options request, but an
already-started passkey or completion attempt continues and its outcome remains
available when returning to the preview while its owning screen remains in
memory. Repeated actions do not start another options request while one is
tracked; a cancelled response cannot start a passkey after reopening. Cancellation
does not guarantee the server stopped processing a request. Completion errors are
shown without claiming the outcome is known; starting over from an uncertain
outcome requires confirmation because it discards the in-memory retry. It
cannot recover after app termination, app data loss, or challenge expiry.
If Apple reports an unexpected passkey-creation error, the preview warns that a
passkey may have been created before allowing the tester to start over. An
explicit Apple cancellation shows a retry message and remains retryable.

On 2026-12-12, an unsigned Debug build for the physical iOS target succeeded.
Its minimum iOS version is 27.2. This does not verify signing, installation,
associated-domain acceptance, or passkey behavior on an iPhone.

Apple requires a verified [`webcredentials` associated domain](https://developer.apple.com/documentation/authenticationservices/supporting-passkeys)
for native passkeys, including the matching app entitlement and hosted
association file. The app entitlement and Vite association source are prepared
for `com.onebreathpeople.discoverjesus`. On 2026-12-07,
`https://onebreathpeople.com/.well-known/apple-app-site-association` returned
HTTP 200 and JSON matching the published file. On 2026-12-19, the owner
reported completing a registration using a signed debug build on a physical
iPhone against the hosted development API. A database check confirmed the
test account and passkey without authoring grants or an author session.
The installed build's exact source revision and the native origin were not
independently checked.
The backend stores hashes without pending profile details; expired rows are
not automatically removed. Reader sign-in, durable key-ring recovery, and
additional device and failure-path tests remain outstanding.

## Continuous integration

GitHub Actions workflow: `.github/workflows/ios-ci.yml`

The pipeline runs on:
- pull requests targeting `dev` or `main`
- pushes to `dev` or `main`

Pipeline checks:
- Validate pinned backend HTTP fixtures and explicitly mapped navigation actions;
  run negative contract probes before building. See
  [contract fixture mappings, gaps, and refresh instructions](contracts/README.md).
- Build the app and run tests on an automatically selected iOS simulator.
- Collect app line coverage, include it in the workflow summary, and upload the
  `.xcresult` report as an artifact. Coverage thresholds are not enforced until
  the platform owner approves a target.
- Fail on any build or test failure.
- Scan dependencies for known vulnerabilities:
  - pull requests and pushes: OSV scanner recursive manifest scan