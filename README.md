# Wired Classic

Chat, news and file sharing on servers that people run themselves, over TLS. This is Wired 1.x by Zanka Software, brought up to date for current Macs and Linux. The original sources from 2011 are the first commit of this repository.

The version numbers are those of this project: its versions 2.x still speak the simple protocol of Wired 1.x. They can't connect to the separate programs Wired 2.0 and 2.5, which have a different protocol.

<picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/chat-dark.png"><img src="screenshots/chat-light.png" alt="The chat of a server in Wired Client, with the pages of two servers in the sidebar"></picture>

| | |
|---|---|
| <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/files-dark.png"><img src="screenshots/files-light.png" alt="The files of a server in columns, with the details of one"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/transfers-dark.png"><img src="screenshots/transfers-light.png" alt="A running, a queued and three finished downloads"></picture> |
| **Files** in lists or columns, with previews and comments | **Transfers** that wait in a queue and continue where they stopped |
| <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/tracker-dark.png"><img src="screenshots/tracker-light.png" alt="The servers that a tracker lists"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="screenshots/server-accounts-dark.png"><img src="screenshots/server-accounts-light.png" alt="The accounts in Wired Server, with the privileges of one"></picture> |
| **Trackers** to find other servers | **Wired Server**, to run a server on a Mac |

## Download

