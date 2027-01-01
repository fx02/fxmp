# fxmp guide

How to install and use fxmp. What it does in short: [README](../README.md).

fxmp plays MP3, FLAC and OGG Vorbis files.

## Installation

### macOS 10.13+ (Apple Silicon and Intel)
From version 0.2.0 fxmp for macOS is a native app (Swift and AppKit, no web
view), which runs on macOS 10.13 High Sierra and later.

1. Download the `.dmg` (`fxmp_<version>_universal.dmg`), open it and
   drag the app into `Applications`.
2. The app is neither signed nor notarized, so macOS blocks it on first launch.
   Allow it in System Settings → Privacy & Security → **Open Anyway** (macOS 14
   and older: right-click the app → Open). Or remove the quarantine flag:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/fxmp.app"
   ```

3. Start the app. Its icon (a white play triangle over "fxmp") appears in the
   Dock, and ⏭ in the menu bar.

**Updating from 0.1.x (the earlier app):** quit fxmp (Cmd+Q, or Quit in its
menu bar menu), then drag the new app over the old one in `Applications`. The
new app continues where the old one was: the same settings, libraries,
playlist, bans and log (see the table below), the passwords in the keychain,
start at login as it was set, and the slider style and player look. macOS asks
once whether the new app may read each password from the keychain (choose
**Always Allow**), and may ask again for the local network. Going back to 0.1.x
works the same way, by dragging the old app over the new one.

### Windows 10 and 11

Run `fxmp_<version>_x64-setup.exe` (or the `.msi`), or unpack
`fxmp_<version>_x64_portable.zip` anywhere (see [Portable mode](#portable-mode)).

From version 0.2.1 fxmp for Windows is a native app without a web view. The installer
replaces the earlier fxmp and keeps its settings, library, passwords and start at
login. If the new app does not work on some PC, `fxmp-webview_<version>_x64-setup.exe`
is the earlier one of the same version; it goes over the new one the same way.

### Android (8.0 and later)
`fxmp_<version>_android.apk` runs on 64-bit and 32-bit ARM phones. Copy it to
the phone, open it and allow the install from that source. From version 0.2.1 it
is a native app without a web view; installed over an earlier one it keeps the
settings, library and passwords. It does what the desktop app does with SMB
libraries; what only a desktop has is left out (tray, mini player, start at
login, microphone, output device).
It opens with the player over the whole screen; the menu at the top right has the
other views (Genres, Playlist, Artists, Visualization, Unreadable, Settings,
About), and the phone's Back button returns to the player. A long press on a
row, or its ⋮ button, opens the menu a right click opens on a computer.

- **Music on the phone:** Settings → Libraries → Add local folder… asks for the
  permission to read music, then for a folder in the phone's storage or on its
  memory card. A folder of a cloud service cannot be used, and Android does not
  show other apps the files in a folder with a `.nomedia` file. New songs show up
  with Refresh library. If Android takes the permission back (it does so for an
  app not used for months), fxmp asks again at the next start.
- **Playing with the screen off:** a notification with previous / play-pause /
  next stays while music plays; it keeps the phone and its Wi-Fi awake for the
  music.
- **Passwords** are sealed with a key in the Android Keystore that never leaves
  the phone, and kept in the app's private data.
- The share must be reachable from the phone (same network or VPN).

### In the browser, from a Debian server (11 and later)

The server reads the music and the browser plays it. Nothing else has to be
installed: no web server, database or sound system.

```sh
sudo apt install ./fxmp-web_0.2.2_amd64.deb     # arm64 on a Raspberry Pi and the like
sudo cat /var/lib/fxmp-web/web-password         # the password, made at installation
```

Open `http://<server>:8337` and log in as `fxmp`. Then add the music in Settings:
an SMB server, or a folder on the server (its path is typed, for example
`/srv/music`).

- A folder must be readable by every user of the server. For one that is not:
  `sudo systemctl edit fxmp-web`, and the group that may read it:
  `[Service]` and below it `SupplementaryGroups=music`.
