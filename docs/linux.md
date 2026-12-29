# Server and tracker on Linux

[← Back to the README](../README.md)

The server, the tracker and the terminal client run on Linux too. I develop and test on Debian 13. OpenSSL and the other libraries come from your distribution, so its security updates cover Wired Classic as well.

If you just want a running server, [Docker](docker.md) is the easier way.

## Install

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

The programs end up in `/usr/local`, the data of the server in `/var/lib/wired` and that of the tracker in `/var/lib/trackerd`. Each runs as a user of its own, `wired` and `trackerd`.

## First start

```sh
sudo -u wired wired-setup server          # prints the password of the account "admin"
sudo -u wired editor /var/lib/wired/etc/wired.conf
sudo systemctl enable --now wired

sudo -u trackerd wired-setup tracker      # only for a tracker
sudo -u trackerd editor /var/lib/trackerd/etc/trackerd.conf
sudo systemctl enable --now trackerd
```

Don't worry about running `wired-setup` twice, it never changes files that exist. There is no `guest` account at first, because it lets anyone in without a password. If you want guests, create an account with that name in a client.

A new server has the groups [Members and Moderators](wired-2.1.md#letting-people-create-accounts), and `admin` can create invitation codes for new members at once.

The programs log to the journal (`journalctl -u wired`), and `systemctl reload wired` reads the configuration again. Use `systemctl` to start and stop them; the other commands of `wiredctl` and `trackerdctl` work too, such as `sudo -u wired wiredctl status`. Always run them as the user of the service. The server can't read a certificate that root created, for example.

The services can only write to their data folder. If `files` is in another place, allow it with `sudo systemctl edit wired`:

```ini
[Service]
ReadWritePaths=/srv/wired
```

## Ports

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

## Update and backup

```sh
git pull
ninja -C build
sudo cmake --install build
sudo systemctl daemon-reload
sudo systemctl restart wired trackerd
```

Everything that needs a backup is in `/var/lib/wired` and `/var/lib/trackerd`. That includes `etc/certificate.pem` with the private key, so keep the copies private. Comments and types of files are in hidden folders named `.wired`, which must be copied along.

From 2.1 on there is a [database](wired-2.1.md#backup-of-the-database) as well. Stop the server before you copy the folder, or it can be damaged in the copy. To back up only the database, the server can keep running:

```sh
sudo -u wired wiredctl backup-database /var/lib/wired/copy
```

The pictures are in the folder `pictures`, which you can copy after that. You may also find a folder [`pictures.old`](wired-2.1.md#backup-of-the-database), which you don't need to copy.

If you restore the whole folder, run `sudo -u wired wiredctl restore-database` once before you start the server.

## Resetting accounts or the whole server

Nobody can log in as administrator any more, or the rights are mixed up? Move the accounts and groups away and let `wired-setup` create new ones. It prints the new password of `admin`:

```sh
sudo systemctl stop wired
sudo -u wired sh -c 'cd /var/lib/wired && umask 077 && to="replaced/$(date +%Y-%m-%d-%H%M%S)" && mkdir -p "$to" && mv users groups "$to"'
sudo -u wired wired-setup server
sudo -u wired wiredctl restore-accounts admin group:Members group:Moderators
```

The last command lists what it changes and asks first. Then start the server:

```sh
sudo systemctl start wired
```

The old files are in `/var/lib/wired/replaced`, in a folder with the date. If `wired.conf` doesn't have the line `new accounts group = Members`, there are no new groups.

To the server, these are new accounts, even if they have the same names. With `restore-accounts`, `admin` can still edit what the old `admin` has written, and boards that were closed for a group stay closed. The command also brings back the old [rights with a name](wired-2.1.md#letting-people-create-accounts), such as "manage-boards", so check them in a client afterwards. If you create the account `guest` again, do the same with `guest`, or it can read boards that you had closed for it. This works for 90 days.

To start all over, move everything but the shared files and the certificate away:

```sh
sudo systemctl stop wired
sudo -u wired sh -c 'cd /var/lib/wired && umask 077 && to="replaced/$(date +%Y-%m-%d-%H%M%S)" && mkdir -p "$to" && for name in database database-wal database-shm database-journal database.old pictures pictures.old news news.original news.authors banlist users groups etc/wired.conf; do [ ! -e "$name" ] || mv "$name" "$to" || exit; done'
sudo -u wired wired-setup server
sudo systemctl start wired
```

If the second command shows an error, don't go on before you have moved the other files as well. The shared files stay as they are. If `files` was in another place, set it again before you start the server. The new server doesn't use a folder `Attachments` of the old one, and never changes it. If you want public pictures among the files again, rename that folder or set another name with `attachments folder`.

## A reset on the Mac was interrupted

If you copied the data folder from a Mac, the server may refuse to start because "a reset of this server was interrupted". Wired Classic Server on the Mac puts the old files back when you open it, so do that and copy the folder again. If you no longer have the Mac, this does the same:

```sh
sudo systemctl stop wired
sudo -u wired sh -c 'cd /var/lib/wired && for from in "Replaced Files"/*.unfinished; do [ -d "$from" ] && mkdir -p "$from/unused" || exit; for path in "$from"/*; do name="${path##*/}"; grep -qF "<string>$name</string>" "$from/Moved Files.plist" || continue; case "$name" in wired.conf*) to=etc ;; *) to=. ;; esac; [ ! -e "$to/$name" ] || mv "$to/$name" "$from/unused/" || exit; mv "$path" "$to/" || exit; done; mv "$from" "${from%.unfinished}" || exit; done'
sudo systemctl start wired
```

It is for a data folder in which all files have their usual names and places. For others, see `Moved Files.plist` in the folder: the man page `wired(8)` explains it. What was in the place of the old files is in `unused` in the same folder, and new files that were never used have names that end with `.new`. You can delete both.

## File names

File names are case-sensitive on Linux, and two names that look the same can still be two files if their accents are stored differently.

## What is missing

Bonjour only works on macOS, so clients don't find a Linux server in the local network by themselves.
