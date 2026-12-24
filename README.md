# MusicTrack Probe

A throwaway iOS app that tests what MusicKit and MediaPlayer can really do on an iPhone: keeping a playlist in sync,
reading play and skip counts, and controlling the Music app. See [PLAN.md](PLAN.md).

Built on Windows: XcodeGen makes the Xcode project on a GitHub Actions runner, and builds reach the iPhone through
TestFlight. Pushes only compile the app. Uploads are started by hand and need approval.