- There is one player. Every open page shows and controls it, and one page plays
  the sound; **Play here** moves it to another. The music waits while no page plays.
- A skip or a seek is heard about half a second later.
- A phone may stop the sound when its screen locks; the Android app does not.
- To change the password, write another one into that file and restart:
  `sudo systemctl restart fxmp-web`.
- A server has no keychain, so the SMB passwords are stored unencrypted in
  `/var/lib/fxmp-web/passwords.json`, which only the service and root can read. Use an
  SMB user that may only read the music, and keep the file out of shared backups.
- The keyboard's media keys work in the page that plays the sound, where the browser
  supports them.
- The connection is not encrypted, so use it in your own network. From the internet
  only behind a web server with https; then set `FXMP_WEB_LISTEN=127.0.0.1:8337` in
  `/etc/default/fxmp-web`, and turn off buffering of answers in that web server.
- A newer version installs over the older one. `sudo apt remove fxmp-web` keeps the
  settings and the library, `sudo apt purge fxmp-web` deletes them. The log:
  `journalctl -u fxmp-web`.

#### Without root, from a home folder (shared hosting, ISPConfig)

fxmp is a program that keeps running, not pages to copy into the web folder; the web
server only passes a domain on to it. It needs SSH access and a host that allows
programs to keep running. Copy the `.deb` to the server, outside the public web
folder, and unpack it there:

```sh
mkdir -p ~/fxmp/data && chmod 700 ~/fxmp
dpkg-deb -x fxmp-web_0.2.2_amd64.deb ~/fxmp/app

cat > ~/fxmp/start.sh <<'X'
#!/bin/sh
cd "$(dirname "$0")"
export FXMP_WEB_DATA="$PWD/data" FXMP_WEB_LISTEN=127.0.0.1:8337
exec ./app/usr/bin/fxmp-web >> fxmp.log 2>&1
X
chmod +x ~/fxmp/start.sh

nohup ~/fxmp/start.sh >/dev/null 2>&1 &
cat ~/fxmp/data/web-password        # the password; the user is fxmp
```

To start it with the server, add to `crontab -e`:

```
@reboot $HOME/fxmp/start.sh
```

Then give it a subdomain with https. In ISPConfig these lines go into the site's
Options (as the administrator), elsewhere into its virtual host. Apache, after
`a2enmod proxy proxy_http` and a restart as root:

```apache
ProxyPass /.well-known/acme-challenge !
ProxyPass / http://127.0.0.1:8337/ flushpackets=on timeout=3600
ProxyPassReverse / http://127.0.0.1:8337/
```

nginx:

```nginx
location / {
    proxy_pass http://127.0.0.1:8337;
    proxy_http_version 1.1;
    proxy_buffering off;
    proxy_read_timeout 1h;
}
```

- The settings, the library and the unencrypted SMB passwords are in `~/fxmp/data`.
- If another program uses port 8337, change it in `start.sh` and in the web server.
- To update: `pkill -x fxmp-web`, unpack the new `.deb` over the old one, and start it
  again.

Not in the web version: the mini player, the tray icon, start at login (the service
starts with the server), notifications, the choice of an output device, stepping aside
for calls, slider and player styles.

## Where the app keeps its data

