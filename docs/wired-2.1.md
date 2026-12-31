# New in 2.1

[← Back to the README](../README.md)

**2.1 is a beta.** Before you update, stop your server and make a copy of its data folder: with Wired Classic Server, that is `~/Library/Application Support/Wired Server`. See also [Docker](docker.md#backup) and [Linux](linux.md#update-and-backup).

> **After the update, your server stores the public chat for 7 days.** That includes what people with old clients say, and their client doesn't tell them. So please tell them yourself, or [switch it off](#what-is-stored).

The server gets message boards, pictures, a public chat that you can read back, formatted text, profiles, accounts that people create themselves, and rights with names. For all of this you need a client that knows it, such as Wired Classic 2.1. Everybody else can stay with the client they have. It works as before, only the addresses of other users are hidden now.

The server speaks version 1.2 of the protocol, an extension of the one from Wired 1.x. If you write a client or a server yourself, [RFC 4](protocol/rfc4.txt) describes it. It is still a draft and can change until 2.1 is final.

## What changes on your server

You can update without touching `wired.conf`. As long as it doesn't have the new settings, these defaults apply:

| Setting | Default | What it means for you |
|---|---|---|
| `history time` | 7 days | **The public chat is stored.** `0` switches this off |
| `history size` | 50 MB | The limit for the stored chat. The oldest lines go first |
| `pictures` | `yes` | Members can send pictures with a new client. Guests only can if you give them the right "send-pictures" |
| `picture space` | 1 GB | The limit for all pictures together. The oldest ones go first, their messages stay. `0` is no limit |
| `picture size`, `message pictures` | 10 MB, 4 | The limits for a picture, and for the number of them in a message |
| `attachments`, `attachments folder` | `yes`, `Attachments` | **Pictures that everybody can see are also in a folder among your files**, so that people with old clients can download them |
| `picture folder` | `pictures` | A new folder in the data folder with all pictures |
| `connects time` | 720 hours | **Members can see who has logged in during the last 30 days**, without addresses. Switch it off with `0` |
| `events time` | 720 hours | Administrators can see what somebody did to the server or to others during the last 30 days. Switch it off with `0` |
| `show addresses` | `no` | **Only accounts that can get info about users see the addresses of others.** With `yes` everybody does, as before |
| `new accounts group` | none | Nobody can create an account until you name a group. Only new servers have one from the start |
| `new accounts` | `invite` | Does nothing without a group |
| `database` | `database` | A new file in the data folder. It holds the stored chat, the boards and what else the server has to remember |

`news limit` now only limits what the news show. Older posts stay on the board.

## Letting people create accounts

On a new server, this works right away: whoever can create accounts can make invitation codes, and newcomers get the group "Members".

| Group | What it may do |
|---|---|
| Members | Download, upload into upload folders and drop boxes, post news, and all that comes with an account with a password: boards, pictures, the stored chat and Last Connects |
| Moderators | The same, and also see the info about users with their addresses, set the topic, kick and ban users, delete what others have written, and receive messages to the sysop. Nobody can kick or ban accounts that are protected from it, such as `admin` |

They are ordinary groups. Change them, or delete them if you don't need them.

Guests on a new server can chat, read the news and the boards, and download, nothing else. This was always so with Docker. On a Mac, the account `guest` could also upload, post news and see the addresses of others until now, and it still can after an update. To change that, edit the account in Wired Classic Server or in a client. On Linux there is no `guest` account at first.

An update never adds groups or lets people register. This is how you do it on a server from before 2.1:

1. In Wired Classic Server, open the page "Advanced" and click Create “Members” Group under New Accounts, or choose a group of your own. With Docker, see [here](docker.md#invitation-codes-on-an-older-server). Otherwise create a group in a client, with everything that newcomers may do.
2. Without Wired Classic Server, write its name into `wired.conf`, as in `new accounts group = Members`, and reload the configuration.
3. By default, people need an invitation code. Whoever has the right "invite" can create codes in the client, which is everybody who can create accounts unless you change it. With `new accounts = approval`, people without a code can apply for an account. Whoever has the right "approve-accounts" decides in the client, and until then they can only come in as a guest. With `new accounts = open` nobody needs a code, and with `off` nobody can register.

A code only works as long as the person who made it has everything that the group gives.

## Chat, profiles and new files

This works for people with a new client:

- **Several lines** can go into the chat as one message. People with an old client get them one by one.
- **Replies:** you can answer a single line of the public chat.
- **Reactions:** members can put an emoji on lines in the public chat and on what is written on boards.
- **Profiles:** members can write something about themselves and add an image and links.
- **Last Connects:** members see who has logged in and when, see [below](#last-connects).
- **New files:** the client lists what has come since your last visit. Uploads are in this list at once. Files that you put into the folder yourself appear when the server renews its search index, which it does at its start and as often as `index time` says.

The rights "react", "edit-profile" and "read-connects" decide who can do this. All members have them unless you take them away.

## Boards and the news

At the first start, the server turns the news into a board. People with a new client can reply there. All others still see the news and post as before. The old file is kept as `news.original`.

You can create more boards, and so can everybody with the right "manage-boards", by default those who can edit accounts. A board can be closed, so that only the accounts and groups you choose get in, besides those who can manage boards. Old clients don't see these boards at all.

The board of the news is special: everybody can read it, and starting a topic needs the privilege to post news. If you'd rather keep the two apart, remove its link to the news.

## Last Connects

Members can see in a new client who has logged in during the last 30 days, with the time, but without an address. A profile also says when a member was here last. **Both are on by default.** This is how to change it:

- `connects time = 0` switches both off for everybody, and another number of hours keeps the logins for a shorter or longer time.
- Without the right "read-connects", an account or a group can't see either of them. Guests only can if you give it to them.
- With the right "hide-activity", an account or a group doesn't appear in the list, and its profiles don't say when somebody was here last. Nobody sees it then, not even administrators. If you take the right away, older logins and the time of the last visit show up again, but not the logins from in between. In Wired Classic Server, this is "Hidden from Activities". While they are online, everybody sees them as before.
- Members can also hide themselves in their profile.

## Pictures

Pictures can be sent in the chat, in private messages and on boards. People with an old client get a line of text instead, such as `[Picture] /Attachments/2026-12/4712-Sunset.png`, and can download the file there. **This folder is on by default, and everybody who can see your files can see the pictures in it**, guests too.

Only public pictures are in this folder: those in the public chat, and on boards that everybody can read. When you close a board, its pictures disappear from there. The server creates the folder when it starts. If you already have one with this name, the log says so, and you can choose another name with `attachments folder`. Nobody can upload or change something in the folder. People who can delete files can delete a picture there, and then it is gone for everybody.

**Stop the server before you put an older copy of your files back**, or tidy up in this folder with another program. While the server is running, a missing file in there means that somebody has deleted the picture, and the server deletes it for good. What is missing when it starts only has no file any more, and people with a new client still see the picture.

If you don't want the folder, set `attachments = no` and reload the configuration. This removes the files, and people with a new client still see the pictures. People with an old client only see their names then. If you switch it on again, only new pictures get a file.

The server only accepts PNG, JPEG, GIF, HEIC and WebP. It checks what a file is, but it doesn't look at the picture. So it can't tell what a picture shows, and doesn't remove the place where it was taken, which is up to the client.

## Changing settings from your client

With a client that knows it, you can change the most important settings of your server without going to the computer it runs on: name, description and banner, what is stored and for how long, how accounts are created, the length of bans, pictures and the limits for transfers.

- You need the right "change-settings". Members who can edit accounts and elevate privileges have it, unless you set it to 0. In Wired Classic Server, this is "Change Server Settings". Guests never have it.
- **Whoever has this right can also delete things**, for example the stored chat, by setting `history time` to `0`.
- The server changes the lines in `wired.conf`. Everything else in the file stays, with your comments. The version before is next to it as `wired.conf.previous`.
- Have you edited the file yourself? Then nobody can change settings from a client until you have reloaded the configuration, so nothing unfinished takes effect.
- Ports, folders, the certificate, trackers and everything that protects the server can only be changed in the file.
- The file has to belong to the user that the server runs as, as it does after an ordinary installation. Otherwise clients can only show the settings.
- You don't want this at all? Take away the write permission of `wired.conf`, or set the right to 0.

## Who is online, and bans

- Users who can see information about others get a page with everybody who is online and all transfers, also those that wait. Without the privilege for drop boxes, the transfers in them are left out.
- **Temporary bans now survive a restart of the server.** Until 2.0, a restart ended them.
- Everybody who can ban users can see these bans, who was banned, by whom and until when, and lift them.
- A ban applies to everybody with the same address, or the same /64 network with IPv6: a household, an office, or all users if they come through a proxy. If you ban somebody who has the same address as you, the server only disconnects them, so that you don't lock yourself out.
- **Did somebody else's ban lock you out?** Run `wiredctl lift-bans` on the computer of the server and start the server again. This lifts all temporary bans. [Backup of the database](#backup-of-the-database) shows how to run such a command on Linux and with Wired Classic Server, and [Docker](docker.md#locked-out-by-a-ban) has its own section.
- The addresses in the file `banlist` are banned for ever, as before. They are not in the list and can only be changed in the file.

## Event log

With a client that knows it, administrators can see what somebody did to the server or to others during the last 30 days: failed logins, kicks and bans, and changes to accounts, boards, files and settings. **It is on by default.** It doesn't say who logged in or what somebody downloaded or wrote.

- You need the right "read-events". Members who can edit accounts and elevate privileges have it, unless you set it to 0. In Wired Classic Server, this is "Read the Event Log". Guests never have it.
- Nobody sees more there than elsewhere. Addresses need the privilege to get info about users, and files in a drop box the privilege to open it.
- `events time` is the number of hours for which events are kept. With `0`, nothing is recorded, and what is there is deleted. This can only be changed in the file or in Wired Classic Server, so nobody can switch it off from a client.
- The number of events is limited. Somebody without an account can't push out what members did. A member who does the same thing thousands of times can push out earlier events of their own, but this flood is visible, and the log of the server has everything.
- What you change in the files `users` and `groups` yourself, or with Wired Classic Server, isn't in the list. Changed settings are, without a name.

## What is stored

| What | How long |
|---|---|
| Public chat, with nick and login | `history time`, up to `history size`. People can edit and delete their own lines for 15 minutes. Moderators can delete any line, by default these are the accounts that can clear the news |
| Topics of the public chat | The current one until there is a new one, older ones as long as the chat |
| Boards | Until somebody deletes them |
| Reactions with an emoji | As long as the entry and the account exist |
| Profiles: text, image and links | Until the member removes them |
| Logins, with time, nick and login | `connects time`. Those of members who hide aren't stored |
| Names of all files, with the time when they were found | Until the file is gone, 30 days longer if another program has removed it |
| Applications for an account, with login, text, address and the hash of the password | Until somebody decides, at most 30 days |
| Temporary bans, with the address, both logins and nicks, and the reason | Until they end or somebody lifts them |
| What somebody did to the server or to others, with both logins and nicks, the names of files, boards and settings, and old and new values of settings | `events time`, at most 40000 events of members, and 10000 of guests and people without an account |
| Messages to the administrators | Until one of them removes them, at most 90 days. Those who are online also get them as a message |
| Last login and logout, identity, rights and read markers of an account, and a check value of its password hash | As long as the account exists. If it disappears from the files without the server, 90 days longer. After that, only the random identity stays |
| Pictures in the public chat and on boards | As long as their messages, up to `picture space` |
| Pictures in private chats and private messages | 24 hours, or until the private chat ends or the server is started again |
| The text of private chats and private messages | Never |

Addresses are only stored with the current topic, with what guests say, with applications, with bans, and in the event log with failed logins, kicks, bans, new accounts and what guests did. When something is deleted, the server overwrites it in the database within a minute. It is still in your backups, though.

You don't want to store the chat? Set `history time = 0` and reload the configuration. This also deletes what is there, except for the topic.

## Backing up and restoring a server on a Mac

Wired Classic Server has two buttons for this on the page "System":

- **Back Up Server…** writes one file with everything that belongs to the server: settings, accounts, chat, boards, news, pictures, bans and the certificate. The shared files are only in it if you want. The server keeps running.
- **Restore from Backup…** first checks the backup and shows you what is in it. Then the server becomes the one of the backup. This also works on another Mac and with backups of version 2.0.

Nothing is deleted when you restore a server: what is replaced goes to the folder `Replaced Files` in the data folder. Shared files that are there already stay. If the backup has shared files too, they go into a new folder beside them, and the app tells you which folder is shared now. After that, everybody logs in with the password from the time of the backup.

Keep your backups in a safe place. Somebody who has one can pretend to be your server, and try to find out the passwords. [Backups of Wired Classic Server](backup.md) has the details, also about restoring one without the app.

## Backup of the database

Don't just copy the file `database` while the server is running, the copy can be damaged. Use this instead:

```sh
wiredctl backup-database /path/to/copy          # the server can keep running
wiredctl restore-database /path/to/copy         # stop the server first
```

The database that was there before is kept as `database.old`.

The pictures are not in the database but in the folder `pictures`. Copy it after the database, with any program and while the server is running. Put both back together, or people get an error in place of a picture that is missing.

If you only put an older database back, the server moves the pictures that it doesn't know to `pictures.old` when it starts. It never deletes these files, so delete this folder when you no longer need it. Do you want the newer database back after all? Stop the server, and then:

```sh
mv database.old newer                           # in the data folder
wiredctl restore-database newer
```

When the server starts again, it takes the pictures back from `pictures.old`.

| Your server | How to run the commands |
|---|---|
| Linux | `sudo -u wired wiredctl …`, with a path that the user `wired` can write to, such as `/var/lib/wired/copy` |
| Docker | See [Backup](docker.md#backup) |
| Wired Classic Server | In Terminal: `"/Applications/Wired Classic Server.app/Contents/MacOS/wired" -d ~/"Library/Application Support/Wired Server" …` |

**Did you restore the whole data folder?** Then run `wiredctl restore-database` once without a file before you start the server. Otherwise clients could mistake new messages for ones they already know.

## Resetting the server

Is nobody able to log in as administrator any more, or are the settings or rights mixed up? Wired Classic Server has three buttons for this on the page "System":

| Button | What is new afterwards | What stays |
|---|---|---|
| Restore Default Settings… | The settings and the banner | Port, address, folders and certificate, and how long chat, pictures and events are kept. Everything else too. |
| Reset Accounts and Permissions… | The accounts and groups. You choose a new password for `admin`. | Settings, chat, boards, pictures and bans |
| Reset Server… | Everything | Port, address, folders and certificate |

**The shared files are never touched**, wherever they are. Nothing is deleted either: what is replaced goes to the folder `Replaced Files` in the data folder, and the app shows you where. Before that, it tells you how much it is and asks.

If the app or the Mac stops in the middle of a reset, open the app again: it puts everything back. Until then, the server doesn't start. If a file was on a volume that isn't connected, the app asks you to connect it first.

After Reset Accounts and Permissions…

- There is only an account `guest` if there was one without a password before. It can download files, like that of a new server. A `guest` with a password isn't created again.
- `admin`, `guest`, `Members` and `Moderators` have the privileges and rights of a new server. What was set for them on single boards stays, so a board that was closed for guests is still closed. What `admin` has written still belongs to `admin`.
- What people with other accounts have written stays too, with their names, but they can't log in. Invitation codes of `admin` still work, and you can still approve those who have applied for an account. If you think that somebody else knew the password of `admin`, look at both in a client. If you create an account with the same name again, it is a new one.
- You have 90 days to change your mind: stop the server, put `users` and `groups` back from the folder, and start it again. After that, the server forgets the profiles of the old accounts and their access to boards. The folder also has a copy of the database from before.

After Reset Server…, pictures in the folder `Attachments` stay among the files. If there is one, the new server uses another folder, such as `Attachments 2`.

There is no such command for other servers yet, but you can do it by hand: on [Linux](linux.md#resetting-accounts-or-the-whole-server) and with [Docker](docker.md#resetting-accounts-or-the-whole-server).

## Going back to an older version

That works. 1.4.2 and later and 2.0 can read all files of 2.1. You don't see the boards and the stored chat there, but the news are complete. When you return to 2.1, it takes over what was posted in the meantime.

There is one catch. If you change an account or a group with 1.4.x or the first beta of 2.0, it loses its identity and its new rights. 2.1 then treats it as a new account. Its owner can't edit old messages any more, and **somebody you had locked out of a board gets back in**. The same happens if you restore an old `users` file. The server writes a warning to its log for each of them. So when you return to 2.1, run this before you start the server:

```sh
wiredctl restore-accounts
```

It shows you the accounts and asks before it changes anything. If an account has another password now, it could belong to somebody else, so it is only put back if you name it. You have 90 days for this. The man page `wired(8)` has the details.

## SQLite

The database is made with SQLite, which is in the public domain. The server uses the one that comes with your system.
