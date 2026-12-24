# Wired

Wired 1.x by Zanka Software, chat, news and file sharing over TLS, brought up to date for current macOS on Apple Silicon. The original sources from 2011 are the first commit of this repository.

| Folder | Program |
|---|---|
| `WiredClient` | Mac client |
| `WiredMac` | New Mac client in SwiftUI, in development and not part of the releases (`-DWIRED_MAC=OFF` leaves it out) |
| `WiredServer` | Mac app for running a server |
| `wired` | Server daemon |
| `trackerd` | Tracker daemon |
| `wire` | Terminal client |
| `libwired`, `WiredAdditions` | Shared C library and Objective-C frameworks |

## Building

Requires macOS 14 or later, Xcode, CMake 3.29 or later and these Homebrew packages:

```sh
brew install cmake ninja openssl@3
cmake -G Ninja -S . -B build
ninja -C build
ctest --test-dir build --output-on-failure
```

`cmake -G Xcode -S . -B build-xcode` creates an Xcode project instead.

## Releases

```sh
scripts/build-dependencies.sh deps                 # OpenSSL for macOS 14
scripts/package.sh 1.4 deps build-release dist     # build, test and zip
```

The products are signed ad hoc and not notarized.

Pushing a version tag such as `v1.4` does the same on GitHub and publishes the zip files as a release (`.github/workflows/release.yml`). A tag with a hyphen, such as `v1.4-rc1`, makes a prerelease. Mac build time is limited while the repository is private, so nothing runs on ordinary pushes.

## Compatibility

Protocol, ports and file formats are those of Wired 1.x. Connections need TLS 1.2 or later, so original clients and servers that only support older versions cannot connect. The server stores passwords as salted hashes, which original servers cannot read.
