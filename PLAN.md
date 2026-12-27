# MusicTrack Probe: plan

Status: **approved 2026-12-24**; milestone 1 done 2026-12-25; milestone 2 done; milestone 3 done 2026-12-27;
milestone 4 done 2026-12-26; milestone 5 skipped; milestone 6 written, see RESULTS.md.

A throwaway iOS app that answers three questions on a real iPhone: playlist sync, play and skip counts, and playback
control. It never contacts the MusicTrack server and never edits a playlist it didn't create.

## Decisions

| Topic | Choice |
|---|---|
| Repository | Public, `vibeszn/musictrack-probe` |
| Bundle ID | `com.vibeszn.musictrackprobe` |
| Project | XcodeGen 2.49.1 (pinned, checksum checked) and `project.yml` |
| Xcode | 27.2 on GitHub's `xcode-27` runner; fallback `macos-26` with Xcode 26.6 |
| Minimum iOS | 27.0, iPhone only |
| Signing | Apple Distribution certificate and App Store profile, made on Windows |
| Upload key | App Store Connect team key, **Developer** role |
| MusicKit token | Automatic. No MusicKit `.p8` in the app, repository or secrets |
| Dependencies | None in the app |

**Test devices:** iPhone 18 Pro Max (iOS 27.4 beta, 24D5036l, since milestone 2) and iPad Pro 13-inch M4 (iOS 27.4 beta), MacBook Pro M4 Pro
(release macOS, Music app only). AutoMix on, crossfade off, Use Listening History on.

**Beta caveat:** a failure on a beta could be a beta bug. Every log records the iOS build, and RESULTS.md will mark
surprising failures as "seen on a beta".

**Test albums**

| Album | Used for |
|---|---|
| To Pimp a Butterfly | Control: an ordinary album |
| Hybrid Theory (20th Anniversary Edition) | A large edition: disc and track order, similar titles |
| 02/06/16 AT&T Park San Francisco, CA | Expected to have no catalog version; the app checks this first |

## What being public exposes

- Code, this plan, RESULTS.md, build logs, and the bundle ID.
- **Your legal name, unless hidden.** On an individual membership, the certificate is named
  "Apple Distribution: Your Name (TEAMID)", and build tools print it. The workflow will mask the certificate name, your
  name and the team ID before building. The signed app and profile contain them too, so neither is ever saved as a
  downloadable artifact.
- Commit email: commits will use GitHub's no-reply address.
- Exported logs list your music. They go in `logs/`, which git ignores. RESULTS.md quotes only the lines it needs, and
  you review it before it is pushed.

## Screens

A plain tab bar. Every screen shows raw values and full error text (type, domain, code and description).

### 1. Playlist
- Create "MusicTrack Probe Playlist"; add an album; remove an album with `edit(_:items:)`; empty; refill.
- **Compare**: expected order against the order read back, with the first difference shown.
- **Find after reinstall**: finds the playlist when the saved ID is gone, then tries an edit to test ownership.
- **Library check**: confirms every song used is still in the library.

**Safety rule:** all writes go through one function. It refuses unless the name is exactly "MusicTrack Probe
Playlist" *and* the ID matches the saved one. After a reinstall, the description must also contain the probe's marker,
and you must confirm the playlist on screen. If two match, it stops.

### 2. Counts
- Choose an album. Each track shows MediaPlayer's `playCount`, `skipCount` and `lastPlayedDate` beside MusicKit's
  `playCount` and `lastPlayedDate`. "nil" and "0" are shown differently.
- **Snapshot** with a label, then **Compare** any two: what changed and when.
- **IDs**: `persistentID`, `playbackStoreID`, MusicKit ID, catalog ID and ISRC, plus how each track matched: ID, ISRC,
  title and length, or none.
- **Apple Music API IDs**: reads the same album through MusicKit's own Apple Music API request to get the `l.…` and
  `i.…` IDs MusicTrack stores. This tests matching without touching your server.
