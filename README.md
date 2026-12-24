# Finlet for iPhone, iPad and Apple TV

<img src="MovieTime/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="96" alt="Finlet app icon">

A family-friendly [Jellyfin](https://jellyfin.org) client in Swift and SwiftUI. I built it so
young kids can find and play their own shows, and so parents decide what they can see.

This is a personal project that I use at home. It isn't on the App Store, and it isn't
affiliated with the Jellyfin project. There is also a
[version for Android TV](https://github.com/soccerdude288/finlet-android).

## What it does

- **Profiles for the whole family.** Each person has their own Jellyfin account, picture and
  place in every show. Kids get a simpler app; grown-ups get the full one.
- **Parental controls in the app.** Each kid has a rating limit. Movies and shows with no
  rating are hidden from kids, and box sets are judged by what is inside them. There is a
  bedtime cutoff, a sleep timer, a parent PIN and a viewing report.
- **Playback that recovers.** The app direct plays or remuxes when it can. A watchdog follows
  the player and steps in when a stream stalls.
- **The usual comforts.** Skip intro, up next, chapters, scrubbing previews, subtitles and audio
  tracks, and downloads for offline watching.
- **Read aloud.** Titles can be spoken for kids who can't read yet.
- **More than one address per server.** Save a home address and an away address, and the app
  uses whichever answers.
- **Live TV** with a guide, in the two newer apps. It plays through VLCKit because broadcast
  MPEG-2 video doesn't play in Apple's player.
- **A video store.** An optional 3D rental shop, drawn with RealityKit and stocked from your own
  library. Walk the aisles and pick a case off the shelf.

## Three apps, one core

| Scheme | Runs on | What it is |
|---|---|---|
| `MovieTime` | iPhone and iPad, iOS 16 or later | The first app, for devices that can't run the new ones. Hand-drawn interface, Google Cast, Siri, Spotlight and a Home Screen widget. No Live TV |
| `Finlet` | iPhone and iPad, iOS 27 | The rebuild, using the system's own navigation and controls. Google Cast and Live TV |
| `FinletTV` | Apple TV, tvOS 27 | The Apple TV app, driven by the Siri Remote. Live TV |

All three show the name Finlet. MovieTime was the project's first name, and it is still the name
of the Xcode project, the shared folder and the client the Jellyfin server sees. In comments,
"the 16 app" means `MovieTime` and "the fork" means `Finlet` and `FinletTV`.

| Path | What it holds |
|---|---|
| `MovieTime/Core/` | Shared by every app: Jellyfin client, downloads, playback decisions, parental rules, the store's layout |
| `MovieTime/App/` | App state (`AppStore`). Mostly shared |
| `MovieTime/UI/` | The iOS 16 app's screens, plus the shared cards, player engine and 3D store |
| `Finlet/`, `FinletTV/` | The two newer apps' own screens |
| `MovieTimeWidget/` | The iOS 16 app's widget |
| `*Tests/`, `*UITests/` | Unit tests and UI tests |
| `scripts/` | SDK downloads, mock server, test runner and icon drawing |

`project.yml` lists exactly which files each app shares.

## Building

You need an Apple silicon Mac, Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`).

```sh
scripts/fetch-googlecast.sh   # Google Cast, for MovieTime and Finlet
scripts/fetch-vlckit.sh       # VLCKit, for Finlet and FinletTV (a 910 MB download)
xcodegen generate
open MovieTime.xcodeproj
```

Both scripts check what they download against a pinned hash.

The simulator needs no signing setup. For a real device, copy
`Config/Signing.example.xcconfig` to `Config/Signing.xcconfig` and fill in your bundle ID and
team. The iPhone and iPad apps also ask for Apple's multicast entitlement, which finds servers on
your network. Apple grants it on request. Without it, remove that key from `project.yml` and type
the server's address.

## Tests

```sh
scripts/test-all.sh --quick   # unit tests for all three apps
scripts/test-all.sh           # adds the UI tests, against the mock server
```

`MovieTime.xcodeproj` is generated from `project.yml` and kept in git because Xcode Cloud needs it.
Run `xcodegen generate` and commit the result whenever you add, move or remove a file.

On Xcode Cloud, `ci_scripts/ci_post_clone.sh` fetches the SDKs. Use the `MovieTimeUnit`, `Finlet`
and `FinletTVUnit` schemes there: they run the unit tests alone, without the mock server.

`test-all.sh` expects the iOS 26.5, iOS 27.0 and tvOS 27.0 simulators, with the device names at the
top of the file. `scripts/mock_jellyfin.py` is a small made-up Jellyfin server that uses only the
Python standard library, so you can try the apps without a server of your own.
`scripts/jellyfin_smoke.py` replays the app's main requests against a real server and reports any
answer the app couldn't use. It only reads.

## Good to know

- The apps accept plain `http://` servers, because many home servers have no certificate.
- The rating limits, bedtime and PIN are enforced in the app. Set limits on the Jellyfin account
  too, because the server doesn't know about the app's own rules.
- With no PIN set, the grown-up gate is a multiplication question. It stops small children, not
  older ones.
- VLCKit 4 is an alpha release. I use it for Picture in Picture, which version 3 doesn't have.
- The apps read launch arguments (`--mt-*`) for tests and screenshots. The ones that create a
  session or set a PIN aren't in release builds.

## License

[MIT](LICENSE). Google Cast and VLCKit aren't included and have their own licenses. See
[third-party notices](THIRD_PARTY_NOTICES.md).
