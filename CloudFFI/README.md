# CloudFFI

Koda Cloud's client is Rust, in [koda-cloud](https://github.com/Ivorisnoob/koda-cloud)'s `client/`: keys, the device chain, pairing, sealing and opening ops, and every body of the server's API. The app links it as a static library and calls its two C functions with JSON (`Koda/Cloud/CloudCore.swift`).

- `include/` holds the header and the module map (`KodaCloudFFI`, which links `koda_client` and `iconv`).
- `lib/ios/` and `lib/mac/` hold the built libraries. They are not committed: `build-client.sh` makes them from a koda-cloud checkout.

```sh
CloudFFI/build-client.sh ~/Developement/koda-cloud ios    # arm64 iPhone
CloudFFI/build-client.sh ~/Developement/koda-cloud mac    # arm64 + x86_64
```

The build finds them through two settings, given on the command line (CI does this; the path is quoted because it may hold spaces):

```sh
xcodebuild … 'SWIFT_INCLUDE_PATHS="$(SRCROOT)/CloudFFI/include"' 'LIBRARY_SEARCH_PATHS="$(SRCROOT)/CloudFFI/lib/mac"'
```

Without them `canImport(KodaCloudFFI)` is false and the app builds as before, with Koda Cloud's settings saying it isn't in this build.
