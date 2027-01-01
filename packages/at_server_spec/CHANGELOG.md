## 6.0.0
- ⚠️ BREAKING: `NotifyAll` and `Subcommand.all` are removed: an atServer no
  longer serves `notify:all`.
- ⚠️ BREAKING: the stream verb is removed, with `StreamVerb` and
  `AtConnectionMetaData.isStream` and `streamId`; `acceptRequests` no longer
  takes a stream callback.
- fix: the `Batch` verb's `usage()` example spells each entry's `command` key
  correctly.
- fix: the `Otp` verb's `usage()` lists `otp:get`, `otp:put`, `otp:list` and
  `otp:delete`; it named `otp:validate`, which does not exist.
- docs: the `Stats` dartdoc lists stats 12 to 14, 16 and 17, and says which
  stats an enrollment that does not hold `*` may read.
- docs: every form of `info`, `info:brief` included, lists `features`. The
  `Info` dartdoc points at at_commons' `InfoFeature`, `InfoFeatureStatus` and
  `InfoFeatures` for their names, statuses and how to read them. The `Notify`
  dartdoc describes `eAtn` and `eph`.
- docs: the `Notify` dartdoc says `messageType:text` is refused, and that
  `info` lists `notify.text` as Retired.
- build: `at_commons` to `^5.24.0`, which lists `enroll:infons`, `otp:list`
  and `otp:delete`, and defines `eAtn`, `eph` and the `info` features. The
  `Enroll` verb takes its syntax from at_commons unchanged again; the local
  insertion of `infons` is gone.

## 5.2.1
- docs: the Scan/Update/UpdateMeta/Delete verb dartdocs describe the
  at_commons 5.10.0 wire options: `scan:cl`, `:nc`, `delete:dAt` and the
  `:cAt`/`:uAt`/`:eAt`/`:aAt` timestamp fragments.

## 5.2.0
- chore: dependency bump — `at_commons` to `^5.12.0`

## 5.1.0
- feat: introduce enum AtVerb for better preparsing of verbs

## 5.0.4
- chore: remove an `@experimental` annotation

## 5.0.3
- feat: defensive code: ensure `isAuthenticated` and `isPolAuthenticated` 
  may not both be true at the same time
## 5.0.2
- build[deps]: Upgraded the following package:
  - at_commons to v5.0.0
## 5.0.1
- fix: Modify the Otp verb in at_server_spec so that it also returns true from 
  requiresAuth (for consistency and clarity only, as the otp verb handler 
  has its own check for authentication)

## 5.0.0

- fix: BREAKING: Change signature of AtConnection.write
  from `void write(String data)` to `Future<void> write(String data)`

## 4.0.1

- docs: updated CHANGELOG

## 4.0.0

- feat: at_server_spec: BREAKING: make AtConnection generic (i.e. not
  socket-specific) This is in order to enable reuse of the atServer's
  InboundConnectionManager class and InboundConnection interface for WebSocket
  connections as well as Socket connections
- feat: at_server_spec: BREAKING: rename AtConnection's getSocket()
  method to a getter called underlying and have it return the generic type for
  more idiomatic Dart code
- feat: at_server_spec: BREAKING: rename AtConnection's getMetaData()
  method to a getter called metaData for more idiomatic Dart code
- build: at_server_spec: upgrade dependencies

## 3.0.16

- build(deps): upgraded at_commons to v4.0.0

## 3.0.15

- feat: Introduce AtRateLimiter to limit the requests based on the criteria
  defined
- fix: Modify InboundConnection to implement AtRateLimiter to limit requests

## 3.0.14

- fix: Rename TOTP to OTP

## 3.0.13

- feat: added keys verb
- experimental: added totp verb

## 3.0.12

- feat: added enroll verb
- chore: upgraded at_commons version

## 3.0.11

- feat: Added 'notifyFetch' verb

## 3.0.10

- feat: Added clientVersion to AtConnectionMetaData

## 3.0.9

- Added documentation for 'config' verb to support dynamic config change
  functionality
- Upgraded at_commons dependency version to 3.0.18

## 3.0.8

- Exported 'NotifyRemove' verbs in package export

## 3.0.7

- Updated 'info' verb documentation to cover new functionality

## 3.0.6

- Exported 'info' and 'noop' verbs in package export, redux

## 3.0.5

- Exported update_meta.dart and verb.dart in package export
- Upgraded version of at_commons to 3.0.7

## 3.0.4

- Exported 'info' and 'noop' verbs in package export

## 3.0.3

- Added 'info' and 'noop' verbs

## 3.0.2

- updated dart docs for verbs

## 3.0.1

- at_commons version change for AtKey validations.

## 3.0.0

- Sync pagination feature

## 2.0.5

- at_commons version change for last notification time in monitor

## 2.0.4

- dart doc changes for verbs

## 2.0.3

- at_commons version change for stream resume

## 2.0.2

- at_commons version change

## 2.0.1

- at_commons version change

## 2.0.0

- Null safety upgrade

## 1.0.0

- Initial version, created by Stagehand

