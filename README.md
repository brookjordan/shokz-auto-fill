# shokz-auto-fill

When a Shokz player, or any USB-storage player, is plugged in, this downloads a fresh
set of songs from [Navidrome](https://www.navidrome.org/) onto it (either random songs
from the whole library or a shuffled slice of a chosen playlist), keeps the two newest
lists, and ejects the device.

The fill itself is a shell script. What makes it more than `cp` and a plist is a macOS
rule that stops a background job writing to a removable volume, and the permission the
job needs first. That is documented in full further down.

There is also `docs.html`, a self-contained HTML version of this documentation.
No external assets, no network and no build step; open it directly in a browser.

## Requirements

- macOS
- [Homebrew](https://brew.sh), used to install `bash` and, if missing, `jq`
- A reachable Navidrome server and an account on it
- The player formatted as FAT32/exFAT and mounting under `/Volumes`

## Install

Double-click **`install.command`** (or run `./install.command`).

It asks for:

**Escape or Up goes back a question, Down moves forward to one you have already
answered, and Ctrl-C cancels. Backspace deletes, and pasting a URL works.** Every
answer is held in its own variable, so stepping back never costs you something you
typed later, and walking forward again offers what you had. `back` (or `<`) and `next`
(or `>`) do the same thing by name, which is what a script driving the installer sends;
at the password prompt only Escape, `<` and `>`, because a password can be any string.

The server and the login are asked for **first**, so the check they make possible can
run in the background while you answer the rest.

| Prompt | Notes |
| --- | --- |
| **Navidrome URL(s)** | One or more, space- or comma-separated, tried in order at fill time. Put a LAN address first for speed, then a remote one. Every URL is checked during install, because a dead fallback is worth finding now rather than on the day the working one goes away. |
| **Username** | Your Navidrome account, which need not match your macOS account. Asked for separately from the password, so a typo noticed at the password prompt is one `<` away from being fixed. |
| **Password** | Not echoed. Pressing Enter keeps a password you already entered. |
| **Device** | The volume name, i.e. the folder under `/Volumes`. Currently mounted volumes are listed with numbers, so you can pick one. |
| **Songs per fill** | Default 50. |
| **Music source (playlist)** | All songs (random), or a Navidrome playlist fetched from the server. Supports Tab autocomplete, substring filtering, numbered shortlists, and typo suggestions so you do not have to spell a playlist name from memory. Enter `0` or `random` to draw from the whole library. |

As soon as the login is in, **every URL is checked against the server in the
background** (and the playlist list is fetched from the first working URL) while the
device and song-count questions are asked. Nothing is written unless you continue.

It reports each URL as reachable + authenticated, reachable but rejected, or
unreachable, and offers to go back and fix the login or the URL list before opening the
playlist picker. Only the answer that was wrong is asked for again: fixing a URL does
not repeat the login, and neither repeats the device or the song count. If the check has
not finished by the time the questions run out, it says so and waits for it rather than
going quiet.

It then requests removable-volume permission, which macOS shows as a dialog. Click
Allow. See below for why this step exists.

## Updating an existing install

Just run `install.command` again. It detects the existing installation, shows what
is configured, and asks what to change:

```
An existing installation was found.
  config : ~/.config/shokz-auto-fill/config
  script : present
  agent  : loaded  (local.shokz-auto-fill)

Current settings:
  device     : MY_PLAYER
  url(s)     : http://navidrome.local:4533 https://music.example.com
  login      : youruser   password: stored
  source     : all songs (random)
  songs/fill : 50

What would you like to update?  (one number, several separated by spaces, or 'a')
  1) song count          (now 50)
  2) playlist / source   (now all songs (random))
  3) Navidrome URL(s)
  4) device              (now MY_PLAYER)
  5) login               (now youruser)
  6) reinstall script + LaunchAgent, and re-request volume permission
  a) all of the above
  q) quit without changing anything
```

Enter one number, or several such as `1 2`, or `a` for everything, or `q` to leave
things alone.

Because the script and the agent read the config at run time, a settings change takes
effect on the very next fill with no reload. If you pulled a newer version of the repo,
the installer also detects when the installed fill script differs from `./bin/auto_fill_shokz.sh`
and refreshes it automatically while preserving the existing LaunchAgent and volume
permission grant. The server is only re-checked if you changed the URL or the login (or
queried once for the playlist list if you updated the playlist).

Choose **6** when you want to reinstall the script and the agent themselves, for
example to re-request the removable-volume permission after a Homebrew `bash`
upgrade, which the caveat further down covers. On a first run the installer does
everything automatically.

## Uninstall

Double-click **`uninstall.command`**. It unloads and removes the LaunchAgent and
the installed script, and asks separately before deleting the config, which holds
the password). Music already on the device is never touched.