| What | macOS | Windows |
| --- | --- | --- |
| Settings (`settings.json`) | `~/Library/Application Support/hr.pvt.fxmp/` | `%APPDATA%\hr.pvt.fxmp\` |
| Library, playlist, bans, play history (`catalog.db`, with `catalog.db-wal`/`-shm`) | the same folder | the same folder |
| Passwords | keychain, service `fxmp` | Credential Manager (Windows credentials), service `fxmp` |
| Slider style and player look | `look.json` in the settings folder | the same |
| Window cache (WebView) | none (0.1.x used `~/Library/WebKit/hr.pvt.fxmp/` and `~/Library/Caches/hr.pvt.fxmp/`; the look is read from there once, then they can be deleted) | none (up to 0.2.0: `%LOCALAPPDATA%\hr.pvt.fxmp\EBWebView`, which can be deleted) |
| Log (`fxmp.log`, the previous one `fxmp.old.log`; a new file every 2 MB, so at most about 4 MB) | `~/Library/Logs/hr.pvt.fxmp/` (also in Console.app → Log Reports) | `%LOCALAPPDATA%\hr.pvt.fxmp\logs\` |
| Start at login | `~/Library/LaunchAgents/fxmp.plist` | the registry's Run key |

The log has no passwords. For more detail start the app with `RUST_LOG=debug`
(macOS, from Terminal: `RUST_LOG=debug /Applications/fxmp.app/Contents/MacOS/fxmp`;
the log then also shows in the Terminal).

### Portable mode

Windows only (the macOS app always uses the folders above).
Put a folder named `fxmp-data` beside the app and fxmp keeps its settings,
library, playlist and log there instead of in the folders above: beside
`fxmp.exe` (the `fxmp_…_portable.zip` build comes with it, and the
`…-setup.exe` installer offers it at the end: answer **Yes** to "Portable
installation?", after picking the folder, e.g. on a USB stick). A copy on a USB
stick or in any folder then carries its own data, and the catalog works on any
computer that reaches the same shares.

- Passwords stay in each computer's Credential Manager: on a new computer,
  enter them once in Settings. They are never written to the folder.
- "Start at login" registers the copy where it is now; turn it off before moving
  the copy.
- Delete or rename `fxmp-data` to go back to the normal folders.

A debug build with `SMP_DATA_DIR` (the macOS app: `FXMP_NATIVE_DATA_DIR`)
keeps everything in that folder instead (see
[DEVELOPMENT.md](DEVELOPMENT.md#live-tests-and-testing)).

### The macOS app

The guide below describes the app's window as the Windows app
shows it; the macOS app has the same views (Genres, Playlist, Artists,
Visualization, Unreadable, Settings in tabs below the player) and settings, with these
differences:

- **Menu bar item** (⏭, the track in its tooltip): works as the Windows tray
  icon below (a click pauses or resumes, a double click skips, the same menu),
  with a right click or a Control-click opening the menu. Its Volume is a
  slider in the menu itself (with the percentage; the music follows while you
  drag), and Ban there bans at once, without the window's question; a
  notification tells which track it was.
- **About** is in the app menu (fxmp → About fxmp), with the version, the
  build, the memory and CPU fxmp uses now, and the link to the source; **Settings…** (Cmd+,) opens the Settings
  tab. The Player menu has Pause/Resume (Cmd+P), Next (Cmd+→), Previous
  (Cmd+←), Show the current track (Cmd+L), Look up current song, Copy current
  song and the tabs (Cmd+1 to 5: Genres, Playlist, Artists, Visualization,
  Unreadable). Edit → Find (Cmd+F) goes to the search field of the tab.
  In the lists **Return** plays the selected row (genres, playlist, artists)
  and **Delete** takes the selected rows out of the playlist. While you type,
  Cmd+← and Cmd+→ move the cursor and do not skip tracks.
  **Space** pauses and resumes in fxmp's window and the mini player (not while
  typing in a field); Cmd+W closes the window, Cmd+M minimizes it.
- A genre plays with a **double-click** (or Return, or Play selected), as do
  an album and a track in Artists.
- The playlist's genre filter opens a list with a search field and a checkbox
  per genre, which stays open while you tick genres; in Artists the + at the
  end of an album row opens Play album, Play next and Add to end.
- Only one fxmp runs: starting it again brings the running one forward.
- Settings → General has the slider style and the player look (the other
  apps: Settings → Playback), kept in `look.json`.

## First setup

On first launch a window opens. In **Settings** enter:

- **Server**, **Share**, **Path** (empty at first; the fields show examples
  such as `192.168.1.10`, `Music`, `MP3`),
- **Username** and **Password** (the domain is optional),
- optionally turn on **Backup server** and enter its details.

Click "Test connection", then "Save" and "Refresh library". Passwords are kept
only in the macOS keychain (service `fxmp`, one entry per server of
each library: account `library-{id}/{host}/{username}`), never in a file or a
log. macOS will ask whether the app may read the keychain: choose **Always Allow**.
Versions before libraries stored the account as `{host}/{username}`; on the
first start of this version those entries move to the main server's library
(the old entry is deleted only once the new one reads back the same, so macOS
may ask once more, for deleting it).

## Libraries (several music sources)

**Settings → Libraries** lists every music source. The first one is always the
main SMB server from the form above (with its optional backup server); it can
be renamed and switched off, but not removed. "Add SMB server…" and "Add local
folder…" add more, any number of them:

- **SMB server**: its own server, share, path, username, password and optional
  backup server, each with "Test connection". Its passwords go to the keychain
  under that library.
- **Local folder**: "Choose folder…" opens the system's folder picker (any
  folder: an external disk under `/Volumes`, a mounted network volume, a folder
  in your home). "Check folder" says whether it can be read. No password, and
  no keychain access at all.

Each library has a name (blank: "Main server", the folder's name or the
server's address), an **On** switch and (except the main one) **Remove**:

- Genres, shuffle, artists, the playlist and the Unreadable tab span every
  library that is on. A library switched off keeps its tracks in the catalog
  but hides them everywhere (and takes them out of the playlist); switching it
  on brings them back without a new scan.
- **Remove** (asks first) deletes the library's tracks from the catalog, with
  their bans, loudness and failures, and its passwords from the keychain. The
  music files are not touched.
- "Refresh library" scans every library that is on, one after another; the
  progress says which one ("USB (2/3): Scanning… 120 files"). A library that
  cannot be read (a disk not plugged in, a server down) is skipped and named in
  the result; its tracks are kept, never removed. An SMB library that had to
  be listed from its backup server (the main one was down) only gets new and
  changed files: nothing is removed until a refresh from the main server
  ("Scanned from the backup server, nothing removed: …"), since the backup may
  lag behind. A library whose folder lists no file at all although it has
  tracks (an empty mount point left behind, say) removes nothing either ("The
  folder looks empty, nothing removed: …"). If that library's music really is
  gone, remove the library (Settings → Libraries → Remove); for the main
  server, use Settings → Clear library (which empties the whole catalog) and
  refresh. A disk pulled out during a refresh
  stops that library's refresh: its files are not listed as unreadable.
- A local folder under `/Volumes/<name>` counts as there only while
  `/Volumes/<name>` is a mounted disk: an empty folder left there after an
  unclean eject (the disk then mounts as `<name> 1`) shows as "Music folder not
  found. Is the disk connected?" and is not scanned.
- The status dot shows the worst state of the libraries in use; its tooltip
  lists each one ("USB: Music folder not found. Is the disk connected?"). A
  library that is down is checked again after 2 s, then ever less often, up to
  every 15 s, so a disk plugged back in
  (or a VPN coming up) recovers on its own. When the music cannot be read, the
  status line says why and where: a refused password ("10.0.0.5 refused the
  password for ana"), a share or folder that is not there ("Not found on the
  server: smb://10.0.0.5/F/MP3"), a server that does not answer, or one that
  cannot be reached at all. A popup says the same the first time each problem
  appears (click the status line to open it again), with **Retry** and, for a
  refused password, **Change password**, which opens that server's password
  field in Settings. The log keeps the server's own error, e.g. `Logon Failure
  (0xc000006d)`.
- macOS asks once whether fxmp may use the local network; without it a server
  on your own network gets "No route to <host>" while routed servers still
  work. Allow it in System Settings → Privacy & Security → Local Network (the
  popup has a button that opens it).
- On start, the saved playlist resumes once the library of its current track
  answers: an SMB server that does not answer yet (a VPN that comes up later
  at login) is waited for, with the saved track and position. It does not wait
  for a local folder that is missing (a disk not plugged in) while another
  library answers: the playlist goes on with what can be played. Pressing Play
  or Next while it waits, with another library answering, gives up the saved
  position and plays on at once.
- Play, Next and the menu bar icon are never silent: with an empty or
  played-out playlist they start a fresh shuffle of everything ("All"), and
  Next on a paused or cued track (the playlist restored paused on start)
  plays the next track.
- A removed library's id is never given to a new library.
- Each track plays from its own library. While a library is offline (and
  another one answers) its tracks in the playlist are passed over without
  being tried, however many come in a row; they are not counted
  towards the 3 failures that leave a track out of the shuffle (an unplugged
  disk does not get its tracks excluded).
- Local folders: hidden files and the macOS `._*` companion files are skipped,
  names with spaces and any letters (č, ć, ž, emoji…) work, linked folders
  outside the library are followed (a link to a folder inside it is not: its
  tracks keep their real path) and a link loop is not, and a name that is not
  valid Unicode is skipped (logged).
- The same file in two libraries (say, the NAS and a copy on a USB disk) is
  two tracks: duplicates are not merged in this version.
- The catalog keeps tracks by library and path. Updating to this version moves
  every existing track to the main server's library in place: bans, loudness,
  years, failures, genre merges, the shuffle history and the saved playlist all
  stay, and nothing is scanned again. Should that update fail, it is tried
  again at the next start (not on every refresh), and until then only the main
  server's library is refreshed.
- An exported playlist (`.m3u8`) lists each track's path relative to its own
  library's root, so a playlist mixing libraries only resolves for the tracks
  of the library whose folder it is saved in.

## Usage

- **Genres** tab: clicking a genre plays only that genre. Tick several genres and
  use "Play selected (n)". **All** plays the whole library. **Add to playlist
  (n)** (or right-click a genre → Add to playlist) mixes the genres into the
  playlist that is playing, without stopping it: their tracks land at random
  places among the ones still to come, tracks already in it are not added
  twice, and later reshuffles keep them.
  Only genres from Wikipedia's
  [List of ID3v1 genres](https://en.wikipedia.org/wiki/List_of_ID3v1_genres)
  are listed, with its names: the list has 192 codes (0–191), and 190 of them
  count as genres ("Other", code 12, and code 133, an offensive term, do not).
  Names are matched without regard to case or punctuation, with a few aliases
  such as "DnB" for "Drum & bass", and ID3 codes such as "(31)" or "(17)Rock"
  are read as their names. A few common subgenres go to their parent, e.g.
  "Deep House" to "House" (see `crates/core/src/genre.rs`). Tag values are split
  at `;`, `/`, `,` and ` | `, so "Rap/Hip-Hop" counts as Rap and Hip-hop; a
  name that is no genre as a whole counts by its parts ("Dance & House") or
  without "General " ("General Trance" is Trance).
  A track whose tag has no known genre takes the genre its top folder is named
  after, if that is a known genre (e.g. `DnB/…` gives Drum & bass). Otherwise
  the names in its tag are listed as they are, below the known genres under
  **Unsupported genres** (e.g. "Klapa"), so even those tracks show what kind of
  music they are; they play, add and merge like any genre. Only tracks with no
  genre, a placeholder ("Other", "Genre", "Various Artists") or an unknown code
  number are under **Unknown**.
  Right-click (or ⋯) on a genre: "Merge into…" lists the genres that have
  tracks; typing in its search field also finds the other known genres.
  Merging a genre also moves the subgenres filed under it. Settings → **Genre
  merges** lists the merges ("House → Electronic"); **Remove** takes one back:
  its tracks get their own genre again at once, without a refresh.
  Before a genre, All, an album or the filtered list replaces a playlist that
  would lose tracks added by hand (those still to come, or any in a playlist
  made by hand), fxmp asks; other playlists are replaced without a question.
- **Playlist** tab: what plays, in play order. Clicking a genre (or "All", or
  several genres) fills it with that selection's shuffle; an album fills it in
  album order. The current track is highlighted, the tracks already played in
  this pass are dimmed, and each row shows "Artist – Title (Year)" and the
  length. Click a row to play it now: the playlist goes on from there in the
  same order (nothing is reshuffled). ↑ / ↓ move a track, × removes it.
  - Filters (text, genres, a year range and "Unknown year") only narrow what is
    shown; "Play filtered" starts a new shuffled playlist of just those tracks.
    "Show the current track" clears the filter and goes to that track.
  - Tracks added by hand (marked +) play once per pass: when a shuffle starts
    its next pass, they are not in it. "New empty playlist" starts a hand-made
    list (the playing track plays on).
  - **Shuffle** puts the tracks still to come in a new random order; what played
    and the playing track stay where they are.
  - **Export…** saves the playlist (or, with "Export only filtered (N)", just the
    filtered rows) as an `.m3u8` file (UTF-8 Extended M3U, which Winamp,
    foobar2000, VLC, Music/iTunes, Kodi, Android players and most others read).
    The paths in it are relative to the music folder, so save the file in the
    root of the music folder on the share (e.g. `F/MP3/`); when the share is
    mounted under `/Volumes/<share>`, the save dialog starts there.
  - The playlist, the current track and where it stopped survive a restart: the
    app starts paused there, and Play continues from that spot. Settings →
    "Resume playing automatically on start" starts playing instead.
- **Artists** tab: search for an artist or a song. Songs are found in the whole
  library by the words of the title, also together with the artist's name
  ("queen radio" finds Radio Ga Ga); accents and case do not matter. They are listed below the artists, at most 100, with the
  same menu as any track. Click an artist to list the albums (with the
  year of their earliest track), click an album to play it in order. ▾ on an
  album lists its tracks; + on an album (or right-click) adds it to the
  playlist ("Play next" or "Add to end"); right-click or click a track for the
  same, one track at a time. **Play** in a track's menu (on macOS also a
  double-click) plays that track now: it goes into the playlist after the
  current one, and the playlist goes on after it. Open artists and albums stay open while the
  library refreshes.
- **Right-click on a track** (Playlist, Artists, Unreadable, or the now-playing
  bar) opens the app's menu: "Copy “Artist – Title”" (with the year when it is
  known, e.g. `Metallica – Enter Sandman (1991)`), "Look up on" Last.fm,
  MusicBrainz, Discogs, Wikipedia, YouTube or Genius, "Look up artist", and
  where they apply "Play next", "Add to end", "Remove from playlist", "Never
  play again" and "Copy path". Only the artist and title are sent to the site.
  Clicking the title in the now-playing bar looks it up on the default service
  (Settings → "Default lookup service", Last.fm unless changed); with "None"
  a click opens nothing (the "Look up on" menus still work).
- **Look** (Settings → Playback, kept per device): **Sliders** picks how the
  position and volume sliders look (Classic, Thin with a ring, Thick bar, Split
  bar, Pill volume), each in its own colour; **Player look** colours the player
  (Classic, Light, Night, Tonal).
- The year is shown with the track wherever it appears: "Artist – Title (1991)"
  in the window, the menu bar menu and its tooltip. A track without a year in
  its tags shows none. The year comes from the date/year tag (the first
  4-digit year, 1900–2100).
- **Visualization** tab: pictures that move with the music that plays (at any
  volume). A double click (a double tap on Android) fills the screen; Esc,
  another double click or the phone's Back button leaves it. The arrow buttons
  (on a computer also ← and →) go to the previous or next effect; "Change
  every" changes it by itself every 10 s to 5 min, and can be switched off.
  60 or 30 frames a second: 30 saves power. The choices are kept on this
  device. macOS and Android have eight effects drawn by the graphics chip (a
  device without Metal or OpenGL ES 3 shows a message instead), Windows has
  six. When it is not seen (another tab, a
  hidden, minimized or covered window) or the music is paused, nothing is
  drawn or computed.
- **Unreadable** tab (with the count): files that could not be played, or
  whose tags could not be read during a scan, with the full path on the server
  (`smb://host/share/path/file.mp3`, from the server it failed on, never with
  the username or password), the reason (file not found, timed out, server
  unreachable, cannot decode, unsupported format, tags unreadable, read error),
  how often it failed and when. "Copy path" / "Copy all" (one line per file:
  URL, tab, reason) put a valid, percent-encoded `smb://` URL on the
  clipboard; "Retry" / "Retry all" let the files play again. A track that
  failed 3 times in a row is skipped until the next refresh; the list keeps it
  until it plays, is retried, or a refresh reads it fine. Network trouble
  (timeouts, an unreachable server, a rejected password) is not the file's
  fault: it is not counted against the track and not listed. Banned tracks
  are not listed there (see Settings).
