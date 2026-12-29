# Versions and compatibility

[← Back to the README](../README.md)

## Which version is which

The whole project is called Wired Classic, and so are its releases.

| Version | Apps in it | Needs |
|---|---|---|
| **2.1**, in beta | The same apps with [message boards, pictures, stored chat and more](wired-2.1.md) | macOS 14 |
| **2.0**, release candidate | The new Wired Classic and Wired Classic Server | macOS 14 |
| **1.4.x** | The original Wired Classic and Wired Server | macOS 12 |

There are also command line programs for macOS and Linux. The first three betas of 2.0 called the new apps Wired Client and Wired Server.

**This is not the other Wired 2.0.** There are separate programs called Wired 2.0 and 2.5, with a completely different protocol. They can't connect to these ones. Everything here speaks the simple protocol of Wired 1.x, whatever the version number says.

## Updating the Mac apps

**With macOS 12 or 13, stay with 1.4.x and don't replace your apps.** The new ones need macOS 14 and don't open on anything older. If it has already happened, download [1.4.x](https://github.com/docmeth02/wired/releases) again: your settings are still there.

### From the original Wired Classic (1.4.x)

- The new Wired Classic replaces the original one in the Applications folder, because it has the same name. To keep both, rename the original first. Versions 1.4 and 1.4.1 were still called Wired Client: these stay beside the new one until you delete them.
- When you start the new one for the first time, it offers to import your settings, bookmarks, trackers and passwords. That also works if the original is already gone. Its settings stay as they are. macOS may ask you once for each saved password.
- Both open `wired://` links. Once you have started the new one, they open there.

### From Wired Client in the first betas

Quit Wired Client, put Wired Classic into the Applications folder and move Wired Client to the Trash. Settings, bookmarks and passwords are the same ones. As long as both are there, macOS may open `wired://` links with the old one. Don't run both at the same time, because each could overwrite the settings of the other. Wired Classic tells you once if it finds the old one.

### From Wired Server

1. Quit Wired Server. The server itself keeps running.
2. Put Wired Classic Server into the Applications folder and move Wired Server to the Trash. Opened anywhere else, for example in the folder with your downloads, it may only ask you to move it, and leaves the running server alone.
3. **Open Wired Classic Server once, right away.** It takes over the server with its settings, accounts and files, tells you so if the server starts when you log in, and asks whether to restart it. Until then, such a server would look for the old app at the next login and not start.

This works with version 1.4 and with the first betas of 2.0. If the old app is still in the Applications folder, Wired Classic Server tells you so once and can show it in the Finder. When opened again, the old app takes the server back. Then delete it and open Wired Classic Server once more.

## What works together

| | Servers from this project | Original servers from 2011 |
|---|---|---|
| **Wired Classic**, the new and the original one | Yes | No |
| **Original clients** from 2011 | Only if you [allow it](#letting-old-clients-connect) | Yes |

The reason is the encryption. The original programs only know TLS 1.0, which is outdated. The ones here need TLS 1.2 or later.

Passwords are stored as salted hashes. An original server can't read them, so there is no way back to one with the same accounts.

## Letting old clients connect

`legacy tls = yes` in `wired.conf` lets the original clients connect to a server, and in `trackerd.conf` original clients and servers to a tracker. It is off by default. Newer clients get the same encryption with and without it.

**Somebody between client and server can steal the logins of old clients**, because TLS 1.0 is outdated and these clients don't check the certificate. That includes the logins of administrators, and whoever has one of these controls the server. So only use it for people who really can't use a newer client, and never log in as an administrator that way.

| Installation | How to switch it on |
|---|---|
| Wired Classic Server and Wired Server | "Let old clients connect" on the page "System" |
| Linux | Change or add the line in `/var/lib/wired/etc/wired.conf` and `/var/lib/trackerd/etc/trackerd.conf`, then `sudo systemctl reload wired trackerd` |
| Docker | Put the line `LEGACY_TLS=yes` into the file `.env` next to `compose.yaml`, then `docker compose up -d` |

With Docker, `LEGACY_TLS` sets the line in both configs at each start. **To switch it off again, change it to `LEGACY_TLS=no`**: if you only remove the line from `.env`, the configs stay as they are, with old clients allowed.

The log names each login with an old version, also whether the account can administer the server, so that you can see if anybody still needs the setting:

```sh
journalctl -u wired | grep outdated       # or: docker compose logs wired | grep outdated
```
