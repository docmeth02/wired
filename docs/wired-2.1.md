# New in Wired Classic 2.1

**2.1 is in development and not released.** Its server speaks version 1.2 of the protocol, which extends that of Wired 1.x and keeps working with every client that connects to 2.0.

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

## Letting users create accounts

1. Create a group in a client, with what newcomers may do.
2. Set `new accounts group = ` and its name in `wired.conf`, and reload the configuration. In Wired Server.app, choose the group on the page "Advanced".
3. With `new accounts = invite`, which is the default, users need a code. Whoever has the right "invite" creates codes in the client, by default everybody who can create accounts. `open` lets everybody register, `off` nobody.

A code only works as long as its creator has everything that the group gives.

## Boards and the news

With the first start, the server makes a board from the news. Users of new clients can reply there, and all others see its topics as the news and post as before. A copy of the file is kept as `news.original`.

Accounts with the right "manage-boards", by default those who can edit accounts, create more boards. A board can be closed, and single accounts and groups can get access to it. Users of other clients see nothing of these. The board of the news can be read by everybody, and a new topic on it needs the privilege to post news. Whoever manages boards can also remove its link to the news; then both are independent.

## What is stored

| What | How long |
|---|---|
| Public chat, with nick and login | `history time`, at most `history size`. Users can edit and delete their own lines for 15 minutes, and accounts that can clear the news delete any |
| Topic of the public chat | until the next one |
| Boards | until somebody deletes them |
| Messages to the administrators ("page the sysop") | until one of them deletes them, at most 50 |
| Last login, identity, rights and read markers of accounts, and a check value of the password hash | as long as the account exists. If it disappears from the files without the server, 90 days longer |
| Private chats and private messages | never |

Addresses are only stored with the current topic and with what guests say. A deleted text is overwritten in the database within a minute, but not in your backups. To switch the stored chat off, set `history time = 0` and reload the configuration: this also deletes what was stored, except for the topic.

## Backup of the database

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

### Backup of everything

Copy the whole data folder while the server is stopped, as before. To restore it with Docker, run this after you have unpacked the backup into the new volume, and before `docker compose up -d`:

```sh
docker compose run --rm --no-deps wired restore-database
```

The copies contain password hashes and what people said, so keep them private.

## Going back

1.4.2 and 2.0 can use all files of 2.1. The boards and the stored chat are not visible there, but the news are complete. If you come back to 2.1, posts from the meantime are taken over.

1.4.2 and the first beta of 2.0 drop the identity and the new rights of accounts and groups that are changed there. 2.1 would take these for new accounts, whose users can't edit their entries any more. So when you come back, put them back before you start the server:

```sh
wiredctl restore-accounts
```

It lists the accounts and asks. Those with another password are left out unless you name them, as the login may belong to somebody else now. This is possible for 90 days. The man page `wired(8)` has the details.

## SQLite

The server uses the SQLite of the system, which is in the public domain. To build it on Linux you need the package `libsqlite3-dev`.
