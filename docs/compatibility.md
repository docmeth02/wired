# Versions and compatibility

[← Back to the README](../README.md)

## Which version is which

The whole project is called Wired Classic, and so are its releases.

| Release | Client in it | Needs |
|---|---|---|
| **Wired Classic 2.0**, in beta | Wired Client, the new one | macOS 14 |
| **Wired Classic**, versions 1.4.x | Wired Classic, the original one | macOS 12 |

Both come with Wired Server, and there are command line programs for macOS and Linux.

**This is not the other Wired 2.0.** There are separate programs called Wired 2.0 and 2.5, with a completely different protocol. They can't connect to these ones. Everything here speaks the simple protocol of Wired 1.x, whatever the version number says.

## From Wired Classic to Wired Client

- You can have both installed at the same time.
- When you start Wired Client for the first time, it offers to import your settings, bookmarks, trackers and passwords. The originals stay as they are. macOS may ask you once for each saved password.
- Both open `wired://` links. Once you have started Wired Client, they open there.

## Updating Wired Server

Wired Server 2.0 takes over the settings, accounts and files of version 1.4 as they are. If your Mac has an older macOS than 14, stay with 1.4.x.

## What works together

| | Servers from this project | Original servers from 2011 |
|---|---|---|
| **Wired Client** and **Wired Classic** | Yes | No |
| **Original clients** from 2011 | Only if you [allow it](#letting-old-clients-connect) | Yes |

The reason is the encryption. The original programs only know TLS 1.0, which is outdated. The ones here need TLS 1.2 or later.

Passwords are stored as salted hashes. An original server can't read them, so there is no way back to one with the same accounts.

## Letting old clients connect

`legacy tls = yes` in `wired.conf` lets the original clients connect to a server, and in `trackerd.conf` original clients and servers to a tracker. It is off by default. Newer clients get the same encryption with and without it.

**Somebody between client and server can steal the logins of old clients**, because TLS 1.0 is outdated and these clients don't check the certificate. That includes the logins of administrators, and whoever has one of these controls the server. So only use it for people who really can't use a newer client, and never log in as an administrator that way.

| Installation | How to switch it on |
|---|---|
| Wired Server.app | "Let old clients connect" on the page "System" |
| Linux | Change or add the line in `/var/lib/wired/etc/wired.conf` and `/var/lib/trackerd/etc/trackerd.conf`, then `sudo systemctl reload wired trackerd` |
| Docker | Put the line `LEGACY_TLS=yes` into the file `.env` next to `compose.yaml`, then `docker compose up -d` |

With Docker, `LEGACY_TLS` sets the line in both configs at each start. **To switch it off again, change it to `LEGACY_TLS=no`**: if you only remove the line from `.env`, the configs stay as they are, with old clients allowed.

The log names each login with an old version, also whether the account can administer the server, so that you can see if anybody still needs the setting:

```sh
journalctl -u wired | grep outdated       # or: docker compose logs wired | grep outdated
```
