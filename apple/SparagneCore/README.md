# SparagneCore

Swift package wrapping the Rust core through UniFFI.

Everything in `Sources/SparagneCore/SparagneCore.swift` is generated; do not
edit it. Hand-written additions live beside it (currently `ErrorCodes.swift`).

## Building

```sh
bash apple/build-core.sh          # from anywhere in the repo
swift test --package-path apple/SparagneCore
```

`SparagneCoreFFI.xcframework` is git-ignored, so a fresh clone must run the
build script before the package resolves.

## Checking the app's Swift on Linux

```sh
scripts/check-swift-linux.sh                       # builds, then runs every test
scripts/check-swift-linux.sh test --filter Loan    # any arguments of `swift`
```

Compiles the app's `Core`, `Model`, `Support` and `Sync` with its tests, in
Swift 6 mode with the settings of `project.yml`, and fails when
`SparagneCore.swift` is not what the core generates. It needs cargo, and
Docker or a Swift 6.4 toolchain.

The package is `apple/LinuxCheck`: symlinks to the app's files, plus stubs for
what Linux lacks (the Keychain, OSLog, `UndoManager`, `String(localized:)` over
the app's own catalog in English). The views are not compiled. A file of `App`
or `Views` without a view in it is linked in the package; a type without one in
a view's file is taken out by the script, which lists them (`extract`), so a
new test of either needs its link or its line. A new file with a view in the
four folders goes in the target's `exclude`. `LedgerColumnsTests`,
which measures text with AppKit's fonts, is left out. A green run does not
replace `xcodebuild test` on a Mac.

## Conventions

- Rust `snake_case` becomes Swift `lowerCamelCase` for functions, methods,
  parameters, record fields and enum cases. Error cases keep `UpperCamelCase`.
- Ids and timestamps travel as strings: `Uuid`, `OffsetDateTime` (RFC 3339 with
  offset), `UtcDateTime` (RFC 3339, `Z`) and `NaiveDate` (`yyyy-MM-dd`) are all
  `typealias … = String`.
- Command ids are minted in Rust. Build envelopes with `newEnvelope` or
  `createVaultEnvelope`, never by calling `CommandEnvelope.init` directly.
