# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

The Wired 1.x suite by Zanka Software (chat, news and file sharing over TLS), being modernized for macOS 12+ on Apple Silicon and Intel. The first commit holds the original 2011 sources; the autoconf files, Xcode projects and installers were removed later and are only in the history.

| Folder | What | Language / prefix |
|---|---|---|
| `libwired` | Base library used by everything else | C, `wi_` / `WI_` |
| `wired` | Server daemon (protocol 1.1) | C, `wd_` / `WD_` |
| `trackerd` | Tracker daemon (protocol 1.0) | C, `wt_` / `WT_` |
| `wire` | Terminal client | C, `wr_` / `WR_` |
| `WiredAdditions` | WiredFoundation, WiredAppKit and WiredNetworking frameworks; wraps libwired | Obj-C, `WI` |
| `WiredClient` | The original Mac client, also called Wired Classic.app; only fixes, no new features. Its releases come from the 1.4 series, here it is only built for tests | Obj-C, `WC` |
| `WiredMac` | Wired Classic.app, the Mac client in SwiftUI from 2.0 on; needs macOS 14 (`-DWIRED_MAC=OFF` leaves it and Wired Classic Server.app out) | Swift |
| `WiredServer` | Wired Classic Server.app, runs and configures `wired`; SwiftUI from 2.0 on, needs macOS 14 | Swift over an Obj-C model, `WC` |

## Building and testing

One CMake build covers everything. It needs `cmake` (3.29 or later), `ninja` and `openssl@3` from Homebrew; OpenSSL is linked statically. `wire` uses the libedit of the system.

```sh
cmake -G Ninja -S . -B build                             # -G Xcode for an Xcode project
cmake -G Ninja -S . -B build-asan -DWIRED_SANITIZE=ON    # AddressSanitizer and UBSan
cmake -G Ninja -S . -B build-tsan -DWIRED_SANITIZE_THREAD=ON -DWIRED_MAC=OFF    # ThreadSanitizer, for the C programs
ninja -C build
ctest --test-dir build --output-on-failure

build/libwired/test/libwired-tests wi_test_set           # a single libwired test
ctest --test-dir build -R '^wired-parts$'                # parts of the server that need no connection
WIRED_BIN=build/wired/wired TRACKERD_BIN=build/trackerd/trackerd \
  python3 tests/integration/run.py [-j jobs] [--tagged] [name]   # server tests, filtered by name
ctest --test-dir build -R '^wire$'                       # terminal client against real and hostile servers
ctest --test-dir build -j 6 -R '^wired-mac'              # the new client, one test for each class of tests
WIRED_MAC_IMAGES=<folder> ctest --test-dir build -R '^wired-mac-ImageTests-de$'   # saves images of all views in German
ctest --test-dir build -R '^wired-server'                # Wired Classic Server.app; WIRED_SERVER_IMAGES saves its images
scripts/test-linux.sh [-a arm64|amd64] [-n name] [-s] [-- ctest options]   # build and test on Linux in Docker, -s with sanitizers
```

- On Linux only `libwired`, `wired`, `trackerd` and `wire` are built, with OpenSSL linked dynamically and libunistring in place of CoreFoundation. `cmake --install` works only there; its services, users and `wired-setup` are in `linux/`.
- On Windows only `libwired` and `wired` are built, with MinGW (UCRT64 of MSYS2). `libwired/windows` has the functions of POSIX that are missing there: paths with a drive are `/C:/folder/file` inside the programs, everything else is relative, and characters that Windows forbids in names are stored as others. Signals are named events. `tests/integration/system.py` has the same for the tests.
- Never build inside the source folders. Use a sanitizer build when testing changes to C code.
- The version of all programs is that of `project()` in `CMakeLists.txt`.
- `cmake/WiredConfig.cmake` generates `config.h`; `cmake/WiredBundle.cmake` compiles xibs and assembles localised resources. The libwired features (`WI_SSL`, `WI_RSA`, `WI_P7`, `WI_PTHREADS`, ...) are set in `libwired/CMakeLists.txt`.
- A libwired test is any `void wi_test_*(void)` function declared with `WI_TEST_EXPORT` in `libwired/test/tests/*.c`; the test list is generated.
- `tests/integration/test_recordings.py` compares what clients of Wired 1.1 receive byte by byte with `fixtures/recordings`; how to record again is at its top. `test_first_version.py` does the same for the first clients of Wired 1.2.
- `tests/integration` starts real daemons in temporary folders on free ports. With `--tagged` (`integration-tagged` in ctest) every command after the login has a tag, in an extended session; `client.py` turns the results into the replies of Wired 1.1. Tests of extensions use `ExtensionsTestCase`. `tests/client/uidriver.m` is injected into the Mac client, opens every window and saves an image of each.
- What the tests of both Swift apps need is in `tests/swift`. Those of the server app use temporary data folders, free ports and their own launch agents.
- libwired is linked into WiredNetworking only. Linking it into the client as well would duplicate its global state.
- An ordinary build is only for the architecture of the machine. Releases are universal, see `scripts/package.sh`; `-DCMAKE_OSX_ARCHITECTURES=x86_64` needs an OpenSSL from `scripts/build-dependencies.sh`. `arch -x86_64 env ctest ...` runs the tests with Rosetta.
- `BOOL` is a `signed char` on Intel: a pointer, a count or a masked flag that is assigned to it can become `NO`. Compare it first.
- Objective-C uses manual retain/release (`-fno-objc-arc`).
- TLS 1.2 is the minimum. Only the servers can accept TLS 1.0 and 1.1, from clients that offer nothing newer, if `legacy tls` is on (off by default). Compatibility with old clients must never weaken the encryption of others.

