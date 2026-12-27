# MusicTrack Probe: results

Tested December 25–27, 2026, on an iPhone 18 Pro Max running the iOS 27.4 beta (24D5036l), with app versions 0.2 to 0.4.

| Question | Answer |
|---|---|
| 1. Can the app keep its own playlist exactly matched to a list of albums? | **Yes** |
| 2. Do play and skip counts tell a finished track from a skipped one? | **Partly** |
| 3. Can the app replace the "MusicTrack Play" and "MusicTrack Play Next" Shortcuts? | **Yes** |

**Recommendation: build the companion app, but keep it small.** Start with playback, then the playlist. Use the phone's
play counts as extra evidence, not as the only record.

**How far to trust this:** one iPhone, one beta, three albums, and mostly one run per test. "Confirmed by eye" marks
results that rest on what the user saw rather than on the log.

## 1. Playlist sync: yes

`MusicLibrary.edit(_:items:)`, given the library's own tracks, left exactly the right tracks in the right order all 12
times. Each result was read back through both MusicKit and MediaPlayer. Each edit took 1.3 to 3.1 seconds.

| Test | Result |
|---|---|
| Add three albums, remove the middle one, reverse the order | Exact match each time |
| Empty, then refill | Exact match |
| Edit after closing and reopening the app | Exact match, 76 tracks |
| Edit after a TestFlight update (0.3 to 0.4) | Exact match, 16 tracks |
| Edit after deleting and reinstalling the app | Exact match, 21 tracks. iOS still let the app edit it |
| Songs with no Apple Music catalog version (AT&T Park, 21 tracks) | Worked like any others |
| Removals reach other devices | Apple's server matched 8 seconds after an edit. The iPad and Mac were right when checked about 3 minutes after it (confirmed by eye) |
| Songs stay in the library | All 97 still there, and the library stayed at 60,236 songs |

From the log, after the reinstall:

```text
01:21:44 Found 1 with our name
01:22:05 Compare after: Add 02/06/16 AT&T Park San Francisco, CA with edit. MusicKit: Exact match, 21 tracks (21 by ID)
```

**Don't use `add(_:to:)` with an album object.** Both times it was tried with Hybrid Theory, it added 80 tracks instead
of 60: the extra 20 were disc 2 (Reanimation), which isn't in the library. The next `edit` removed them. `add` with
individual tracks wasn't tested, so either the call or the album object could be the cause.

## 2. Play and skip counts: partly

A play finished on the iPhone itself was counted every time. But a count doesn't prove the whole track was heard, and
plays on other devices arrive late or not at all.

| Test on the iPhone | Result |
|---|---|
| Full play, AutoMix on and off | Play count +1 each time |
| Full play twice in a row | +2 |
| Full play in Airplane Mode | +1 |
| Skip after about 5 seconds | Skip count +1, play count unchanged (two tracks) |
| Skip about 10 seconds before the end | Counted as a **play** |
| Drag forward and let the track finish | Counted as a **play** |
| Pause near the end | Nothing |
| Skip after about 28 and 71 seconds | Skip count unchanged at the next reading (one track, noticed by chance) |

| Test on another device | Result |
|---|---|
| Two plays on the Mac | Both arrived with count and date. One took 60 to 119 minutes, the other probably 46 to 83 |
| Three plays on the iPad | None raised a count on the iPhone |

The clearest iPad case is "For Free?", played on December 26 at 11:26. The iPhone still showed 0 plays at 01:18 the next
day, almost 14 hours later, and the Mac also showed 0 that day (confirmed by eye). So the play wasn't seen on either
device, and the iPhone isn't the only one missing it. Another iPad play updated the track's last-played date on the
iPhone within two minutes, but not its count. The cause is unknown, and the iPad's own count wasn't checked.

**MusicKit and MediaPlayer agree.** Play counts matched in all 3,806 readings. Dates matched to the second, except one
old date that was a second apart, so compare dates with a little slack. MusicKit has no skip count and drops fractions
of a second.

### Matching tracks to MusicTrack

| ID | Where it appears | Use |
|---|---|---|
| `i.…` library ID | MusicKit's track ID; equals the Apple Music API's | **Best match**: the kind MusicTrack stores as `LibrarySongId` |
| `persistentID` | MediaPlayer; also inside MusicKit's `playParameters` | Joins the two frameworks on the phone |
| Catalog ID | Both, as MediaPlayer's `playbackStoreID` | Good fallback, but library-only songs have none |
| ISRC | Missing from MusicKit's library tracks; available through the API's catalog data | Not usable directly on the phone |
| Album ID | MusicKit's isn't MusicTrack's `l.…` ID | Match albums through their tracks |

Every track checked lined up, including AT&T Park's. Apple doesn't document the `persistentID` inside `playParameters`,
so it could change. The probe never contacted MusicTrack: this compares kinds of ID, not the server's actual data.

## 3. Playback control: yes

All 13 actions ran without an error, and the user marked the Music app's queue right after every one (confirmed by eye).
The log confirms the songs that started.