## What gets installed

| Path | Purpose |
| --- | --- |
| `~/Library/Application Support/ShokzAutoFill/bin/auto_fill_shokz.sh` | the fill script |
| `~/.config/shokz-auto-fill/config` | device, URLs, credentials (**mode 600**) |
| `~/Library/LaunchAgents/local.shokz-auto-fill.plist` | runs the script when `/Volumes` changes |
| `/tmp/shokz-auto-fill.log` | the job's own log, trimmed to the last 1000 lines |
| `~/Library/Application Support/ShokzAutoFill/logs/` | one install log per run, mode 600, credentials redacted |

### The install log

Every run writes a timestamped log next to the script, with `latest.log` pointing at the
newest. It is written for the question you ask after something breaks, so it records the
reasoning rather than the outcome.

Each configured URL gets a full trace: name resolution, whether the TCP port is open, the
curl exit code and what it means, timing for DNS, connect, TLS, first byte and total, the
response headers, an excerpt of the body, the Subsonic status, and a plain conclusion. The
conclusion distinguishes the cases that look alike from outside, such as a filtered port
against a host that accepts the connection and never answers.

```
  url              : http://navidrome.local:4533
  DNS              : address literal, no lookup needed
  TCP 4533         : open
  curl exit        : 28, timed out: no reply before the deadline
  timings          : code=000 connect=0.000232s tls=0.000000s total=16.006105s bytes=0
  conclusion       : the TCP connection opened and the server never replied
```

The log also records the environment, which interpreter was chosen and whether it is a
platform binary, the config and plist it wrote, the bytes of the script it installed, and
the permission probe. Tokens, salts and the password never appear, because a Subsonic
token with its salt is a working credential.

Run it as soon as the device is mounted:

```sh
launchctl kickstart -k gui/$(id -u)/local.shokz-auto-fill
tail -f /tmp/shokz-auto-fill.log
```

## Behaviour worth knowing

- On success the device is ejected with `diskutil eject`. Unplug it and listen.
- **Only the two newest lists are kept**; older numbered folders are deleted.
  Set `SONG_COUNT` in the config to change the size of each list.
- **Playlist mode shuffles and caps at `SONG_COUNT`.** When `PLAYLIST_ID` (or
  `PLAYLIST_NAME`) is configured, the fill script loads the playlist, shuffles its
  tracks, and downloads up to `SONG_COUNT` tracks (or the whole playlist if it is
  smaller). Both the ID and display name are stored: the ID survives renames and
  punctuation, and the name acts as a case-insensitive fallback lookup if the playlist
  is recreated. If the configured playlist is missing or empty, the fill aborts without
  deleting existing music.
- A run is guarded by a lock file at `/tmp/shokz-auto-fill.state`, taken with
  `set -o noclobber` so the test and the create are one step: two `/Volumes` events
  arriving together cannot both fill. The lock records the pid holding it, and only
  that run clears it. If a run is killed hard the lock is left behind — the log says
  so, and names the pid — and the recovery is to delete that file and replug. It is
  not cleared automatically, because deciding a lock is stale means reading it, and
  another run can take it between that read and the removal.
- If nothing can be downloaded, the script **aborts without deleting anything**,
  leaving the existing music in place.

---

## The macOS trap this works around

A background job cannot write to a removable volume on macOS without a permission the
job has to be able to ask for. This section is the reference for that.

**Symptom.** The job fires, finds the device, reaches Navidrome, fetches song IDs, then
every `mkdir` on the device fails:

```
mkdir: /Volumes/MY_PLAYER/auto-list/1: Operation not permitted
```

**Cause.** macOS gates removable volumes behind the TCC service
`kTCCServiceSystemPolicyRemovableVolumes`. When a LaunchAgent runs `/bin/bash`,
bash *is* the "responsible process", and `/bin/bash` is an Apple **platform binary**:

```sh
$ codesign -dvvv /bin/bash | grep Platform
Platform identifier=26
```

macOS will not grant TCC permissions to a platform binary, and cannot even ask:

```
Platform binary prompting is 'Deny' because: is Platform Binary
```

The denial is permanent and silent. An interactive shell does not hit it, because then
the responsible process is the *parent app*, such as Terminal, rather than bash. That is
why the same command works when you run it by hand.

**Fix.** Run the job under a shell that is *not* a platform binary, so macOS will
prompt and then grant:

```
AUTHREQ_PROMPTING: service=kTCCServiceSystemPolicyRemovableVolumes
                   subject=Sub:{/opt/homebrew/Cellar/bash/5.3.20/bin/bash}
...
Publishing <TCCDEvent: type=Create, service=kTCCServiceSystemPolicyRemovableVolumes,
            identifier_type=Path, identifier=/opt/homebrew/Cellar/bash/5.3.20/bin/bash>
```