### Running the server

`wired -D -d <root> -f <config>` stays in the foreground and logs to stderr; `-t` only checks the config. Default config path is `etc/wired.conf`, relative to the root. Signals: HUP reloads the config, USR1 registers with trackers, USR2 rebuilds the file index. `wiredctl` wraps this for installed servers.

## Architecture

### libwired: an object system in C

- CoreFoundation-like: each type starts with a `wi_runtime_base_t` and registers a `wi_runtime_class_t` (dealloc, copy, is_equal, description, hash). Objects are reference counted with `wi_retain` / `wi_release`.
- Creation is two-step, `wi_foo_init(wi_foo_alloc())`, and returns an owned object. Convenience constructors such as `wi_string_with_format()` return autoreleased ones.
- Autorelease needs a pool per thread. Every thread function creates a `wi_pool_t`, and long loops must call `wi_pool_drain()`.
- Mutable variants share the init functions: `wi_array_init(wi_mutable_array_alloc())`. Mutators are named `wi_mutable_*`.
- `WI_STR("...")` makes constant strings. Format strings support `%@` (object) and `%m` (last libwired error).
- Collections carry their own locks; shared ones are wrapped explicitly in `wi_array_rdlock` / `wrlock` / `unlock`.

### Wired 1.x protocol

Text over TLS. Client to server is `COMMAND arg<FS>arg<EOT>`, server to client is `NNN arg<FS>arg<EOT>` with a three-digit code. Separators: EOT `\4`, FS `\34`, GS `\35`, RS `\36`. Port 2000 is control, 2001 (control + 1) transfers, 2002 the tracker.

The protocol is defined separately in each program, so a protocol change touches several places:

- server: the `wd_commands[]` table in `wired/wired/commands.c` (name, minimum user state, minimum argument count, whether it resets idle, handler), with replies through `wd_reply` / `wd_broadcast` in `server.c`
- GUI client: command names in `WiredClient/WCConnection.h`, reply codes in the `link:receivedMessage:arguments:` switch in `WCServerConnection.m`
- terminal client: `wire/wire/commands.c`
- tracker: `trackerd/trackerd/commands.c`

The binary/XML **P7** protocol (`libwired/libwired/p7`, `WIP7*` classes) belongs to Wired 2.0. The 1.x programs here do not use it.

### Server (`wired`)