- A test label and an AutoMix on/off switch, which you set by hand because the app can't read that setting.

### 3. Playback
- Play an album from track 1; play an album next; add several albums in order; replace the queue with several albums.
- It sends the library's own tracks. A switch sends MusicKit's album object instead, because in the playlist test that
  brought in 20 songs that aren't in the library.
- The app predicts the queue and logs whether each song that starts is the one that should come next.
- Play turns shuffle off in the Music app, or track 1 might not come first.
- "Next" and "add" each have two buttons: MusicKit `insert`, and MediaPlayer `prepend`/`append`.
- After each action the app asks what the Music app's queue shows: **Right**, **Wrong** or a note. Apps can't read
  that queue.

### 4. Log
- Every action with timestamp, app build, iOS build, raw values and errors.
- **Export** through the share sheet as one JSON file. **Clear** asks first.
- Milestone 5 adds the background refresh list here.

## Files

```text
project.yml                      XcodeGen project, Info.plist values, version
PLAN.md  RESULTS.md  README.md
.gitignore                       logs/, *.p8, *.p12, *.cer, *.key, *.csr, *.mobileprovision, *.xcodeproj
.github/workflows/build.yml
ci/                              build scripts, and test/main.swift for the logic in Models.swift
Sources/
  ProbeApp.swift                 app and tabs
  Access.swift                   MusicKit and media library permission
  Library.swift                  finds albums in both frameworks, matches tracks
  PlaylistScreen.swift  PlaylistGuard.swift  PlaylistLogic.swift
  CountsScreen.swift  Snapshots.swift
  PlaybackScreen.swift  PlaybackLogic.swift
  LogStore.swift  LogScreen.swift
  Models.swift                   readings, track matching and snapshot comparison
  BackgroundRefresh.swift        milestone 5
  Assets.xcassets                1024 px app icon, no transparency
  PrivacyInfo.xcprivacy
```

## Workflow

One file, `build.yml`, with two jobs:

| Job | Starts when | Does | Secrets |
|---|---|---|---|
| `check` | A push changes the app, `project.yml` or the workflow | Compiles without signing | None |
| `testflight` | **You** click Run workflow, then approve | Signs, archives, uploads | From the `testflight` environment |

I can't compile Swift on Windows, so `check` catches mistakes before they cost you an upload.

- **Limits:** `check` stops after 15 minutes and `testflight` after 25. A newer push cancels an older `check`. Uploads
  queue instead of cancelling, so one is never cut off halfway.
- **Secrets:** the environment only accepts the `main` branch and needs your approval on each run. Nothing runs with
  secrets on a pull request. Actions are pinned to full commit hashes.
- **Signing:** certificate and profile go into a temporary keychain, deleted at the end even after a failure.
- **Upload:** `xcrun altool` with the API key. Its option names differ between Xcode versions, so the workflow checks
  `altool`'s help on the runner first.
- **Build number:** `run number.attempt`, so a re-run is never a duplicate.
- **On failure:** the full log stays readable, with names and secrets masked.

First-upload blockers handled in `project.yml`:

| Blocker | Setting |
|---|---|
| Apple Music permission | `NSAppleMusicUsageDescription` |
| Export compliance | `ITSAppUsesNonExemptEncryption` = false (the app adds no encryption of its own) |
| App icon | 1024 px, no transparency |
| Privacy manifest | Declares the app's use of UserDefaults |

## Your checklist

Keep every key, certificate and password out of the chat. If a step looks different from this, send me the wording
or a screenshot with nothing secret in it.

### A. Apple (can be done before any code exists)

