<div align="center">

<img src="docs/images/app-icon.png" width="128" alt="HDTV Mate app icon">

# HDTV Mate for macOS

**Free over-the-air TV on your Mac.** ATSC 1.0 and NextGen TV (ATSC 3.0), live, paused, recorded,<br>
with the GTMedia HDTV Mate USB tuner and a native, cinema-style Mac app.

[![Download](https://img.shields.io/github/v/release/ALM0GI0/HDTV-Mate-macOS?label=download&color=0A84FF&style=for-the-badge)](https://github.com/ALM0GI0/HDTV-Mate-macOS/releases/latest)
&nbsp;
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-1c1c1e?style=for-the-badge&logo=apple&logoColor=white)
&nbsp;
![Apple Silicon and Intel](https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-native-1c1c1e?style=for-the-badge)
&nbsp;
[![License: MIT](https://img.shields.io/badge/license-MIT-30d158?style=for-the-badge)](#license)

[**Download**](#download) &nbsp;·&nbsp; [Features](#features) &nbsp;·&nbsp; [Screenshots](#screenshots) &nbsp;·&nbsp; [What's new](#whats-new) &nbsp;·&nbsp; [Build from source](#build) &nbsp;·&nbsp; [Troubleshooting](#troubleshooting)

<br>

<img src="docs/images/main-window.png" width="900" alt="The HDTV Mate window: a dark channel list with colored station tiles on the left, favorite channels as large tiles in the middle, signal details on the right, and a floating glass control bar at the bottom">

</div>

<br>

<a id="features"></a>

## ✨ Features

<table>
<tr>
<td width="50%" valign="top">

### 📺 Live TV, edge to edge
ATSC 1.0 and **NextGen TV (ATSC 3.0)** in one channel list. The picture fills the window, the controls float over it in glass and fade away while you watch, and full screen is a double-click away.

</td>
<td width="50%" valign="top">

### ⏯️ Pause & rewind live TV
Pause the game and pick up where you left off, jump back 10 seconds, skip ahead 30, and catch up to live. The buffer lives on disk, up to two hours.

</td>
</tr>
<tr>
<td valign="top">

### ⏺️ Record anything
Save to your Movies folder, any folder, or the **SD card in the HDTV Mate itself**. Recordings become MP4s that play in QuickTime. Older MPEG-2 channels are converted with the Mac's hardware encoder.

</td>
<td valign="top">

### 🗓️ Program guide
A real grid guide from the stations' own listings, often days ahead. It updates on its own while you watch and while the tuner is idle.

</td>
</tr>
<tr>
<td valign="top">

### 📶 Signal details for aiming your antenna
A large SNR gauge you can read from across the room, plus live signal, bitrate and error tiles with mini charts while you turn the antenna. Click the signal bars (or press ⌥⌘I) and the panel opens beside the picture.

</td>
<td valign="top">

### 🎧 Languages & captions
Choose between the station's audio tracks (English, Spanish, French, described video). Closed captions work on **both ATSC 1.0 and NextGen TV**, in one clean style, and every channel starts in your Mac's language.

</td>
</tr>
<tr>
<td valign="top">

### ⌨️ Made for the keyboard
Type a channel number like `13.1` to tune it. **Space** pauses, **← →** skip, **⌘[** goes back to the last channel. Media keys and Now Playing work too.

</td>
<td valign="top">

### 🍎 A real Mac app
Native SwiftUI on Apple Silicon and Intel, with a dark cinema look, station tiles and a right-click menu on the picture. It handles sleep, unplugging the tuner and a full disk gracefully.

</td>
</tr>
</table>

<a id="screenshots"></a>

## 📸 Screenshots

<table>
<tr>
<td width="70%" align="center"><img src="docs/images/program-guide.png" alt="Program guide: channels with colored tiles down the side, shows across a timeline, the ones on now highlighted in blue with a progress line"><br><sub><b>Program guide</b>: what's on now is highlighted, double-click to watch</sub></td>
<td width="30%" align="center"><img src="docs/images/signal-details.png" alt="Signal details panel: a green ring reading 30.7 dB SNR, Excellent, with tiles for signal level, SNR, bitrate and bit errors"><br><sub><b>Signal Details</b>: aim the antenna by the numbers</sub></td>
</tr>
</table>

<a id="whats-new"></a>

## 🆕 What's new

- **0.4.3**: Signal details open beside the picture instead of covering the controls in smaller windows, and the button at the top shows the same signal bars as the one in the controls.
- **0.4.2**: Captions on ATSC 1.0 channels no longer pile up or repeat after you skip back.
- **0.4.1**: The toolbar buttons sit at the top left on every version of macOS.

See the [Releases page](https://github.com/ALM0GI0/HDTV-Mate-macOS/releases) for the full notes of every version.

<a id="download"></a>

## ⬇️ Download

1. Grab the latest release from the **[Releases page](https://github.com/ALM0GI0/HDTV-Mate-macOS/releases/latest)**:

   | Your Mac | Download |
   |---|---|
   | Apple Silicon (M1, M2, M3, M4…) | `HDTV-Mate-Apple-Silicon.dmg` |
   | Intel | `HDTV-Mate-Intel.dmg` |

   Not sure which one you have? Apple menu → **About This Mac**: "Chip: Apple M…" means Apple Silicon.

2. Open the DMG and drag **HDTV Mate** onto **Applications**.
3. Plug in the HDTV Mate and an antenna, open the app and click **Scan**.

> [!NOTE]
> **First launch:** the app isn't notarized by Apple, so macOS blocks it the first time. Open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway** (on macOS 13 and 14 you can also Control-click the app and choose **Open**).

> [!TIP]
> **Sound on NextGen TV channels:** ATSC 3.0 uses Dolby AC-4 audio, which macOS can't decode. Install the open-source decoder once from **Settings → Tuner → Install AC-4 Decoder** (needs Apple's command line tools). For slightly better ATSC 3.0 reception, you can also import the stock firmware from GTMEDIA's Android app there.

### Requirements

- A **GTMedia (Zenview) HDTV Mate** USB tuner and an antenna for your local stations
- **macOS 13 Ventura** or newer, on Apple Silicon or Intel

## 🧭 How it works

```mermaid
flowchart LR
    A["📡 Antenna"] --> B["HDTV Mate<br/>USB tuner"]
    B -->|libusb| C["hdtvmate driver<br/>(C, no kernel extension)"]
    C -->|"ATSC 1.0<br/>MPEG-TS"| E["mpv player"]
    C -->|"ATSC 3.0<br/>IP packets"| D["atsc3play<br/>ROUTE/DASH → TS"]
    D --> E
    E --> F["🖥️ HDTV Mate app<br/>(SwiftUI)"]
```

The `hdtvmate` driver talks to the stick directly over USB (ITE IT930x bridge, Sony CXD2878 demodulator). ATSC 1.0 arrives as an MPEG transport stream. ATSC 3.0 arrives as IP packets, which `atsc3play` assembles from ROUTE/DASH into a stream the player understands, decoding AC-4 audio along the way. The app plays it with libmpv and handles everything else: guide, recording, pause buffer and signal monitoring.

<a id="build"></a>

## 🛠️ Build from source

<details>
<summary><b>Build the complete app</b> (no Homebrew needed)</summary>

<br>

You need Apple's command line tools and an internet connection for the first build.

```bash
xcode-select --install
git clone https://github.com/ALM0GI0/HDTV-Mate-macOS.git
cd HDTV-Mate-macOS/mac-app
bash package.sh
```

`package.sh` builds for the Mac it runs on. It fetches and builds libusb, the mpv libraries (from IINA's release), a small FFmpeg with the AC-4 decoder and a private Python, all at pinned, checksum-verified versions. It then assembles and self-tests `dist/HDTV Mate.app` and zips it. Later builds reuse the cached parts in `mac-app/.build/`.

| Command | Result |
|---|---|
| `bash package.sh` | Personal build: includes the stock HDTV Mate firmware (if present) and the AC-4 decoder |
| `PUBLIC=1 bash package.sh` | Shareable build: generic IT9303 firmware; users install the AC-4 decoder from Settings |
| `APP_VERSION=0.4.0 bash package.sh` | Stamps a version number into the app |

Install it with `ditto "dist/HDTV Mate.app" "/Applications/HDTV Mate.app"`, or drag it into Applications.

> [!IMPORTANT]
> Check that you have the right to redistribute vendor firmware before sharing a build made without `PUBLIC=1`.

</details>

<details>
<summary><b>Build only the command-line driver</b></summary>

<br>

```bash
brew install libusb
cd driver
make -f Makefile.in
./hdtvmate info      # firmware + demodulator check
./hdtvmate scan      # find stations on RF 2–36
```

More examples are in [`driver/README.md`](driver/README.md).

</details>

<details>
<summary><b>Releases (GitHub Actions)</b></summary>

<br>

`.github/workflows/release.yml` builds the shareable app on GitHub's Intel and Apple Silicon Macs. Pushing a version tag publishes a release with both DMGs and that version's notes from `release-notes/`:

```bash
git tag v0.4.0
git push origin v0.4.0
```

To build without releasing, use **Actions → Build and release → Run workflow**.

</details>

<a id="troubleshooting"></a>

## 🩺 Troubleshooting

<details>
<summary><b>The tuner isn't detected</b></summary>

Plug it straight into the Mac or a powered hub, try another port, then unplug and replug it. The app looks for USB device `23e2:2b02` and notices as soon as it appears.
</details>

<details>
<summary><b>No channels, or a channel says "No Signal"</b></summary>

Check the antenna cable, then open **Signal Details** (⌥⌘I) and turn the antenna slowly while watching the SNR. ATSC 1.0 needs about 15.5 dB (19 dB or more is comfortable). Scanning again after moving the antenna can find more stations. A scan that can't finish never erases your existing channel list.
</details>

<details>
<summary><b>An ATSC 3.0 channel shows a lock, or has no sound</b></summary>

- **Lock icon:** the channel is encrypted (DRM) by the broadcaster and can't be played by any third-party app. The same station is often on ATSC 1.0; right-click it and choose **Watch on ATSC 1.0**.
- **No sound:** install the AC-4 decoder from **Settings → Tuner**.
- **Not supported yet:** MMTP-only services.
- **Same sound in every language:** a station may send its main English mix on all language tracks when a show has no translation. That comes from the broadcast, not the app.
</details>

<details>
<summary><b>Something else went wrong</b></summary>

**Help → Show Log** has the details of the last channel, scan or recording. Please include it when you [report a problem](https://github.com/ALM0GI0/HDTV-Mate-macOS/issues/new), along with your macOS version, Mac type (Apple Silicon or Intel), the channel and whether it's ATSC 1.0 or 3.0.
</details>

## 🤝 Contributing

Bug reports, testing in other markets and pull requests are all welcome. The app is in `mac-app/Sources/HDTVMate`, the driver in `driver/src`, and the ATSC tools in `driver/tools`.

<a id="license"></a>

## ⚖️ License

HDTV Mate is open source: **MIT** for the app, the **GPL** for the tuner driver it builds on.

| Part | License |
|---|---|
| The macOS app (`mac-app/`), the Python tools (`driver/tools/`), build scripts, workflow and docs | **MIT**: see [`LICENSE`](LICENSE). Use, change, share or sell it; just keep the copyright notice. |
| The tuner driver (`driver/src/`, `driver/vendor/`, `driver/shim/`) | **GPL-2.0-only**: see [`driver/LICENSE`](driver/LICENSE). Derived from the [cxd28xx](https://github.com/koreapyj/cxd28xx) Linux driver. `driver/shim/dvb_frontend_uapi.h` is a Linux kernel header under its own LGPL-2.1+ notice. |
| `driver/dvb-usb-it9303-01.fw` | ITE's IT9303 firmware from [linux-firmware](https://gitlab.com/kernel-firmware/linux-firmware), under its own license there. |
| `driver/dvb-usb-hdtvmate.fw` | Firmware from GTMEDIA's Android app. It belongs to its owners and is **not** covered by the MIT license. Release builds don't include it. |

The released app also bundles the mpv libraries (from [IINA](https://iina.io), GPL), FFmpeg (LGPL), a Python runtime from [python-build-standalone](https://github.com/astral-sh/python-build-standalone) (PSF) and libusb (LGPL-2.1). Because of the GPL parts, anyone redistributing the app must keep its source available, as this repository does.

<br>

<div align="center">
<sub>HDTV Mate is an independent project, not affiliated with or endorsed by GTMedia. Reception depends on your antenna, location and the stations' broadcast settings.</sub>
</div>
