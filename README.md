# Wired Classic

Chat, news and file sharing on your own server. No cloud, no company in between, just you and the people you invite.

**Come say hi!** Get [Wired Classic 2.1 beta 1](https://github.com/docmeth02/wired/releases/tag/v2.1-beta1), connect to `wired.docmeth02.host` and create an account with this invitation code:

```
VVCUYVGMXAL447MB
```

A code only works once. Was somebody faster than you? Look here again later, I'll put up a new one.

This is the good old Wired 1.x by Zanka Software. The last sources were from 2011 and didn't run on anything current any more, so I brought them back: a new client and server app for the Mac, a server for Linux and Docker, and encryption that is up to date.

<picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/chat-dark.png"><img src="screenshots/chat-light.png" alt="The chat of a server in Wired Classic, with the pages of two servers in the sidebar"></picture>

## What it can do

- **Chat** in public or in private, with topics, smileys and private messages
- **News** that everybody on the server can read
- **Files** in lists or columns, with previews, comments and search
- **Transfers** that wait in a queue and continue where they stopped, also for whole folders
- **Accounts and groups** with exact privileges, so you decide who may do what
- **Trackers** to find other servers, and Bonjour for the ones in your network
- **Encrypted**, always. TLS 1.2 or later, and the client tells you when a server's certificate has changed
- **IPv6**, dark mode, and five languages: English, German, French, Italian and Japanese

| | |
|---|---|
| <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/files-dark.png"><img src="screenshots/files-light.png" alt="The files of a server in columns, with the details of one"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/transfers-dark.png"><img src="screenshots/transfers-light.png" alt="A running, a queued and three finished downloads"></picture> |
| **Files** in lists or columns, with previews and comments | **Transfers** that wait in a queue and continue where they stopped |
| <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/tracker-dark.png"><img src="screenshots/tracker-light.png" alt="The servers that a tracker lists"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/server-accounts-dark.png"><img src="screenshots/server-accounts-light.png" alt="The accounts in Wired Classic Server, with the privileges of one"></picture> |
| **Trackers** to find other servers | **Wired Classic Server**, to run a server on a Mac |

## Download

Get it from [Releases](https://github.com/docmeth02/wired/releases). The apps run on Apple Silicon and Intel.

| Version | What it is | Needs |
|---|---|---|
| **2.1**, in beta | The same apps with message boards, pictures, stored chat and profiles, see [New in 2.1](https://github.com/docmeth02/wired/blob/v2.1-beta1/docs/wired-2.1.md) | macOS 14 |
| **2.0**, release candidate | The new **Wired Classic** and **Wired Classic Server** | macOS 14 |
| **1.4.x** | The original Wired Classic and its Wired Server. They still get fixes, but no new features | macOS 12 |

**Do you have macOS 12 or 13? Then stay with 1.4.x and don't replace your apps with the new ones.** The new Wired Classic has the same name as the original, but it needs macOS 14 and doesn't open on anything older.

**Do you run a server with Wired Server?** Then open Wired Classic Server once, right after you have replaced the old app. Until you do, the server won't start when you log in.

See [Updating the Mac apps](docs/compatibility.md#updating-the-mac-apps) before you replace them.

The Mac apps are notarized. If macOS still complains about a brand-new release, allow it in System Settings, Privacy & Security.

**Not to be confused with the other Wired 2.0 and 2.5.** Those are separate programs with a completely different protocol, and they can't talk to these ones. Here, everything still speaks the simple protocol of Wired 1.x.

## Run your own server

- **On a Mac:** open Wired Classic Server, set a password for the admin and start it. That's it.
- **With Docker:** one file and two commands, see [Docker](docs/docker.md).
- **On Linux:** see [Server and tracker on Linux](docs/linux.md).

## More

| Page | What you find there |
|---|---|
| [Docker](docs/docker.md) | Setting up, updates, backup, IPv6 |
| [Linux](docs/linux.md) | Installing the server and the tracker without Docker |
| [Versions and compatibility](docs/compatibility.md) | Which version is which, what works together, letting old clients connect |
| [Building it yourself](docs/building.md) | How to build and test, and what is in which folder |
| [Making a release](docs/releases.md) | Packages, Docker images, notarizing |
| [Protocol 1.2](https://github.com/docmeth02/wired/blob/v2.1-beta1/docs/protocol/rfc4.txt) | The draft of the protocol of 2.1, for those who write a client or a server |

Found a bug or miss something? Tell me in the [issues](https://github.com/docmeth02/wired/issues).

## License

BSD, see [LICENSE](LICENSE). The ready-made programs contain OpenSSL, which is under the Apache License 2.0.
