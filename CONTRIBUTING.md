# Contributing

Build with Swift 6 and Xcode Command Line Tools on macOS. Run the integration checks with Node.js 22.13 or later:

```sh
./scripts/test.sh
```

See [DESIGN.md](DESIGN.md) for the architecture, protocol, and trust boundaries. Keep changes focused, preserve message recovery and workspace behavior, and describe how changes were checked. Adapter changes should include a real harness test when possible.

Keep credentials, local state, and private conversations out of commits.