All versions are on the page [Releases](https://github.com/docmeth02/wired/releases). The apps run on Apple Silicon and Intel.

| | Needs | Version |
|---|---|---|
| **Wired Client** and **Wired Server** | macOS 14 | Wired Classic 2.0, now in beta |
| **Wired Classic**, the original client that gave the project its name, and its server app | macOS 12 | 1.4.x |
| Server and tracker for Linux | Docker, or build them yourself | see [Docker](#docker) and [Linux](#server-and-tracker-on-linux) |

The programs for the Mac are notarized. If macOS still refuses to open a new release, because Apple has not checked it yet, allow it in System Settings, Privacy & Security. [Compatibility](#compatibility) tells what works together.

## What is in this repository

| Folder | Program |
|---|---|
| `WiredMac` | Wired Client, the Mac client. It needs macOS 14 |
| `WiredClient` | Wired Classic, the original Mac client. It gets security and other important fixes in the releases 1.4.x, but no new features |
| `WiredServer` | Wired Server, the Mac app for running a server. It needs macOS 14, like Wired Client |
| `wired` | Server daemon |
| `trackerd` | Tracker daemon |
| `wire` | Terminal client |
| `libwired`, `WiredAdditions` | Shared C library and Objective-C frameworks |

## Building

Requires Xcode and these Homebrew packages. Wired Client and Wired Server need Xcode 27, macOS 14 and CMake 3.29 or later (`-DWIRED_MAC=OFF` leaves them out):

```sh
brew install cmake ninja openssl@3
cmake -G Ninja -S . -B build
ninja -C build
ctest --test-dir build --output-on-failure
```

The other programs run on macOS 12 or later. A build runs on the kind of Mac it was made on, but only the OpenSSL of a release supports a macOS older than your own.

`cmake -G Xcode -S . -B build-xcode` creates an Xcode project instead.

`scripts/test-linux.sh` builds and tests the server, the tracker and the terminal client on Linux, in a Docker container. Add `-a amd64` for the other architecture and `-s` for sanitizers.

## Server and tracker on Linux

`wired`, `trackerd` and `wire` also run on Linux. This is developed and tested on Debian 13. OpenSSL and the other libraries come from the distribution, so its security updates apply to them as well.

### Install

```sh
sudo apt install build-essential cmake ninja-build libssl-dev libxml2-dev libsqlite3-dev zlib1g-dev \
    libedit-dev libncurses-dev libunistring-dev
cmake -G Ninja -S . -B build -DCMAKE_BUILD_TYPE=Release
ninja -C build
sudo cmake --install build
sudo systemd-sysusers
sudo systemd-tmpfiles --create wired.conf
sudo systemctl daemon-reload
```

The programs are in `/usr/local`, the data of the server in `/var/lib/wired` and that of the tracker in `/var/lib/trackerd`. Each runs as a user of its own, `wired` and `trackerd`.

### First start

```sh
sudo -u wired wired-setup server          # prints the password of the account "admin"
sudo -u wired editor /var/lib/wired/etc/wired.conf
sudo systemctl enable --now wired

sudo -u trackerd wired-setup tracker      # only for a tracker
sudo -u trackerd editor /var/lib/trackerd/etc/trackerd.conf
sudo systemctl enable --now trackerd
```

`wired-setup` never changes files that exist. It leaves out the account `guest` of the sample files, which lets anyone in without a password. To allow guests, create an account with that name in a client.

The programs log to the journal (`journalctl -u wired`), and `systemctl reload wired` reads the configuration again. Use `systemctl` to start and stop them; the other commands of `wiredctl` and `trackerdctl` work too, such as `sudo -u wired wiredctl status`. Always run them as the user of the service: a certificate that root creates, for example, can not be read by the server.

The services can only write to their data folder. If `files` is in another place, allow it with `sudo systemctl edit wired`:

```ini
[Service]
ReadWritePaths=/srv/wired
```

### Ports

| Port | For |
|---|---|
| 2000 TCP | server: chat, news and file lists |
| 2001 TCP | server: transfers, always the port after the first |
| 2002 TCP | tracker: lists of servers, and servers that register |
| 2002 UDP | tracker: updates from registered servers |

Both listen on IPv4 and IPv6, so a firewall needs the rules for both. `ufw` does this by itself:

```sh
sudo ufw allow 2000:2001/tcp
sudo ufw allow 2002                       # only for a tracker, TCP and UDP
```

With nftables, use a table of the family `inet`. Many hosting companies have another firewall in front of the machine, which needs the same ports. A server that registers with a tracker elsewhere needs to be reachable itself on its own ports.

### Update and backup

```sh
git pull
ninja -C build
sudo cmake --install build
sudo systemctl daemon-reload
sudo systemctl restart wired trackerd
```

Everything that needs a backup is in `/var/lib/wired` and `/var/lib/trackerd`. That includes `etc/certificate.pem` with the private key, so keep the copies private. Comments and types of files are in hidden folders named `.wired`, which must be copied along. From 2.1 on, stop the server before you copy the folder, or copy the [database](#backup-of-the-database) on its own.

### File names

File names are case-sensitive on Linux, and two names that look the same but are composed differently in Unicode are two files. Zeroconf (Bonjour) is only available on macOS.

## Docker

The server and a public tracker run on a Linux host, arm64 or x86-64, with Docker Engine 25 or later and the Compose plugin (`docker-compose-plugin` in the repository of Docker). With the ready-made images, `compose.yaml` is the only file you need:

```sh
mkdir wired && cd wired
curl -fO https://raw.githubusercontent.com/docmeth02/wired/main/compose.yaml
docker compose up -d
docker compose logs wired | grep password
```

The first start creates the configuration, a certificate and the account `admin` with a random password, which is printed to the log only that once. Note it, and change it in the client. Guests may chat, read news and download, nothing else.

**Keep the name of the folder.** Compose names the volumes with your data after it, `wired_wired` and `wired_trackerd` in a folder `wired`. In a folder with another name it would start with new, empty volumes. If you have to rename the folder, put `COMPOSE_PROJECT_NAME=` with the old name into a file `.env` next to `compose.yaml`.

The server and the tracker use the network of the host. Open these ports in the firewall:

| Port | What |
|---|---|
| TCP 2000 | server |
| TCP 2001 | file transfers |
| TCP and UDP 2002 | tracker |

The server registers with the tracker next to it, `wiredtracker://your.host/`, at the first IPv4 address of the host, or the first IPv6 address if it has no IPv4, and that is the address the tracker lists. If it is a private one, as behind the NAT of some providers, replace the address in the `tracker` line of the config with the public name of the host. Without a tracker, remove the service `trackerd` and `depends_on` from `compose.yaml` and set `register = no`.

### IPv6

The server and the tracker accept IPv4 and IPv6 without further settings, on hosts with either or both.

- To be reachable over both, give a DNS name an A and an AAAA record and set `url = wired://your.host/` in the config. Without `url` the tracker lists the one address that the server registers from. Clients try the addresses of a name, up to eight.
- An IPv6 address with a port is written in brackets: `[2001:db8::1]:2010`, `wired://[2001:db8::1]:2010/`.
- A device can use any address of its /64 network and changes it by itself, so that bans, the limits on logins and connections, and the check of transfers apply to the whole network. In `banlist`, `2001:db8:1:2::/64` or `2001:db8:1::/48` ban a network.
- If the server should only listen on some addresses, set `address`, once for each of them.

### Configuration

Everything is in the volume `wired`, mounted at `/data`; the config is `/data/etc/wired.conf`. For example, to change name and description:

```sh
docker compose exec wired sed -i -e 's/^name = .*/name = My Server/' -e 's/^description = .*/description = Files and chat/' etc/wired.conf
docker compose kill -s HUP wired
```

HUP reloads the config; a changed port needs `docker compose restart`. The settings of the tracker are in `/data/etc/trackerd.conf` of the service `trackerd`.

### Files

Add files and folders through `tar`, so that they belong to the user of the server (`docker compose cp` keeps the owner on your side, and the server may not be able to read them):

```sh
tar -C ~/music -cf - . | docker compose exec -T wired tar -xf - -C /data/files
docker compose kill -s USR2 wired      # index them for searches now rather than within an hour
```

To serve a folder of the host instead, give it to user 1000 (`sudo chown -R 1000:1000 /srv/wired/files`) and uncomment its line in `compose.yaml`. `Uploads` and `Drop Box` are only created in it on the first start.

### Building from source

This also needs the Buildx plugin (`docker-buildx-plugin`):

```sh
git clone https://github.com/docmeth02/wired.git && cd wired
docker compose up -d --build
```

The images you build have the names of the ready-made ones and take their place, until you run `docker compose pull`.

### Updates, logs, backup

```sh
docker compose pull
docker compose up -d
```

An update keeps the volumes as they are. Run it now and then even without a new version of Wired, as the images are built again from time to time with the security updates of Debian.

If you build from source:

```sh
git pull
docker compose build --pull --no-cache   # also fetches the security updates of Debian
docker compose up -d
```

To go back to an older version, or to stay with one, name it in `.env` and run the two commands of an update. `1.4.2` is that version, `1.4` the newest one that starts with 1.4; 1.4.2 is the first with ready-made images. Make a backup before you go back.

```sh
WIRED_VERSION=1.4.2
```

`docker compose logs -f` shows the logs, which are rotated.

A backup holds the accounts, their password hashes and the private key of the certificate, so keep it safe:

```sh
docker compose stop wired
docker compose run --rm --no-deps -T --entrypoint tar wired czf - -C /data . > wired-backup.tar.gz
docker compose start wired
```

To restore it into a new volume (`down -v` deletes the volumes of both services):

```sh
docker compose down -v
docker compose create
docker compose run --rm --no-deps -T --entrypoint tar wired xzf - -C /data < wired-backup.tar.gz
docker compose run --rm --no-deps wired restore-database      # from 2.1 on, see "Backup of the database"
docker compose up -d
```

The tracker has its own certificate in the volume `trackerd`; the same commands with `trackerd` for `wired` save it.

### Bridge networking

`compose.yaml` shows how to publish ports instead of using the network of the host. Depending on the Docker setup (rootless, Docker Desktop) the server then sees one address for all clients, so that bans and limits on logins and connections hit everyone. The same happens to all clients with IPv6 as long as the network of the project has none, which is the default; `networks: {default: {enable_ipv6: true}}` in `compose.yaml`, without `network_mode: bridge`, changes that. The server also can't list itself in its own tracker: set `register = no`, or name another tracker.

**Docker opens published ports in the firewall of the host by itself**, past rules of `ufw` and the like. Publish only what everybody may reach, or bind a port to one address, as in `"127.0.0.1:2000:2000"`.

`docker/test.sh` builds the images and tests them in a project of its own, on the ports 12000 to 12002.

## New in 2.1

**Wired Classic 2.1 is in development and not released.** Its server speaks version 1.2 of the protocol, which extends that of Wired 1.x and keeps working with every client that connects to 2.0.

The server gets message boards, a stored public chat, formatted text, accounts that users create themselves, and rights with names. All of this needs a client that knows it, which will be Wired Client 2.1. Other clients work as before and notice nothing, except that they see fewer addresses.

An update takes over everything as it is, and needs no change of `wired.conf`. Without the new lines, these defaults apply to a server that exists:

| Setting | Default | What it means for your server |
|---|---|---|
| `history time` | 7 days | **The public chat is stored**, also what users of old clients say. Tell your users, or switch it off with `0` |
| `history size` | 50 MB | Limits the stored chat. The oldest lines go first |
| `show addresses` | `no` | **Only accounts that can get info about users see the addresses of others.** `yes` shows them to everybody, as before |
| `new accounts group` | none | Nobody can create an account until you name a group |
| `new accounts` | `invite` | No effect without a group |
| `database` | `database` | A new file in the data folder with the stored chat, the boards, codes and read markers, and a copy of the rights of accounts |

`news limit` now only limits what the news show. The older posts stay on the board.

### Letting users create accounts

1. Create a group in a client, with what newcomers may do.
2. Set `new accounts group = ` and its name in `wired.conf`, and reload the configuration. In Wired Server.app, choose the group on the page "Advanced".
3. With `new accounts = invite`, which is the default, users need a code. Whoever has the right "invite" creates codes in the client, by default everybody who can create accounts. `open` lets everybody register, `off` nobody.

A code only works as long as its creator has everything that the group gives.

### Boards and the news

With the first start, the server makes a board from the news. Users of new clients can reply there, and all others see its topics as the news and post as before. A copy of the file is kept as `news.original`.

Accounts with the right "manage-boards", by default those who can edit accounts, create more boards. A board can be closed, and single accounts and groups can get access to it. Users of other clients see nothing of these. The board of the news can be read by everybody, and a new topic on it needs the privilege to post news. Whoever manages boards can also remove its link to the news; then both are independent.

### What is stored

| What | How long |
|---|---|
| Public chat, with nick and login | `history time`, at most `history size`. Users can edit and delete their own lines for 15 minutes, and accounts that can clear the news delete any |
| Topic of the public chat | until the next one |
| Boards | until somebody deletes them |
| Messages to the administrators ("page the sysop") | until one of them deletes them, at most 50 |
| Last login, identity, rights and read markers of accounts, and a check value of the password hash | as long as the account exists. If it disappears from the files without the server, 90 days longer |
| Private chats and private messages | never |

Addresses are only stored with the current topic and with what guests say. A deleted text is overwritten in the database within a minute, but not in your backups. To switch the stored chat off, set `history time = 0` and reload the configuration: this also deletes what was stored, except for the topic.

### Backup of the database

`database` is an SQLite database. A plain copy of it can be damaged while the server runs. These commands do it right:

```sh
wiredctl backup-database /path/to/copy          # also while the server runs
wiredctl restore-database /path/to/copy         # only while it is stopped
```

**After you have restored the whole data folder** from a backup, run `wiredctl restore-database` once without a file before you start the server. Clients then forget what they have read after the backup was made, and don't mistake new entries for old ones.

| Installation | How to run the commands |
|---|---|
| Linux | `sudo -u wired wiredctl …`, with a path that the user `wired` can write to, such as `/var/lib/wired/copy` |
| Docker | `docker compose exec wired wired backup-database copy`, then `docker compose cp wired:/data/copy .` and `docker compose exec wired rm copy` |
| Docker, server stopped | `docker compose run --rm --no-deps wired restore-database copy` |
| Wired Server.app | `"/Applications/Wired Server.app/Contents/MacOS/wired" -d ~/"Library/Application Support/Wired Server" …` in Terminal |

### Going back

1.4.2 and 2.0 can use all files of 2.1. The boards and the stored chat are not visible there, but the news are complete. If you come back to 2.1, posts from the meantime are taken over.

1.4.2 and the first beta of 2.0 drop the identity and the new rights of accounts and groups that are changed there. 2.1 would take these for new accounts, whose users can't edit their entries any more. So when you come back, put them back before you start the server:

```sh
wiredctl restore-accounts
```

It lists the accounts and asks. Those with another password are left out unless you name them, as the login may belong to somebody else now. This is possible for 90 days. The man page `wired(8)` has the details.

## Releases

```sh
scripts/build-dependencies.sh deps                   # OpenSSL for Apple Silicon, Intel and macOS 12
scripts/package.sh 2.0 deps build-release dist     # build, test and zip
```

The programs run on Apple Silicon and Intel. With Rosetta installed, the tests run for both. The products are signed ad hoc; see below for notarizing them.

Pushing a version tag such as `v2.0` does the same on GitHub and publishes the zip files as a release (`.github/workflows/release.yml`). A tag with a hyphen, such as `v2.0-rc1`, makes a prerelease. The version must be the one in `CMakeLists.txt`, which all programs show. Nothing runs on ordinary pushes.

The same tag also builds the Docker images for arm64 and x86-64, tests both with `docker/test.sh` and publishes them as `ghcr.io/docmeth02/wired` and `ghcr.io/docmeth02/wired-trackerd` (`.github/workflows/images.yml`). `v1.4.2` becomes `1.4.2`, `1.4` and `latest`, a prerelease such as `v2.0-beta1` only its own version, and the newest beta also `beta`. To build the images of a version again with the security updates of Debian, run the workflow "Docker images" by hand with its tag; an older version doesn't replace a newer one.

### Notarizing

Somebody with a Developer ID can sign the files of a release and have Apple notarize them, without building anything. This needs Xcode, the certificate "Developer ID Application" with its key in the keychain, and once a login for the notary service. That asks for the Apple ID, the ID of the team and an app-specific password from account.apple.com:

```sh
xcrun notarytool store-credentials wired-notary
```

Then, for each release:

```sh
gh release download v1.4.2 --repo docmeth02/wired --dir unsigned
scripts/notarize.sh 1.4.2 "Developer ID Application" wired-notary unsigned notarized
gh release upload v1.4.2 notarized/* --repo docmeth02/wired --clobber     # replaces the files of the release
```

With `-` instead of `wired-notary` the script only signs, to try the programs before they are sent to Apple.

## Compatibility

Version 2.0 has a new **Wired Client** and a new look for **Wired Server.app**, both for macOS 14 or later. Wired Server.app takes over the settings, accounts and files of version 1.4 as they are; on an older macOS, stay with 1.4.x. The original client is called **Wired Classic** since 1.4.2 and stays in the releases 1.4.x. Both clients can be installed at the same time: Wired Client offers to import the settings, bookmarks, trackers and passwords of Wired Classic when it starts for the first time, and leaves the originals as they are. macOS may ask once for each saved password. Both can open `wired://` links; once Wired Client has been started, they open there.

Protocol, ports and file formats are those of Wired 1.x. Connections need TLS 1.2 or later. The original clients and servers from 2011 and before only know TLS 1.0, so they can't connect unless you allow it, see below. The new clients can't connect to original servers. The server stores passwords as salted hashes, which original servers cannot read.

### Letting old clients connect

`legacy tls = yes` in `wired.conf` lets the original clients connect to a server, and in `trackerd.conf` original clients and servers to a tracker. It is off by default. Newer clients get the same encryption with and without it.

**Somebody between client and server can steal the logins of old clients**, because TLS 1.0 is outdated and these clients don't check the certificate. That includes the logins of administrators, and whoever has one of these controls the server. Use it only for people who can't use a newer client, and not as an administrator.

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

## License

Wired is under the BSD license, see [LICENSE](LICENSE). The ready-made programs contain OpenSSL, which is under the Apache License 2.0. The server uses the SQLite of the system, which is in the public domain.