- A file whose tags cannot be read during a refresh keeps the tags, loudness
  and everything else it had. After network trouble (or a read error, or the
  file not being found) the next refresh tries it again; a file whose tags or
  audio are broken waits until it changes.
- A folder on the share that cannot be listed during a refresh is skipped and
  reported ("N folders could not be read; their tracks were kept"): its tracks
  stay in the library as they were (bans, loudness), instead of being removed.
  In a local-folder library the Unreadable tab shows the file's path (and
  "Copy path" gives its `file://` URL).
  A refresh that fails or is cancelled leaves the library as it was.
- Now-playing bar: "Artist – Title (Year)", the elapsed and total time
  (`m:ss / m:ss`, `h:mm:ss` for an hour or longer; only the elapsed time when
  the length is unknown) with a position slider: drag it to jump forward or
  back in the track (FLAC/OGG land within 0.1 s, MP3 within about a second; the
  slider is off when the length is unknown). ⏮ previous (more than 3 s
  into a track it starts the track again), ⏯ pause, ⏭ next, 🚫 "never play this
  track again" (asks for confirmation: click again within 3 s), and a volume
  slider. Banned tracks come
  back with the **Restore** button in Settings.
- **Settings → Language**: English (default) or Hrvatski; it switches at once,
  the menu bar menu included.