| Test | Result |
|---|---|
| Play an album from track 1 | Worked, including AT&T Park |
| Play an album next | Worked. One skip started its first song, as predicted |
| Add an album to the end | Worked |
| Play three albums in order (97 tracks) | Worked |
| Close the app while music plays | Music continued and moved to the next song by itself |
| Add next after stopping the music | Worked, but doesn't start playback |

| Speed | MusicKit | MediaPlayer |
|---|---|---|
| Play 16 tracks | 1.5 s | 0.4 s |
| Play 97 tracks | 5.1 s | 0.4 s |
| Play 21 tracks next | 1.0 s | 0.03 s, not confirmed by iOS |

MediaPlayer is faster, but its "next" and "add to end" calls report no errors, so a failure would be silent.

## What a real app must handle

**Playlist**
- Sync by rebuilding the whole list with `edit` and library tracks, then read it back and compare.
- Create a new playlist. Apple says apps can only edit playlists they created, so the existing "MusicTrack Listening",
  made by the Mac Shortcut, probably can't be reused. That wasn't tested, on purpose.
- Save the playlist's ID, and keep a marker in its description so it can be found again after a reinstall.
- Apple's API reported the new playlist as public, though the app never asked for that. Check this before real use.
- Never treat every `i.…` ID in a playlist as permanent: the Reanimation tracks got new ones the second time.

**Counts**
- Never read a missing track as "removed". In Airplane Mode the phone listed only downloaded songs.
- Treat a higher play count as good evidence of a play, and an unchanged one as "unknown", not "not played".
- Don't rely on skips. Later skips may not count, and two songs gained a skip nobody intended.

**Playback**
- The app can read only the current song, not the queue, so it can't show or check what comes next.
- Turn shuffle off before playing an album, or track 1 may not come first.
- Right after a skip, MusicKit can briefly name the old song.

**Running it**
- Permission must be granted again after a reinstall.
- TestFlight builds expire after 90 days, so a companion app needs a new upload at least that often.
- Put a time limit on Apple Music API requests: one returned nothing, and another reading hung until it was rewritten.

## Not tested

- "Play next" with a completely empty queue, and Play with shuffle already on.
- Background refresh: skipped, as none of the three questions depended on it.
- Release versions of iOS 27, an iPad app, very long playlists, and lists of many albums.

## Build time and cost

| | Result |
|---|---|
| Compile check | 46 to 92 seconds |
| Build, sign and upload | 2 min 16 s to 2 min 46 s |
| Starting the upload to opening the app | About 32 minutes (0.3) and 35 minutes (0.4), including Apple's processing and installing |
| macOS time used | **15.6 minutes** over 9 completed jobs; 20 if each job is rounded up |
| Cost | **$0**, as the repository is public. About $1.25 at the private rate of $0.062 per minute |

The first estimate was 145 minutes. No finished build failed to compile or upload.

**The real delay was waiting for a Mac.** 6 of 15 attempts never got one of GitHub's `xcode-27` runners, and each gave
up after 15 minutes. With two failed attempts, 0.4 took about 1 hour 45 minutes from the first try to opening on the
phone. The figure in the table counts only its successful attempt.

## Recommendation

**Build it, with the container staying as the database and 24/7 tracker.** Playback and playlist sync both worked with
library-only songs, and everything can be built from Windows. The app shouldn't replace the server's tracking: counts
from other devices are too slow and incomplete, and nothing here shows the app could run reliably in the background.

**Include first, in this order:**

1. **Play, Play next and Add to end** for albums from Currently Listening and Backlog. This replaces both Shortcuts. Use
   MusicKit with library tracks, because it reports errors. If long queues feel slow, try MediaPlayer for Play only.
2. **Currently Listening playlist.** A new playlist made by the app and synced while the app is open, so the Mac Shortcut
   is no longer needed.
3. **Play counts as a second opinion.** When the app opens, send higher counts and newer dates to MusicTrack to fill in
   plays it missed. Suggest finished albums, but don't mark them by itself, and never uncheck a track.

**Leave out for now:** skip detection, background sync, an iPad version, and rebuilding the rest of the web interface.

**Before starting:** test that MusicTrack's stored `i.…` IDs match the phone's for a sample of real albums, and decide
how the app will sign in to the server.

## Clean-up

Nothing here has been done yet. Keep the certificate if you build the companion app, because it works for any of your
apps.

1. In the Music app, delete **MusicTrack Probe Playlist**. Choose to delete the playlist only, not its songs.
2. Delete the probe from the iPhone.
3. App Store Connect → Users and Access → Integrations → Team Keys: revoke `musictrack-probe-ci`.
4. Apple Developer → Profiles: delete `MusicTrack Probe App Store`. Then, only if nothing else uses it, revoke the Apple
   Distribution certificate under Certificates.
5. Delete the GitHub secrets:

   ```powershell
   "ASC_ISSUER_ID","ASC_KEY_ID","ASC_KEY_P8","DIST_P12_BASE64","DIST_P12_PASSWORD","PROFILE_BASE64" | ForEach-Object { gh secret delete $_ --env testflight --repo vibeszn/musictrack-probe }
   ```

6. Archive the repository, which makes it read-only:

   ```powershell
   gh repo archive vibeszn/musictrack-probe
   ```
