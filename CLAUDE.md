# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

The Wired 1.x suite by Zanka Software (chat, news and file sharing over TLS): a 2011 Mercurial export of a Subversion repository, extracted from the parent `zanka-master` folder. It is not a git repository. The sources were identical to `../trunk/*` when this file was written; `../tags/` holds releases and `../branches/P7/` the unreleased Wired 2.0.

| Folder | What | Language / prefix |
|---|---|---|
| `libwired` | Base library used by everything else | C, `wi_` / `WI_` |
| `wired` | Server daemon (1.3.4, protocol 1.1) | C, `wd_` / `WD_` |
| `trackerd` | Tracker daemon (1.0.2, protocol 1.0) | C, `wt_` / `WT_` |
| `wire` | Terminal client (1.1.3) | C, `wr_` / `WR_` |
| `WiredAdditions` | WiredFoundation, WiredAppKit and WiredNetworking frameworks; wraps libwired | Obj-C, `WI` |
| `WiredClient` | Mac GUI client | Obj-C, `WC` |
| `WiredServer` | Preference pane plus installer package for `wired` | Obj-C, `WC` |
| `WiredTracker` | Installer package for `trackerd` | shell / Xcode |

## Missing nested checkouts

The projects expect their dependencies *inside* their own folder (formerly nested Subversion checkouts). Here they are siblings, so nothing except `libwired` configures or builds in place. Expected layout:

- `wired/libwired`, `trackerd/libwired`, `wire/libwired`
- `WiredAdditions/libwired`
- `WiredClient/WiredAdditions` (with its own `libwired`)
- `WiredServer/WiredAdditions` (with `libwired`) and `WiredServer/wired` (with `libwired`)
- `WiredTracker/trackerd` (with `libwired`)

Use the `libwired` from this folder. The older copies in `../tags/*/libwired` lack functions the current sources call (for example `wi_log_error` and the `wi_mutable_*` family).

## Building the C projects

Builds are in-tree (`obj/`, `run/`, `Makefile`, `config.h`), and `wired/run` and `trackerd/run` also contain checked-in default data files. Building in a copy keeps the sources clean.

```sh
# libwired, without OpenSSL: builds and passes all tests on Apple Silicon
cd libwired
./configure --build=x86_64-apple-darwin --enable-pthreads --enable-iconv \
  --enable-termcap --enable-libxml2 --enable-sqlite3 --enable-p7
make          # run/lib/libwired.a, headers in run/include/wired
make test     # builds and runs run/test

# wired / trackerd / wire: configures and builds the nested libwired too
cd wired && ./configure --enable-warnings && make
```

- `--build=...` is required on Apple Silicon: the bundled `config.guess` does not know the platform. It is only a label; the compiler still produces native code.
- `wired`, `trackerd` and `wire` require OpenSSL and **do not build against OpenSSL 3**. Configure stops at the `SSL_library_init` probe; with that bypassed (`ac_cv_lib_ssl_SSL_library_init=yes`), `libwired/libwired/net/wi-socket.c` fails because it accesses the now opaque `DH` and `EVP_PKEY` structs. `wire` additionally needs GNU readline (macOS's libedit is rejected).
- libwired features are compile-time switches (`WI_SSL`, `WI_RSA`, `WI_P7`, `WI_PTHREADS`, ...) set by the `--enable-*` flags.
- `configure` and `config.h.in` are generated from `configure.in` (autoconf/autoheader) and checked in. Shared macros for all C projects live in `libwired/config.m4`.
- `--enable-maintainer-mode` turns on header dependency tracking and automatic regeneration. Without it, changing a header does not rebuild dependent objects; run `make clean`.

### Tests

Only libwired has automated tests (`libwired/test/tests/*.c`). A test is any `void wi_test_*(void)` function declared with `WI_TEST_EXPORT`; `make test` greps those declarations into the generated `test/testlist.h` and `test/testlist.inc`.

There is no filter option. To run a single test, reduce the generated list after a first `make test`:

```sh
grep '"wi_test_set"' test/testlist.inc > x && mv x test/testlist.inc && make test
touch test/testlist.h && sleep 1 && make test    # back to the full list
```

`wired/test/transfertest` is a manual load-test client for a running server, built only in maintainer mode.

### Running the server

`run/wired -D -d <root> -f <config>` stays in the foreground and logs to stderr; `-t` only checks the config. Default config path is `etc/wired.conf`, relative to the root. Signals: HUP reloads the config, USR1 registers with trackers, USR2 rebuilds the file index. `wiredctl` wraps this for installed servers.

## Building the Mac projects

Xcode 3 era projects: gcc 4.0, 10.4/10.5 SDKs, i386/ppc architectures and PackageMaker, none of which current Xcode provides. Configurations are `Debug/Native`, `Test/Universal` and `Release/Universal`; the original build system built target `Distribution` with `Test/Universal`. The `Localization` targets regenerate `English.lproj/Localizable.strings` with `genstrings` (macros `NSLS` in the client, `WILS` in WiredAdditions). `WiredServer/install.sh` runs `sudo` and `version.pl` requires `svn`.

`xcodebuild -list` writes a `project.xcworkspace` into the `.xcodeproj`.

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
- A transfer starts on the control connection (`GET` / `PUT`), is queued, and is then claimed on the transfer port with `TRANSFER <hash>` from the same IP address.
- State is flat files under the server root: `users`, `groups`, `news`, `banlist`, `etc/wired.conf`. File type and comments are stored in a `.wired/` folder inside each directory.
- A config setting consists of a field in `settings.h`, an entry in the `wd_wi_settings_spec` table in `settings.c`, and documentation in `wired.conf.in` and `man/wired.conf.5`.

`trackerd` has the same structure, plus UDP for server updates.

### Mac client (`WiredClient`)

- `WCLink` owns the socket and its reader thread and sends commands. `WCServerConnection` is its delegate, one per server.
- `WCServerConnection` turns each reply code into a named notification on its own private `NSNotificationCenter`, with the fields under `WCArgumentsKey`. Feature windows (`WCChat`, `WCNews`, `WCFiles`, ...) derive from `WCConnectionController` and observe server events on that connection; the default centre carries only app-wide events such as preference changes.
- Manual retain/release throughout, no ARC. Interfaces are localised nibs in five languages (English, German, French, Italian, Japanese).

### Preference pane (`WiredServer`)

It does not speak the protocol: it reads and writes `wired.conf` and the account files under `/Library/Wired` directly and controls the daemon through `wiredctl`. Changes to those file formats in `wired` must therefore be mirrored in `WCConfig*` and `WCAccounts*`.