- **Settings → Playback**: output device, crossfade on/off and its length
  (1–10 s; into or out of a track shorter than twice that, the crossfade is
  half the track's length, so a short track starts at full volume), "Normalize volume", "Play stereo on all speakers (5.1/7.1)" (on by
  default: on a quad, 5.1 or 7.1 output the rear and side speakers get the left
  and right channel and the centre gets both, each 3 dB quieter; the subwoofer
  channel stays silent and the driver sends it the bass; off: only the front
  pair plays), "Restore the headset's sample rate after calls" (macOS, on by
  default: a call app such as Teams can leave a headset at 8 or 16 kHz after a
  call, so music sounds like a phone line; once no app records any more, fxmp
  sets the device back to the rate it had, else 48 kHz, and plays at it; while
  the output device is below 32 kHz the player says so, on every platform),
  "Resume playing automatically on start" (off by
  default, so a start at login does not start music unasked) and "Default
  lookup service".
- **Settings → Danger zone** (each asks for confirmation first):
  - **Reset settings to defaults**: volume, crossfade, output device,
    normalization, notifications, start at login (the login item is removed)
    and the last genre selection go back to their defaults; the language stays.
    The servers, libraries and passwords stay unless "Also forget servers and
    passwords" is ticked, which also deletes every library's passwords from the
    keychain and removes the added libraries with their tracks.
  - **Clear library**: stops a running scan and the music and empties the
    library (tracks, genres, genre merges, bans, unreadable list, shuffle
    history). Settings stay. "Refresh library" then reads the music again.
