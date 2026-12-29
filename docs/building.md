# Building it yourself

[← Back to the README](../README.md)

One CMake build covers everything. You need Xcode and a few packages from Homebrew:

```sh
brew install cmake ninja openssl@3
cmake -G Ninja -S . -B build
ninja -C build
ctest --test-dir build --output-on-failure
```

The new Wired Classic and Wired Classic Server need Xcode 27, macOS 14 and CMake 3.29 or later. If you don't have that, add `-DWIRED_MAC=OFF` and they are left out. Everything else is fine with macOS 12.

Your build runs on the kind of Mac you made it on, Apple Silicon or Intel. To support an older macOS than your own, you need the OpenSSL of a [release](releases.md).

The build is optimized and has debugging symbols. Add `-DCMAKE_BUILD_TYPE=Debug` if you want to step through the code.

Prefer an Xcode project? `cmake -G Xcode -S . -B build-xcode` makes you one.

## Testing on Linux

`scripts/test-linux.sh` builds and tests the server, the tracker and the terminal client in a Docker container. Add `-a amd64` for the other architecture and `-s` for sanitizers.

## What is where

| Folder | What |
|---|---|
| `WiredMac` | Wired Classic, the new Mac client |
| `WiredServer` | Wired Classic Server, the Mac app for running a server |
| `WiredClient` | The original Mac client, also called Wired Classic. It only gets fixes, in the releases 1.4.x, and is built here for tests |
| `wired` | The server itself |
| `trackerd` | The tracker |
| `wire` | The client for the terminal |
| `libwired`, `WiredAdditions` | The C library and the Objective-C frameworks that everything is built on |

The first commit of this repository has the original sources from 2011, if you want to see where it all came from.
