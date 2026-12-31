# Backups of Wired Classic Server

Wired Classic Server can write your whole server into one file and restore it from there, on the same Mac or on another. Both buttons are on the page "System". For servers with Linux or Docker, see [Linux](linux.md#update-and-backup) and [Docker](docker.md#backup).

## What is in a backup

| In it | Not in it |
|---|---|
| Settings, accounts and groups | The log, and the settings for it |
| Chat, boards, news, profiles, bans and everything else in the database | What a reset or a restore has replaced (`Replaced Files`) |
| Pictures | The index of the files, which the server makes again |
| Certificate with its private key, and the banner | What the server has put aside itself: `database.old` and `pictures.old` |
| The shared files, if you want | Links and aliases among the shared files, files that you can't read, and files whose names begin with `._`. The app tells you how many. Some volumes keep the attributes of a file in a second one with such a name: these are not counted, as they come with their file |

**Keep it in a safe place.** It has the password hashes of all accounts and the private key of the server, and it isn't encrypted. That is why the app doesn't write one into the folder that you share.

The server keeps running meanwhile. The database is copied as it is at one moment.

The app makes no backup that lacks something without saying so:

| It says | What to do |
|---|---|
| A folder is missing or empty | Connect its volume, or correct its path in `etc/wired.conf` |
| The shared folder is empty | If it really has no files yet, put one into it, or make the backup without the shared files. An empty folder on another volume that is connected is no problem |
| The pictures belong to another server | `picture folder` in `etc/wired.conf` leads to the wrong folder |
| `.wired` or `.wired/type` can't be backed up | It says that a folder is a drop box, for example, and is a link, or you can't read it. Put the file or folder itself there, or correct its permissions |
| A line in `wired.conf` has a control character | Remove it with a text editor. Such settings can't be restored |

## Restoring

Choose "Restore from Backup…" on the page System, or double-click the backup in the Finder. The app checks the backup before it asks you, and changes nothing if something is wrong with it. A backup from a newer version is refused.

- **What the server has now is replaced completely**, also what the backup doesn't have. A backup of 2.0, for example, has no boards. Everything that was replaced is in the folder `Replaced Files` in the data folder.
- **The server is only off for a moment.** Everything is copied while it still runs, and you can cancel until then.
- If the app or the Mac stops in the middle of it, open the app again. It puts everything back.
- Port and name are those of the backup. The files go to their usual places in the data folder of this Mac, or to those where this server has them now, if these are in the data folder. The paths in the settings of the backup only choose between these two.
- Your comments in `wired.conf` stay. A setting that this version doesn't know becomes a comment, and settings with control characters are refused.
- A `wired.conf` that isn't in UTF-8 is taken for Latin-1, and is in UTF-8 afterwards.
- The accounts of the backup can use the shared files afterwards, each with its rights. The app says so before, and also if the server will announce itself to trackers or in the local network and doesn't do so now.
- The folder of an account or a group can't lead out of the shared files.
- Clients notice that the database is an older one, and load the chat and the boards again.

| Shared files | What happens |
|---|---|
| Not in the backup | The folder in the settings of the backup is shared, if it exists on this Mac. Otherwise, the one that is shared now stays |
| In the backup, and the folder is missing, or has nothing but the empty folders of a new server | They go there |
| In the backup, and there are files already | These stay. The others go into a new folder beside it, with the date in its name, and this one is shared |

A folder from the settings of the backup only counts if it is in the data folder, in your home folder, in `/Users/Shared` or on another volume, and not in a hidden folder or in a folder `Library`. In the data folder, those that the server or the app uses or has put aside don't count, such as `pictures` and `pictures.old`. The app shows you which folder will be shared before it changes anything.

## Restoring without the app

A backup is a folder with the extension `.wiredbackup`, which the Finder shows as one file. Choose "Show Package Contents" in its context menu to look into it. Only do this with a backup of your own: the checks of the app are missing then. To use it on Linux:

1. Stop the server.
2. Copy the files into its folder: `wired.conf` and `certificate.pem` to `etc`, the others beside it, and `files` if it is there. Take away what the server had before, also `database-wal` and `database-shm`.
3. Correct `user`, `group` and the paths in `wired.conf`. If the banner is called something else there, change its name.
4. Give the files to the user of the server.
5. Run `wiredctl restore-database` without a file, so that clients notice the older database. Then start the server.

## The format

This is format 1. All names are fixed, whatever the files are called on the server.

| Role | Path | |
|---|---|---|
| | `Backup.plist` | The list of all files, see below |
| `settings` | `wired.conf` | Always there |
| `users` | `users` | Always there |
| `groups` | `groups` | |
| `news` | `news` | |
| `banlist` | `banlist` | |
| `certificate` | `certificate.pem` | With the private key |
| `banner` | `banner`, `banner.png` and so on | With the extension that it has on the server, if that has only the letters A to Z and digits |
| `database` | `database` | Since 2.1. A copy without a log, as `wired backup-database` makes it |
| `pictures` | `pictures/` | Since 2.1. With `.wired-pictures`, which says to which database they belong |
| `originalNews` | `news.original` | Since 2.1 |
| `newsAuthors` | `news.authors` | Since 2.1 |
| `files` | `files/` | The shared files, with their hidden folders `.wired` |

A file is only there if the server had it. The folder has the permissions 0700 and the files 0600. Shared files keep their own permissions, dates and extended attributes.

`Backup.plist` is a property list in XML:

| Key | Type | |
|---|---|---|
| `format` | Integer | 1. A program that knows only older formats must refuse the backup |
| `version` | String | Of the server, such as `2.1` |
| `date` | Date | |
| `name` | String | Of the server |
| `databaseVersion` | Integer | Of its tables, if there is a database |
| `counts` | Dictionary | `accounts`, `groups`, `bans`, `boards`, `posts` and `pictures`, as integers. Without those that can't be counted or don't exist |
| `files` | Array | A dictionary for each file, with `role`, `path`, `size` in bytes and `sha256` in hexadecimal digits |

- `path` is relative to the backup, and its parts are separated by `/`. In names, `%` and control characters are written as `%` with two hexadecimal digits.
- The shared folder and the folders in it have entries without `size` and `sha256`. A folder comes before what is in it.
- Files that are not in the list don't belong to the backup and are ignored.
- While a backup is written, its name ends with `.incomplete`. It gets its own name when everything is on the disk.

A program that restores a backup must not trust it: it could be damaged or made to do harm. It has to

- check the sizes and checksums, of the same bytes that it uses then
- refuse paths that lead out of the backup, and links in place of files
- refuse aliases of the Finder among the shared files, and files whose names begin with `._`, as the server follows an alias like a link
- decide on its own where the files go. `wired.conf` can name any path, also with `..` or `~`, in a line that is there twice, or in one with characters that hide it
- take `..` out of the folders of accounts and groups
