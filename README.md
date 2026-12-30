# Liderally

**A macOS video wallpaper that starts from frame one when you open the lid. Literally that.**

I wanted an animated wallpaper with an actual opening scene: the screen is dark, something wakes up, and the rest of the loop takes it from there. It's a great idea right up until macOS gets involved. Video wallpapers pause when you leave and resume when you come back, so I'd open my laptop and land at second 31 of a 48-second loop, long after the good part.

The app I was using resumed too, and I couldn't find a setting to change it. So I did the proportionate thing and built a wallpaper app around a single `if`.

## The rule

| What happens | What the video does |
|---|---|
| You physically open the lid | Starts over from the first frame |
| You lock or unlock with the lid open | Carries on from where it was |
| The display sleeps and wakes with the lid open | Carries on from where it was |
| Anything at all, on an external display | Ignores the lid |

That's the feature. If your wallpaper is a seamless loop with no beginning, you don't need this app. If yours has an entrance, you might be the second person who does.

## How it works

- A display wake or an unlock isn't the same thing as opening the lid. `LidMonitor` watches the clamshell state on the power management root domain, which reports the lid itself.
- When the lid closes and the display goes to sleep, the renderer rewinds and holds the first frame. The aim is to have it ready when the lid opens, with no flash of wherever the video was before.
- Everything goes through one pure reducer (`PlaybackModel.swift`), so the table above is also a set of unit tests.

[PLAYBACK-STATE.md](PLAYBACK-STATE.md) has the details, [REFERENCE.md](REFERENCE.md) the architecture and troubleshooting.

## Status

Early, and built for one laptop: mine. It compiles and the unit tests pass. The lid behaviour still needs proper testing on real hardware, so treat this as a work in progress.

It also relies on Apple's private `WallpaperExtensionKit`, so any macOS update can break it.

## Build

You need macOS 26 or later, Xcode, and a signing identity. There are no prebuilt downloads.

```sh
xcodebuild -project Liderally.xcodeproj -scheme Liderally -configuration Release \
  -derivedDataPath build CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM=<your team id> build
```

Copy `build/Build/Products/Release/Liderally.app` to `/Applications` and open it. Add a video in the Library, then pick it in **System Settings → Wallpaper**.

## Credits

Liderally is built on [Phosphene](https://github.com/kageroumado/phosphene) by kageroumado, which does the genuinely hard part: getting your own videos into the macOS wallpaper pipeline. Most of the code comes from there.

On top of it I added the lid behaviour, and took out what I don't need: Wallpaper Engine import, the self-updater and the usage reporting. Please don't report Liderally bugs to Phosphene.

MIT. See [LICENSE](LICENSE).