Hence `brew install bash` and the shebang `#!/opt/homebrew/bin/bash`. Do not point
the agent at `/bin/bash`.

### The catch: the grant is keyed by path

For an unsigned binary macOS keys the grant by **path**, and it resolves symlinks.
The grant therefore binds to a versioned Homebrew path, so `brew upgrade bash`
moves it, the grant is lost, and the job fails as before.

Two ways to handle it:

1. **Re-run `install.command` after upgrading bash.** It repeats the permission
   probe, so the prompt comes back and the grant is re-created. (Default.)
2. **Pin bash** so its path never moves: `brew pin bash`. Durable, but you stop
   receiving bash updates.

If the job ever stops filling for no visible reason, check the log for
`Operation not permitted` and re-run the installer.

## Checks

Shellcheck and syntax run on every push. The installer suite is a local run: it needs a
mounted volume, Homebrew bash and `plutil`, and it hung on a GitHub macOS runner inside a
step that the logs did not identify, so it is deliberately not wired to CI until that is
understood. It passes here, and it is the only thing covering the installer's behaviour.

```sh
bash tests/run.sh      # the installer, end to end; runs tests/lock.sh and tests/fill.sh too
bash tests/lock.sh     # the fill script's lock, on its own
bash tests/fill.sh     # random + playlist track selection and fallbacks, on its own
shellcheck -S warning install.command uninstall.command lib/common.sh bin/auto_fill_shokz.sh tests/run.sh tests/lock.sh tests/fill.sh
```

`tests/run.sh` drives `install.command` end to end against fake Navidrome servers and a
stub `launchctl`. It covers the defects that have shipped here: a device name
containing a space being split into two menu entries, exhausted input making the
question loop spin forever, prompt input issues (a pasted URL being swallowed and
cancelling the run, and arrow-key bytes being stored inside the value), along with
playlist Tab autocomplete, ambiguous search shortlists, fuzzy typo suggestions,
apostrophe-safe config quoting, updating an existing install, and auto-refreshing a
stale fill script. Every run is bounded by a timeout, so a prompt loop fails the test
rather than hanging it.

`tests/lock.sh` extracts the lock block out of `bin/auto_fill_shokz.sh` and drives it,
so the test cannot drift from what ships. It covers the overlap that shipped: the lock
was tested with `[ -f ]` and then created with `touch`, so two `/Volumes` events
arriving together both got through, and each run cleared the lock on exit whether or
not it owned it.

`tests/fill.sh` extracts the track-selection block out of `bin/auto_fill_shokz.sh` and
drives it against `tests/fake-subsonic.py`, covering whole-library random fills,
playlist fills by ID capped to `SONG_COUNT`, playlists smaller than `SONG_COUNT`,
stale-ID name fallback via `getPlaylists.view`, and safe aborts for missing or empty
playlists.

The tests never touch the real launchd domain. `HOME` is a throwaway directory and the
stub `launchctl` is first on `PATH`, which is the lesson from a test that once unloaded a
real agent.

Not covered yet: the rest of the fill script. Its numbered-folder and download paths need
a mounted volume, so they get syntax and lint only; the lock is the part that can be
tested without one, and is. Nor does the installer suite use a pty, so the prompts are
driven through a pipe — the same reader a terminal uses, and the same key handling, with
the only difference being that a terminal is put into non-canonical, no-echo mode and the
installer writes the echo itself. What that leaves for a human eye after changing the
prompt functions is the echo, not the keys.

## Security

- The Navidrome password lives in `~/.config/shokz-auto-fill/config`, mode 600.
  It is **not** in this repo, and `config/config` is git-ignored as a backstop.
- The script builds a Subsonic token as `md5(password + salt)` per request rather
  than sending the password, and never prints it.
- If you are migrating from an older setup that kept the password in plain text inside
  a script, and that script was committed to git, treat the password as exposed.
  Rotate it on the Navidrome server, then re-run the installer to store the new one
  here.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Nothing happens on plug-in | `launchctl list \| grep shokz` says whether the agent is loaded. Check the volume name in the config too. |
| `Operation not permitted` in the log | The removable-volume grant is missing. Re-run `install.command` and allow the dialog. |
| Reaches the server but downloads 0 files | Check `ND_USER` / `ND_PASS`; the log prints the Subsonic status. |
| Fills, then leaves a partial folder | A run was interrupted. Delete the half-written numbered folder on the device. |
| `launchctl list <label>` says "could not find service" | The label is `local.shokz-auto-fill`. |
