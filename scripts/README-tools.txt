Wired Classic command line programs for macOS 12 and later on Apple Silicon and Intel
=====================================================================================

wire                    terminal client, runs from any folder
wired, wiredctl         server and the script that controls it
trackerd, trackerdctl   tracker and the script that controls it

The programs are not notarized. After unpacking, allow them once:

    xattr -dr com.apple.quarantine <this folder>

The server and the tracker expect their files in /usr/local/wired:

    sudo mkdir -p /usr/local/wired
    sudo cp -Rn <this folder>/ /usr/local/wired

Then edit etc/wired.conf or etc/trackerd.conf there. The accounts "admin" and
"guest" have no password at first. The server only accepts the administrator
from the same Mac until one is set, and guests can only chat, read and download.
The manual pages are in man/, for example:

    man man/wired.conf.5

To run a server on a Mac without the command line, use Wired Classic Server.app.