1. **Agreements.** Open [App Store Connect](https://appstoreconnect.apple.com) → Business and accept any pending
   agreement. A pending one blocks new apps.

2. **App ID.** In [Identifiers](https://developer.apple.com/account/resources/identifiers/list), click **+** →
   App IDs → App.
   - Description: `MusicTrack Probe`
   - Bundle ID: **Explicit**, `com.vibeszn.musictrackprobe`
   - **App Services** tab: tick **MusicKit**, then Continue → Register

3. **Look for an existing certificate.** Open
   [Certificates](https://developer.apple.com/account/resources/certificates/list). If there is already an
   "Apple Distribution" one, leave it alone and tell me. Don't revoke it. It's only usable with its original private
   key, so we'd normally still make a new one.

4. **Make a certificate request.** Run these in PowerShell, one at a time, in the same window:

   ```powershell
   $dir = "$HOME\apple-signing"; New-Item -ItemType Directory -Force $dir
   ```
   ```powershell
   $ssl = "C:\Program Files\Git\usr\bin\openssl.exe"
   ```
   ```powershell
   & $ssl req -new -newkey rsa:2048 -noenc -keyout "$dir\dist.key" -out "$dir\dist.csr" -subj "/CN=MusicTrack Probe/C=US"
   ```

5. **Create the certificate.** Certificates → **+** → **Apple Distribution** → upload `dist.csr` → download it, and
   save it as `distribution.cer` in the `apple-signing` folder.

6. **Combine it with its key.** The last command asks you to invent an export password. Keep it in your password
   manager.

   ```powershell
   & $ssl x509 -inform DER -in "$dir\distribution.cer" -out "$dir\dist.pem"
   ```
   ```powershell
   & $ssl pkcs12 -export -inkey "$dir\dist.key" -in "$dir\dist.pem" -out "$dir\dist.p12" -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1
   ```

   The older encryption is deliberate: macOS can refuse OpenSSL 3's default format.

7. **Create the profile.** [Profiles](https://developer.apple.com/account/resources/profiles/list) → **+** →
   Distribution → **App Store Connect** → choose the MusicTrack Probe App ID → choose the new certificate → name it
   `MusicTrack Probe App Store` → download it, and save it as `probe.mobileprovision` in the same folder.

8. **App record.** App Store Connect → Apps → **+** → New App.
   - Platform iOS, name `MusicTrack Probe`, your language, bundle ID from step 2, SKU `musictrack-probe`, Full Access
   - If the name is taken, use any other. It doesn't affect the app.

9. **Upload key.** App Store Connect → Users and Access → Integrations → App Store Connect API → **Team Keys** → **+**.
   - Name `musictrack-probe-ci`, access **Developer** only
   - Download the `.p8` once (Apple won't offer it again) into the same folder
   - Note the **Key ID** and **Issuer ID** shown on that page
   - If the page first asks you to request API access, do that

10. **Internal tester.** In the app's **TestFlight** tab, click **+** beside Internal Testing. Name the group `Me`,
    tick **Enable automatic distribution**, and add yourself. Install Apple's TestFlight app on the iPhone.

### B. GitHub (after I create the repository, at the start of milestone 1)

11. **Add the secrets.** I create the repository and the `testflight` environment first. You then run these in the
    same PowerShell window as step 4 (otherwise run its first command again). They go straight to GitHub.

    ```powershell
    $to = @("--env","testflight","--repo","vibeszn/musictrack-probe")
    ```
    ```powershell
    [Convert]::ToBase64String([IO.File]::ReadAllBytes("$dir\dist.p12")) | gh secret set DIST_P12_BASE64 @to
    ```
    ```powershell
    [Convert]::ToBase64String([IO.File]::ReadAllBytes("$dir\probe.mobileprovision")) | gh secret set PROFILE_BASE64 @to
    ```
    ```powershell
    Get-Content -Raw (Get-Item "$dir\AuthKey_*.p8").FullName | gh secret set ASC_KEY_P8 @to
    ```

    These three ask you to paste the value into the terminal prompt:

    ```powershell
    gh secret set DIST_P12_PASSWORD @to
    ```
    ```powershell
    gh secret set ASC_KEY_ID @to
    ```
    ```powershell
    gh secret set ASC_ISSUER_ID @to
    ```

    Prefer the browser? Repository → Settings → Environments → testflight → Add environment secret.

12. **Each upload.** Repository → Actions → Build → **Run workflow** → approve it when GitHub asks.

13. **Clean up.** Once milestone 1 works, delete `dist.key`, `dist.csr` and `dist.pem`. Keep `dist.p12` and its
    password somewhere safe.

## Milestones

Each ends with a commit, and I wait for your go-ahead. Nothing counts as working until you confirm it on your phone.

### 1. Empty app on your iPhone
One screen showing the app name, version, build and iOS version. No music code.
**Done when** it builds, signs, uploads, installs through TestFlight and opens. No feature work before that.

**Result, 2026-12-25:** done. Build 3.1 opened on the iPhone, which was still on the iOS 27.3 beta (24C5037i).

- `check` runs: 58 s and 46 s.
- `testflight` run: 2 min 16 s, of which archive and export took 40 s and the upload 77 s.
- Upload finished at 00:58 Pacific and the app was open by 01:31, so Apple's processing plus installing took at most
  33 minutes. The exact processing time wasn't recorded.

### 2. Log, album picker and counts (question 2)
First because it only reads: nothing in your library can change. It also shows whether the AT&T Park album really has
no catalog version, which questions 1 and 3 depend on.
**Done when** all three albums load in both frameworks, two snapshots compare, and the log exports.

**Result, 2026-12-26:** done, build 5.2 on iOS 27.4 beta (24D5036l). Early findings, one try each unless noted:

- Full plays counted with AutoMix on and off, twice in a row, and in Airplane Mode. 5-second skips raised `skipCount`.
- MusicKit's play counts and dates matched MediaPlayer's. MusicKit has no skip count.
- `playParameters` in MusicKit carries both the `i.` ID and MediaPlayer's `persistentID` (all 254 track readings), and
  the `i.` ID equals the Apple Music API's. Apple doesn't document this.
- In Airplane Mode, MediaPlayer listed only the downloaded track. A missing track must never be read as "removed".
- Two plays on the Mac reached the iPhone with both count and date. The first took 60 to 119 minutes. The second ended
  Dec 26 at 11:33:31, was absent at 12:19:09 and present at 13:16:01; the library last changed at 12:56:44, so it
  probably took 46 to 83 minutes.
- No play on the iPad has raised a count on the iPhone yet, in three tries. "For Free?", noted as played at 11:26:55 on
  Dec 26, was still missing at 13:16:01, and at 01:18:55 on Dec 27, almost 14 hours after the play. For Papercut the new date arrived within two minutes, but the count stayed at 4.
  The Dec 25 play hadn't shown up 12 hours later, and which track it was isn't known. Cause unknown.
- One Apple Music API request returned an empty body; a later one worked.

- Skipping near the end counted as a play. Pausing near the end changed nothing. Dragging forward and letting the
  track finish also counted as a play, so a count doesn't prove the whole track was heard.

Read IDs for AT&T Park hung in build 5.2 and took 1.2 seconds in version 0.3. All 21 songs have an `i.` ID that matches
MusicKit's, and none has a catalog ID or ISRC.

Open: why iPad plays aren't counted on the iPhone. On Dec 26, after the 13:16 export, the Mac also showed 0 plays
for "For Free?", and the iPad had Sync Library and Use Listening History on. So the iPhone isn't the only device missing
it. The Dec 27 reading on the iPhone was unchanged, but the user then saw 1 play on the Mac. So the iPad's play did
reach another device, late, and wasn't on the iPhone at the last reading. iPad plays count as unreliable on this setup.

"Wesley's Theory" was skipped twice in the playback test, about 71 and 28 seconds in, and its `skipCount` stayed at 4 in
the Dec 27 reading. So a skip that late may not count. One track, not tested on purpose.

### 3. Playlist (question 1)
**Done when** you have run the playlist script below. Installing this build over milestone 2 is not the update test;
that needs a playlist made by an earlier build, so it happens when milestone 4 arrives.

**Result, 2026-12-26:** script steps 1 to 6 run on version 0.3, build 7.1. One run, on iOS 27.4 beta (24D5036l).

- All nine `edit` calls left exactly the expected tracks in the expected order, in MusicKit and MediaPlayer: adding,
  removing the middle album, reversing, emptying, refilling, and removing after a relaunch. Each took 1.3 to 3.1 seconds.
- AT&T Park's library-only songs worked like the others.
- **`add` with an album object is not safe for syncing.** Hybrid Theory should have added the 60 tracks in the library.
  It added 80, including all 20 of disc 2, which isn't in the library. The next `edit` removed them.
- Apple's server matched exactly 8 seconds after the last edit. The iPad and Mac showed the right two albums in the right
  order when checked 2.5 and 3 minutes after it. How long they took wasn't measured.
- All 97 library songs used were still in the library, and its size was unchanged at 60,236 songs. So the 20 extra songs
  don't seem to have been added to it.
- Apple's API marked the new playlist `isPublic: true`. The app didn't ask for that.

- **After a TestFlight update:** version 0.4, build 9.3, removed an album from the playlist that 0.3 made. Exact match
  in both frameworks, 2.0 seconds.

- **After deleting and reinstalling the app (Dec 27, same build):** the app found the playlist, with the same ID, and
  `edit` replaced its contents with AT&T Park. Exact match, 21 tracks, 1.9 seconds.
- **`add` with the album object, repeated:** the same 20 Reanimation tracks came in again (101 tracks instead of 81). The
  next `edit` removed them. They had the same `persistentID`s as the first time but new `i.` IDs.

`testflight` run: 2 min 21 s. The app was open 25 minutes after the upload finished.

### 4. Playback (question 3)
**Done when** you have run the playback script, and the playlist update test.

**Result, 2026-12-26:** the whole script run on version 0.4, build 9.3. One run, on iOS 27.4 beta (24D5036l). Apps can't
read the Music app's full queue, so "right" means the user compared it by eye. The log confirms the songs that started.

- All 13 actions were accepted without an error, and the user marked all 13 right: Play, Next, End and Play all in order
  with MusicKit, the same with MediaPlayer, and three with MusicKit's album object.
- After each Next, skipping once in the Music app started Creeping Death, as predicted.
- AT&T Park's library-only songs worked with every method.
- Speed, including reading the album from the library:

| Action | MusicKit, library tracks | MediaPlayer |
|---|---|---|
| Play 16 tracks | 1.5 s | 0.4 s |
| Next, 21 tracks | 1.0 s | 0.03 s, not confirmed by the framework |
| End, 60 tracks | 2.9 s | 0.07 s, not confirmed by the framework |
| Play 21 tracks | 1.2 s | 0.2 s |
| Play 97 tracks | 5.1 s | 0.4 s |

- MediaPlayer's `prepend` and `append` return at once and report no errors, so a failure would be silent.
- The album object was quick (0.2 to 0.6 s). For Hybrid Theory it queued only the library's 60 tracks: the user saw no
  Reanimation tracks. The playlist test's `add` did bring them in, so library tracks are still the safer choice.
- Force-quitting the probe: 86 seconds after AT&T Park started, a fresh launch found the second song current. The user
  had scrubbed to about 15 seconds before the end, and says the music kept playing with the probe closed. So the queue
  outlives the app and moves on by itself.
- Next after stopping the music: accepted and marked right. The Music app still had its old song and queue. Next doesn't
  start playback. The log can't show whether the Music app had been force-quit.
- Just after a skip, MusicKit can still name the old song while MediaPlayer names the new one.
- Not tested: Next on a completely empty queue, and Play with shuffle already on.

`testflight` run: 2 min 46 s. The app was opened 27 minutes after the upload job finished.

### 5. Background refresh (optional): skipped
Skipped by the user's decision on 2026-12-26: none of the three questions depends on it. Whether iOS runs a background
refresh often enough to be useful stays untested.

### 6. RESULTS.md
Written from your exported logs. No further build.

## Test scripts

### Counts
Start each test from the **Music app**, using a different track each time. Take a snapshot before and after, wait a
minute after each play, and take another if nothing changed.

| # | Do this | What it tells us |
|---|---|---|
| 1 | Play one track fully, AutoMix **on** | Whether AutoMix blocks counting (reported on iOS 26) |
| 2 | Play one track fully, AutoMix **off** | The baseline |
| 3 | Skip after about 5 seconds | Whether `skipCount` rises |
| 4 | Skip about 10 seconds before the end | Whether that is a skip, a play or neither |
| 5 | Play a track fully twice | Whether replays count |
| 6 | Play a downloaded track in Airplane Mode; snapshot offline, then online | Offline plays |
| 7 | Play a track on the Mac, and another on the iPad; snapshot after 5 minutes, 1 hour and the next day | Plays elsewhere |
| 8 | Repeat 2 and 3 with an AT&T Park track | Library-only songs |

If test 1 fails and test 2 works, AutoMix is a real limit for you, as you normally leave it on.

### Playlist
The app compares by itself after every change, with both MusicKit and MediaPlayer.

1. Create it, then add all three albums with **edit**. AT&T Park goes in the middle.
2. Remove the middle album: are the rest in order? Then reverse the album order.
3. Empty it, then refill it. Add the last album with **add** instead of edit.
4. Close and reopen the app, then edit.
5. Check the iPad and Mac: do the removals show, and how long did they take?
6. Library check: is every song still in your library?
7. After the next TestFlight update, edit again.
8. **Export the log first, because deleting the app deletes it.** Delete, reinstall, find the playlist, then edit.

If a step fails with all three albums, repeat it without AT&T Park. That shows whether library-only songs caused it.

### Playback
First repeat the playlist update test: remove an album in 0.4 from the playlist that 0.3 made.

Then run steps 1 to 5 with MusicKit, and again with MediaPlayer. Answer Right or Wrong after each action. Put the three
albums in the Playback list in this order: To Pimp a Butterfly, AT&T Park, Hybrid Theory.

1. Play To Pimp a Butterfly.
2. Next on AT&T Park. Skip once in the Music app: Creeping Death should start.
3. End on Hybrid Theory.
4. Play on AT&T Park.
5. Play all in order.

Once each:

6. With MusicKit and the album object on, play Hybrid Theory: does disc 2 (Reanimation) appear?
7. Play AT&T Park, then force-quit the probe mid-song. Does the music continue and reach the next track? Reopen the
   probe afterwards so it logs the song.
8. Stop the music and force-quit the Music app, then use Next on AT&T Park.

## Time and cost

These were guesses made before milestone 1. Its real runs were shorter: about 1 minute for `check`, 2 to 3 for
`testflight`.

| | Runs | Minutes each | Total |
|---|---|---|---|
| `check` | about 25 | about 3 | 75 |
| `testflight` | about 10 | about 7 | 70 |
| **All** | **35** | | **about 145 macOS minutes** |

- **Cost: $0.** Standard runners are free for public repositories, and none of this touches MusicTrack's allowance. If
  the repository were private, it would be about $9 at $0.062 per minute.
- Apple also processes each upload before TestFlight offers it. I'll record that wait for RESULTS.md.
- After two failed attempts at the same problem, I stop and tell you.

## Risks

| Risk | Response |
|---|---|
| The Developer key can't upload | Show you the error first. The next step up is App Manager, not Admin |
| MusicKit can't edit library-only songs | A finding, not a bug: record the error and test without them |
| Adding to the Music app's queue isn't allowed | Test replacing the whole queue instead |
| The iOS beta misbehaves | Repeat on a later beta before calling it a "no" |
| A runner image drops Xcode 27.2 | Move to the nearest stable 27.x |

## When it's over

Revoke the upload key and the distribution certificate (if nothing else uses it), delete the GitHub secrets, delete
"MusicTrack Probe Playlist", and archive the repository. I'll list the exact steps in RESULTS.md.
