# Wired

Wired 1.x by Zanka Software, chat, news and file sharing over TLS, brought up to date for current macOS on Apple Silicon. The original sources from 2011 are the first commit of this repository.

| Folder | Program |
|---|---|
| `WiredClient` | Mac client |
| `WiredServer` | Mac app for running a server |
| `wired` | Server daemon |
| `trackerd` | Tracker daemon |
| `wire` | Terminal client |
| `libwired`, `WiredAdditions` | Shared C library and Objective-C frameworks |

## Building

Requires macOS 14 or later, Xcode and these Homebrew packages:

```sh
brew install cmake ninja openssl@3
cmake -G Ninja -S . -B build
ninja -C build
ctest --test-dir build --output-on-failure
```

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

The programs log to the journal (`journalctl -u wired`), and `systemctl reload wired` reads the configuration again. Use `systemctl` to start and stop them; the other commands of `wiredctl` and `trackerdctl` work too, such as `sudo -u wired wiredctl status`.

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

Everything that needs a backup is in `/var/lib/wired` and `/var/lib/trackerd`. That includes `etc/certificate.pem` with the private key, so keep the copies private. Comments and types of files are in hidden folders named `.wired`, which must be copied along.

### File names

File names are case-sensitive on Linux, and two names that look the same but are composed differently in Unicode are two files. Zeroconf (Bonjour) is only available on macOS.

## Releases

```sh
scripts/build-dependencies.sh deps                 # OpenSSL for macOS 14
scripts/package.sh 1.4 deps build-release dist     # build, test and zip
```

The products are signed ad hoc and not notarized.

Pushing a version tag such as `v1.4` does the same on GitHub and publishes the zip files as a release (`.github/workflows/release.yml`). A tag with a hyphen, such as `v1.4-rc1`, makes a prerelease. Mac build time is limited while the repository is private, so nothing runs on ordinary pushes.

## Compatibility

Protocol, ports and file formats are those of Wired 1.x. Connections need TLS 1.2 or later, so original clients and servers that only support older versions cannot connect. The server stores passwords as salted hashes, which original servers cannot read.
