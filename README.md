# Boreal

Boreal is a native macOS developer preview for managing Windows games on Apple Silicon, their Wine environments and graphics settings. Store integrations are implemented for Steam, GOG and Epic; account and runtime requirements vary. The project is not affiliated with Apple, Valve, GOG or Epic.

## What you can do

- Browse games and their details in one library.
- Configure compatibility runtimes and graphics per game.
- Diagnose launch issues and recover from interrupted sessions.

## Build from source

The current app target requires macOS 27.0 or later. Open `Boreal.xcodeproj` in Xcode 27, choose the **Boreal** scheme and **My Mac**, and build. For an isolated build from the checkout:

```sh
xcodebuild -project Boreal.xcodeproj -scheme Boreal -destination 'platform=macOS' -derivedDataPath /tmp/Boreal-build build
```

The unit tests run with `xcodebuild test … -only-testing:BorealTests`; `.github/workflows/ci.yml` runs them for every push.

Xcode may require an appropriate local signing team. Install or import supported runtimes only from their authorized sources; do not assume any third-party runtime is included or licensed for redistribution.

## Compatibility notes

| Game | What is documented | What to verify on a new build |
| --- | --- | --- |
| Counter-Strike 1.6 | Audio fix using compatible Sikarugir runtime | Launch, reach a game and verify audio output |
| Neverwinter Online | Routing changed to D3DMetal | Launch to gameplay with graphics and login configured |
| Dragon Age: Origins | Historical diagnostics, not a post-change benchmark | Measure the same gameplay segment and settings after changes |

See [CHANGELOG.md](CHANGELOG.md) and [technical documentation](Documentation/) for details. Runtime harness instructions are in [Tests/P0RuntimeHarness](Tests/P0RuntimeHarness/README.md).

## Report a result

Include your Mac model and chip, macOS version, Boreal build, game version/store, runtime, graphics settings, reproduction steps and what you observed. Strip identifying paths, usernames, credentials and tokens from logs.

## Availability and licensing

Developer preview; there is no verified public installer linked here. Review component provenance and check code signing, notarization and clean-machine startup before distributing a binary.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for issue and pull-request guidance.
Report compatibility results with the exact hardware, OS, Boreal build and
runtime. A tracked launch or a rendered frame is not proof of gameplay.

## Source license

The [MIT license](LICENSE) applies to original Boreal source and original project
documentation as described in [license scope](LICENSE-SCOPE.md).
[Third-party notices](THIRD-PARTY-NOTICES.md) apply separately. No public binary
distribution or rights to third-party material are implied.
