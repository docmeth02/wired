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

## File names

File names are case-sensitive on Linux, and two names that look the same can still be two files if their accents are stored differently.

## What is missing

Bonjour only works on macOS, so clients don't find a Linux server in the local network by themselves.