- `main.c` initialises the subsystems, reads the config, binds sockets, drops privileges, starts the threads and then handles signals on the main thread.
- One listen thread each for control and transfer sockets, and one thread per connection. Handlers find their user via thread-local `wd_users_user_for_thread()`.
- A session is a plain one, for Wired 1.1, or an extended one after `CLIENT` with an extension (`extensions.c`). A new capability is a line in `wd_capabilities[]` with a bit of its own in `wd_features_t`. Nothing new may ever reach a plain session.
- Everything that is sent is a `wd_message_t` (`messages.c`), which becomes a string for each kind of session: with the attributes, addresses and cleaned texts that it may have. `wd_reply`, `wd_sreply` and `wd_broadcast` are for messages that are the same for all; their `_message` variants are for the others.
- The guard: `protocol.c` lists all messages of Wired 1.1 with their number of fields. If a plain session would get anything else, a build without `NDEBUG` (Debug, the default) logs it and aborts, so that the tests fail; a release build logs it and drops the message. Never add something new to this list.
- In a tagged command, `wd_reply` with an error only sets the result (`wd_command_fail()`), and `wd_parse_command` sends the 211. A handler that ignores a command without a reply must call `wd_command_fail()` as well. `wd_command_result()` takes attributes for the 211. The kinds of arguments in `wd_commands[]` say what extended sessions may send.
- A transfer starts on the control connection (`GET` / `PUT`), is queued, and is then claimed on the transfer port with `TRANSFER <hash>` from the same IPv4 address or the same /64 network of IPv6 addresses (`wd_connections_client_for_ip()`, which limits and bans use as well).
- State is flat files under the server root: `users`, `groups`, `news`, `banlist`, `etc/wired.conf`, `etc/certificate.pem` (created once, never overwritten). Clients send a SHA-1 of the password; `users` stores a salted PBKDF2 hash of that (`passwords.c`). File type and comments are stored in a `.wired/` folder inside each directory.
- `users` and `groups` end with named fields: `id=`, the identity that the server gives to each account (`identities.c`), and `rights=` (`rights.c`). Version 1.4.2 drops them from lines that it changes, so the database has a copy.
- `database` is SQLite, used only in `store-sqlite*.c` behind `store.h`: identities, the stored chat (`history.c`), boards with topics and replies (`boards.c`), codes (`registration.c`), messages to the administrators (`pages.c`) and read markers. It may fail at any time; the server must work without it. A change of the tables is a new entry in `wd_store_changes[]` with the next `WD_STORE_VERSION`, never a change of an old one. Nothing may hold its lock for long: delete large amounts in parts, with `WD_STORE_PAUSE` in between.
- While a board is linked to the news (`news.c`), its topics are the original, and the file `news` is written from them. Changes of the file by others are taken over.
- `maintenance.c` has the commands `backup-database`, `restore-database` and `restore-accounts`, which run in place of the server, also beside one that runs.
- Lock order: reload, account files (folder, users, groups), publishing (`wd_server_lock_publishing()`), store, output.
- A config setting consists of a field in `settings.h`, an entry in the `wd_wi_settings_spec` table in `settings.c`, and documentation in `wired.conf.in` and `man/wired.conf.5`.

`trackerd` has the same structure, plus UDP for server updates.

### The original client (`WiredClient`)

- `WCLink` owns the socket and its reader thread and sends commands. `WCServerConnection` is its delegate, one per server.
- `WCServerConnection` turns each reply code into a named notification on its own private `NSNotificationCenter`, with the fields under `WCArgumentsKey`. Feature windows (`WCChat`, `WCNews`, `WCFiles`, ...) derive from `WCConnectionController` and observe server events on that connection; the default centre carries only app-wide events such as preference changes.
- Until 1.4.1 it was called "Wired Client". Its bundle identifier, folders in Application Support and file types keep the old name, so that existing settings, bookmarks and passwords are found.
- Manual retain/release throughout, no ARC. Interfaces are localised nibs in five languages (English, German, French, Italian, Japanese).

### The new client (`WiredMac`)

- The bundle identifier is `com.zanka.WiredMac`, because `com.zanka.WiredClient` belongs to the original client, whose settings it can import. Both open `wired://` links. Until 2.0 beta 3 it was called "Wired Client". Both clients are called Wired Classic now, so texts about the import say which one is meant.
- CMake builds Swift for one architecture at a time; `scripts/package.sh` joins the two builds.
- `Link` is the connection: `Socket` wraps `WISocket` from WiredNetworking, and blocking calls run in threads of their own. `Protocol` turns bytes into `ServerMessage` values and `Command` values into text, without any state.
- `Model` holds the state in observable classes on the main actor: `AppModel` has a `Session` for each server, which handles its messages. `Views` only show the model; AppKit is wrapped where SwiftUI is not enough.
- Swift 6 with strict concurrency. Everything but the entry point in `App` is in the library `WiredMacKit`, which the tests in `Tests` use.

### Server app (`WiredServer`)

- `Model` and `Views` are the library `WiredServerKit`; the model in Objective-C beside them does the work on files and the launch agent. It shares a few views with `WiredMac` (see its `CMakeLists.txt`).
- Its texts are in `Localizable.xcstrings`, also those of the Objective-C model; `TextTests` finds missing ones.
- It does not speak the protocol: it reads and writes `wired.conf` and the account files directly, and only changes the values that were edited (`WCTextFile`, `WCConfig*`, `WCAccounts*`). Changes to those file formats in `wired` must be mirrored there. An account is recognised by its identity, not by its name.
- Until 2.0 beta 3 it was called "Wired Server". The identifiers, the label of the launch agent and the data folder keep that name, so that an update finds the settings and the running server. "Wired Server" is also still the default name of a server.
- It contains its own copy of `wired` and runs it as a launchd agent of the user (`WCLaunchAgent`). Data is in `~/Library/Application Support/Wired Server/`. SMAppService does not work here, because macOS ties it to one ad hoc signature.
- `ServerReset` replaces files with those of a new server, only by renaming, and undoes everything if it is interrupted. A file that the server newly creates has to be added there, or a reset leaves it behind.
- The app would use the real data folder and ports, so never start it in tests. `-DWIRED_SERVER_TEST=ON` builds a version with its own folder, preferences and agent label that stays off screen.