- **Notifications** (if turned on) show "Artist – Title" and the year, with no
  picture. macOS always draws the app's icon on a notification; an app cannot
  remove it.
- Tray icon (Windows) and menu bar item (macOS):
  - **one left click = pause/resume**, **double click = next track** (a double
    click never also pauses). To tell the two apart, the pause waits for the
    double-click time to pass: the system double-click interval, max 0.4 s
    (0.4 s on a default Mac; shorter if System Settings → Mouse/Trackpad →
    Double-click speed is faster; on Windows the system double-click time,
    0.25–0.9 s). So a single click reacts that much later than before.
  - Right click (on a Mac also Control-click) opens the menu: the current track; Pause, Previous, Next, Ban;
    **Look up current song** (on the default lookup site) and **Copy current
    song** ("Artist – Title (Year)"); Genre; **Volume** (0–100 % in steps of
    10, the current value checked, kept in step with the window's slider);
    **Output** ("System default" and every output device, the current one
    checked; the list is read again each time the menu opens); Show window;
    Quit; and, greyed out at the bottom, the version.
- **Microphone in use** (Settings → Playback): while an app uses the microphone
  (a call or a meeting), the music is lowered (default; to the "Lowered volume"
  level, 20 % unless set, 0–80 %), paused, left alone, or fxmp **asks**: a
  notification "Microphone in use" and, in the window (also the mini player), a
  bar with **Lower / Pause / Ignore** (desktop notifications cannot carry
  buttons; clicking it opens the window). It asks once per call. Once the
  microphone has been free for 3 s, the volume comes back, or the music plays
  again; music that was already paused, or that you played again by hand during
  the call, is left as it is. On Windows, "Only these apps" (e.g. `teams, zoom`)
  limits it to those apps; macOS cannot tell which app it is. Nothing is
  recorded and no microphone permission is asked: macOS reports whether the
  input device is running (the orange dot), Windows which apps use the
  microphone (its microphone icon). The level can be set for "Lower the music"
  and "Ask", which use it. macOS 14.2 and later report which processes
  record, from any input (a call usually uses the headset's microphone, not the
  default input); older macOS versions only report whether the default input
  device runs, and cannot tell when it is also the default output (a headset).
- **Mini player**: the ▭ button next to 🚫 shrinks the window to the
  now-playing bar (title, position slider, ⏮ ⏯ ⏭ 🚫 and volume); ⤢ brings the
  full window back at its earlier size. It stays that way after a restart.
- **Closing the window** (red button, Alt+F4) keeps fxmp playing in the tray by
  default; Settings → "Closing the window keeps fxmp in the tray" (macOS: "in the
  menu bar") off makes it quit instead.
- **F8** is pause/resume, **F9** next (Control Center works too). On Windows the
  keyboard's and headset's media keys (Play/Pause, Next, Previous) work too, and
  the track shows in the media overlay next to the volume flyout.
- **Dock**: the app has a Dock icon. Closing the window (red button) only hides
  it: the music plays on and the Dock and menu bar icons stay. A click on the
  Dock icon brings the window back. Minimizing (yellow button) puts the window
  in the Dock as usual. **Cmd+Q** (or Quit in the menu bar menu) quits.
- **Version**: the **About** tab (the last one) shows the version, the commit
  it was built from, the build date, and the memory and CPU fxmp uses now (CPU
  as in the system's own monitor: of one core on macOS and Android, of the whole
  computer on Windows), with a link to the source code on
  GitHub (https://github.com/fx02/fxmp). A build without git (a source tarball)
  shows "unknown" as the commit.

## Known limitations

fxmp checks `catalog.db` at every start. A damaged one is kept as
`catalog.db.bad-<time>` and fxmp says so, takes over what can still be read (tracks,
bans, the playlist) and scans again for the rest. Damage met while fxmp runs is reported too, and handled at the next start. A crash writes its reason to the log.

Planned work is listed in [ROADMAP.md](ROADMAP.md).

- The app is not signed (see `xattr` above).
- Gapless is not sample-accurate (the handover between tracks is not exact to the sample).
- Listing the folder on the server takes 15–40 s and shows no progress.
- The first full scan (~59,000 files) takes roughly 25–75 min, but genres
  appear while it runs.
- After updating to the version that shows years, the next "Refresh library"
  reads the tags of every file again (once), which takes about as long as a
  first scan. Bans, failure counts, genre merges and the shuffle history are
  kept, and the library stays playable meanwhile.
- If a track is played before you answer the keychain prompt, tracks are
  skipped until the password is available.
- The first start after an update that changes the library's format updates
  it before the window and the menu bar icon appear (about a second for
  ~59,000 tracks, once).
- A scan served by the backup server treats a file it already knows with the
  same size as unchanged, whatever its date: a file changed on the backup
  without changing size is read again only by a scan from the main server.
- Windows: the tray icon is the coloured app icon (the macOS menu bar has a
  black-and-white glyph the system recolours), so it shows on light and dark
  taskbars alike.
