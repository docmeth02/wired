# Docker

[← Back to the README](../README.md)

The quickest way to your own server. You get the server and a public tracker next to it.

You need a Linux host, arm64 or x86-64, with Docker Engine 25 or later and the Compose plugin (`docker-compose-plugin` in the repository of Docker). The images are ready-made, so `compose.yaml` is the only file you need:

```sh
mkdir wired && cd wired
curl -fO https://raw.githubusercontent.com/docmeth02/wired/main/compose.yaml
docker compose up -d
docker compose logs wired | grep password
```

The first start creates the configuration, a certificate and the account `admin` with a random password, which is printed to the log only that once. Write it down, log in and change it in the client. Guests can chat, read the news and download, nothing else.

From 2.1 on, a new server also has the groups [Members and Moderators](wired-2.1.md#letting-people-create-accounts). As `admin` you can create invitation codes at once, and whoever uses one becomes a member. Without a code, nobody can create an account.

**Keep the name of the folder.** Compose names the volumes with your data after it, `wired_wired` and `wired_trackerd` in a folder `wired`. In a folder with another name it would start with new, empty volumes. If you have to rename the folder, put `COMPOSE_PROJECT_NAME=` with the old name into a file `.env` next to `compose.yaml`.

The server and the tracker use the network of the host. Open these ports in the firewall:

| Port | What |
|---|---|
| TCP 2000 | server |
| TCP 2001 | file transfers |
| TCP and UDP 2002 | tracker |

The server registers with the tracker next to it, `wiredtracker://your.host/`, at the first IPv4 address of the host, or the first IPv6 address if it has no IPv4, and that is the address the tracker lists. If it is a private one, as behind the NAT of some providers, replace the address in the `tracker` line of the config with the public name of the host. Without a tracker, remove the service `trackerd` and `depends_on` from `compose.yaml` and set `register = no`.

## IPv6

IPv4 and IPv6 both just work, on hosts with either or both. A few things are good to know:

- To be reachable over both, give a DNS name an A and an AAAA record and set `url = wired://your.host/` in the config. Without `url` the tracker lists the one address that the server registers from. Clients try the addresses of a name, up to eight.
- An IPv6 address with a port is written in brackets: `[2001:db8::1]:2010`, `wired://[2001:db8::1]:2010/`.
- A device can use any address of its /64 network and changes it by itself, so that bans, the limits on logins and connections, and the check of transfers apply to the whole network. In `banlist`, `2001:db8:1:2::/64` or `2001:db8:1::/48` ban a network.
- If the server should only listen on some addresses, set `address`, once for each of them.

## Configuration

Everything is in the volume `wired`, mounted at `/data`; the config is `/data/etc/wired.conf`. For example, to change name and description:

```sh
docker compose exec -T wired sed -i -e 's/^name = .*/name = My Server/' -e 's/^description = .*/description = Files and chat/' etc/wired.conf < /dev/null
docker compose kill -s HUP wired
```

HUP reloads the config; a changed port needs `docker compose restart`. The settings of the tracker are in `/data/etc/trackerd.conf` of the service `trackerd`.

## Invitation codes on an older server

An update to 2.1 doesn't change your groups or your config, so nobody can create an account or a code at first. This adds the group "Members" of a new server, unless you already have a group with that name, and uses it for new accounts:

```sh
docker compose exec -T wired sh -c 'grep -q "^Members:" groups || (echo; grep "^Members:" /usr/local/share/wired/groups) >> groups' < /dev/null
docker compose exec -T wired sed -i -e '$a new accounts group = Members' -e '/^#\?new accounts group *=/d' etc/wired.conf < /dev/null
docker compose kill -s HUP wired
```

For moderators, do the same with "Moderators" in the first command, and put people into the group in a client. To use a group of your own for new accounts, skip the first command and write its name into the second.

## Files

Add files and folders through `tar`, so that they belong to the user of the server (`docker compose cp` keeps the owner on your side, and the server may not be able to read them):

```sh
tar -C ~/music -cf - . | docker compose exec -T wired tar -xf - -C /data/files
docker compose kill -s USR2 wired      # index them for searches now rather than within an hour
```

To serve a folder of the host instead, give it to user 1000 (`sudo chown -R 1000:1000 /srv/wired/files`) and uncomment its line in `compose.yaml`. `Uploads` and `Drop Box` are only created in it on the first start.

## Building from source

This also needs the Buildx plugin (`docker-buildx-plugin`):

```sh
git clone https://github.com/docmeth02/wired.git && cd wired
docker compose up -d --build
```

The images you build have the names of the ready-made ones and take their place, until you run `docker compose pull`. That fetches the published version, even if it is older than yours. To rule that out, give your images a version of their own in the file `.env` next to `compose.yaml` before you build:

```sh
WIRED_VERSION=local
```

`docker compose pull` then ends with an error and changes nothing.

## Updates

```sh
docker compose pull
docker compose up -d
```

An update keeps the volumes as they are. Do it now and then even if there is no new version of Wired Classic: I build the images again from time to time to get the security updates of Debian.

If you build from source:

```sh
git pull
docker compose build --pull --no-cache   # also fetches the security updates of Debian
docker compose up -d
```

## Choosing a version

Without a setting you get the newest finished version. To get another one, name it in the file `.env` next to `compose.yaml` and run the two commands of an update:

```sh
WIRED_VERSION=beta
```

| Value | What you get |
|---|---|
| `latest` | The newest finished version |
| `beta` | The newest beta or release candidate |
| `1.4` | The newest 1.4.x |
| `1.4.2`, `2.0-rc1` | Exactly this version. 1.4.2 is the first with ready-made images |

Make a backup before you go back to an older version.

From 2.1 back to 1.4.2 or 2.0-beta1, the boards and the stored chat are not visible, but nothing is lost. Accounts that you change there lose what 2.1 knows about them, also what you had denied them. When you return to 2.1, put it back before the server starts:

```sh
docker compose stop wired
docker compose run --rm --no-deps wired restore-accounts
```

It lists what it changes and asks first. Then start the server:

```sh
docker compose up -d
```

Accounts that got another password there are only put back if you name them, as in `restore-accounts anna`.

[Going back to an older version](wired-2.1.md#going-back-to-an-older-version) has the details.

## Logs

`docker compose logs -f` shows them. They are rotated, so they don't fill your disk.

## Backup

A backup holds the accounts, their password hashes and the private key of the certificate, so keep it safe:

```sh
docker compose stop wired
docker compose run --rm --no-deps -T --entrypoint tar wired czf - -C /data . < /dev/null > wired-backup.tar.gz
docker compose start wired
```

To restore it into a new volume (`down -v` deletes the volumes of both services):

```sh
docker compose down -v
docker compose create
docker compose run --rm --no-deps -T --entrypoint tar wired xzf - -C /data < wired-backup.tar.gz
docker compose up -d
```

From 2.1 on, run this before the last command, so that clients notice that the [database](wired-2.1.md#backup-of-the-database) is an older one:

```sh
docker compose run --rm --no-deps wired restore-database
```

From 2.1 on, you can also back up only the database while the server is running:

```sh
docker compose exec -T wired wired backup-database copy < /dev/null
docker compose cp wired:/data/copy wired-database
docker compose exec wired rm copy
```

The pictures are not in it. The backup of the whole volume above has both. If you put an older database back, the server moves pictures that it doesn't know to [`pictures.old`](wired-2.1.md#backup-of-the-database).

And to put it back:

```sh
docker compose stop wired
docker compose run --rm --no-deps -T --entrypoint sh wired -c 'umask 077; cat > /data/copy' < wired-database
docker compose run --rm --no-deps wired restore-database copy < /dev/null
docker compose start wired
docker compose exec wired rm copy database.old
```

The tracker has its own certificate in the volume `trackerd`; the same commands with `trackerd` for `wired` save it.

## Locked out by a ban

A temporary ban applies to everybody with the same address, also to you. If you can't log in any more to lift it, restart the server. From 2.1 on, bans survive that, so lift them first:

```sh
docker compose exec -T wired wired lift-bans < /dev/null
docker compose restart wired
```

This lifts all temporary bans. What is in the file `banlist` stays.

## Resetting accounts or the whole server

Nobody can log in as administrator any more, or the rights are mixed up? Move the accounts and groups away, and the server creates new ones when it starts:

```sh
docker compose stop wired
docker compose run --rm --no-deps -T --entrypoint sh wired -c 'umask 077; to="replaced/$(date +%Y-%m-%d-%H%M%S)"; mkdir -p "$to" && mv users groups "$to"' < /dev/null
docker compose start wired && sleep 5
docker compose logs wired | grep "Created the account" | tail -n 1
```

The last command shows the new password of `admin`. The old files are in `/data/replaced`, in a folder with the date. If `wired.conf` doesn't have the line `new accounts group = Members`, there are no new groups.

**There is an account `guest` again, even if you had removed it.** It lets anybody log in without a password and download the shared files. If you don't want that, remove it:

```sh
docker compose exec -T wired sed -i '/^guest:/d' users < /dev/null
docker compose kill -s HUP wired
```

If your server is older than 2.1, you are done. From 2.1 on, these are new accounts to the server, even if they have the same names. **Boards that you had closed for `guest` or a group are open to them until you do this**, and `admin` can't edit what the old `admin` has written:

```sh
docker compose stop wired
docker compose run --rm --no-deps wired restore-accounts admin guest group:Members group:Moderators
```

It lists what it changes and asks first. Then start the server:

```sh
docker compose start wired
```

Leave out `guest` if you have removed it. The command also brings back the old [rights with a name](wired-2.1.md#letting-people-create-accounts), such as "manage-boards", so check them in a client afterwards. This works for 90 days.

To start all over, move everything but the shared files and the certificate away, and look for the new password and at `guest` as above:

```sh
docker compose stop wired
docker compose run --rm --no-deps -T --entrypoint sh wired -c 'umask 077; to="replaced/$(date +%Y-%m-%d-%H%M%S)"; mkdir -p "$to" && for name in database database-wal database-shm database-journal database.old pictures pictures.old news news.original news.authors banlist users groups etc/wired.conf; do [ ! -e "$name" ] || mv "$name" "$to" || exit; done' < /dev/null
docker compose start wired
```

If the second command shows an error, don't start the server before you have moved the other files as well. The shared files stay as they are. The new server doesn't use a folder `Attachments` of the old one, and never changes it. If you want public pictures among the files again, rename that folder or set another name with `attachments folder`.

## A reset on the Mac was interrupted

If you copied the data folder from a Mac, the server may refuse to start because "a reset of this server was interrupted". Wired Classic Server on the Mac puts the old files back when you open it, so do that and copy the folder again. If you no longer have the Mac, this does the same:

```sh
docker compose stop wired
docker compose run --rm --no-deps -T --entrypoint sh wired -c 'for from in "Replaced Files"/*.unfinished; do [ -d "$from" ] && mkdir -p "$from/unused" || exit; for path in "$from"/*; do name="${path##*/}"; grep -qF "<string>$name</string>" "$from/Moved Files.plist" || continue; case "$name" in wired.conf*) to=etc ;; *) to=. ;; esac; [ ! -e "$to/$name" ] || mv "$to/$name" "$from/unused/" || exit; mv "$path" "$to/" || exit; done; mv "$from" "${from%.unfinished}" || exit; done' < /dev/null
docker compose start wired
```

It is for a data folder in which all files have their usual names and places. For others, see `Moved Files.plist` in the folder: the man page `wired(8)` explains it. What was in the place of the old files is in `unused` in the same folder, and new files that were never used have names that end with `.new`. You can delete both.

## Bridge networking

`compose.yaml` shows how to publish ports instead of using the network of the host. Depending on the Docker setup (rootless, Docker Desktop) the server then sees one address for all clients, so that limits on logins and connections, and what is in `banlist`, hit everyone. Users who ban somebody with the same address as their own only disconnect them, so nobody locks everybody out by this. The same happens to all clients with IPv6 as long as the network of the project has none, which is the default; `networks: {default: {enable_ipv6: true}}` in `compose.yaml`, without `network_mode: bridge`, changes that. The server also can't list itself in its own tracker: set `register = no`, or name another tracker.

**Docker opens published ports in the firewall of the host by itself**, past rules of `ufw` and the like. Publish only what everybody may reach, or bind a port to one address, as in `"127.0.0.1:2000:2000"`.

`docker/test.sh` builds the images and tests them in a project of its own, on the ports 12000 to 12002.
