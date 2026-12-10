<div align="center">

<br/>
<br/>

<img src="Logo.png" alt="Plavia app icon" width="200" />

# Plavia

### Play Everywhere — Aesthetic YouTube Music Client

<br/>

[![Latest release](https://img.shields.io/github/v/release/bsolutionrd/Plavia?style=for-the-badge&labelColor=0d1117)](https://github.com/bsolutionrd/Plavia/releases)
[![License](https://img.shields.io/github/license/bsolutionrd/Plavia?style=for-the-badge&labelColor=0d1117)](https://github.com/bsolutionrd/Plavia/blob/main/LICENSE)
[![Downloads](https://img.shields.io/github/downloads/bsolutionrd/Plavia/total?style=for-the-badge&labelColor=0d1117)](https://github.com/bsolutionrd/Plavia/releases)
[![Listening now](https://perezsystems.com/plavia-stats/badge.php)](https://perezsystems.com/plavia-stats/live.php)
<br>
<strong>iOS</strong><br>
[![iOS release](https://img.shields.io/badge/release-v1.35-007ec6?style=for-the-badge&labelColor=0d1117)](https://github.com/bsolutionrd/Plavia/releases/tag/ios-v1.35)
[![iOS downloads](https://img.shields.io/endpoint?url=https%3A%2F%2Fperezsystems.com%2Fplavia-stats%2Fios-downloads.php&style=for-the-badge&labelColor=0d1117&label=downloads)](https://github.com/bsolutionrd/Plavia/releases/tag/ios-v1.35)

The live count is anonymous: only devices that are playing, with no accounts and no songs. It turns off in Settings → Privacy.

Plavia is a fork of [BitChord](https://github.com/kushagrasinghx/BitChord) by Kushagra Singh.

<br/>

[**Download**](#download) · [**Features**](#features) · [**Contributing**](#contributing) · [**Support**](#support) · [**Disclaimer**](#disclaimer)

<br/>

</div>

> [!IMPORTANT]
> Plavia is not affiliated with, endorsed by, or connected to YouTube or Google in any way. Use it at your own discretion.

---

<div align="center">

<img src="Banner.png" alt="Plavia banner" width="100%" />

<h1><a id="features"></a>Features</h1>

<table>
  <tr>
    <td width="50%" valign="top">

#### Playback
- **Search, browse and play** anything available on YouTube Music.
- **Hi-Res lossless audio** — FLAC/ALAC from a configured module source, with YouTube Music as fallback.
- **Gapless playback with true crossfade**, adjustable 0–12s.
- **Automix [Beta]** — DJ-style transitions with beat-matching and tempo-stretching.
- **Offline downloads** — save tracks with embedded metadata.
- **Local music library** integration.
- **Background playback** via a proper foreground media session.
- **Apple-like lyrics animation** — credit to [binimum](https://github.com/binimum/am-lyrics).

#### Connectivity & Accounts
- **Sign in with your Google account** for personalized content.
- **Spotify integration** — connect your account to play your playlists and Liked Songs.
- **Discord Rich Presence** — in-app login, live track/artist/album and progress.
- **Scrobbling** to Last.fm and ListenBrainz.
- **Pluggable sources** — add, edit, test and health-check module sources.

    </td>
    <td width="50%" valign="top">

#### Experience
- **Animated album canvas** — motion artwork on the now-playing screen.
- **Word-synced lyrics** — word/syllable-level highlighting from multiple sources.
- **Lyrics providers** — credit to [lrc.red](https://lrc.red), [BiniLyrics](https://github.com/binimum), [BetterLyrics](https://github.com/better-lyrics/better-lyrics), [LyricsPlus](https://github.com/ibratabian17/YouLyPlus), [SimpMusic](https://github.com/maxrave-dev/SimpMusic), [Unison](https://unison.boidu.dev), [Megalobiz](https://www.megalobiz.com), [KuGou](https://www.kugou.com), [LRCLIB](https://lrclib.net) and [Genius](https://genius.com).
- **Dynamic, artwork-driven theming** — Material palette extracted from album art.
- **Frosted-glass UI** — Telegram-style translucent bars via Haze, Material 3 theming.

#### Controls & Tweaks
- **Per-network audio quality** — separate quality ceilings for Wi-Fi and mobile data.
- **Playback speed control** (0.5×–2.0×) and **skip silence**.
- **Sleep timer** — fixed presets or "stop after this track".
- **System equalizer** integration.
- **Bit-perfect USB exclusive output** — sends lossless tracks to a USB DAC unchanged, at each track's own rate and bit depth. Thanks to [Mornye](https://github.com/mornyeapp/Mornye) for the reference.
- **Stats for nerds** — codec, bit depth, sample rate, and more on the now-playing screen.

    </td>
  </tr>
</table>

#### Only in Plavia
- **Play without VPN** — keep listening even with a VPN active. In Settings → Playback, turn on *Play without VPN* and playback binds to the direct network (Wi-Fi or mobile data) instead of the VPN, so the stream is not refused.
- **Local premieres first** — Home opens with premieres from your country, then worldwide premieres.
- **Liquid Glass throughout** — frosted-glass bars, mini player, cards and sheets, with the audio output (*Salida de audio*) in the player.
- **Wear OS companion** — the watch app installs from Settings → Plavia for Wear OS and shows what's playing with play, pause, next and volume.

</div>

---

<div align="center">

<h1><a id="download"></a>Download</h1>

<a href="https://github.com/bsolutionrd/Plavia/releases" target="_blank" rel="noopener noreferrer"><img src="https://cdn.jsdelivr.net/gh/JMcrafter26/badges@main/src/assets/supported/android/cozy.svg" alt="Download for Android" height="55"/></a>
<a href="https://github.com/bsolutionrd/Plavia/releases/tag/ios-v1.35" target="_blank" rel="noopener noreferrer"><img src="https://cdn.jsdelivr.net/gh/JMcrafter26/badges@main/src/assets/supported/ios/cozy.svg" alt="Download for iOS" height="55"/></a>

**Android:** grab the latest signed APK from the [Releases](https://github.com/bsolutionrd/Plavia/releases) page — the universal APK works on any Android device; the split APKs are smaller builds for each CPU. Sideloading requires enabling "Install unknown apps" for whichever app you download it with.

**iOS:** grab the unsigned `.ipa` from the [Plavia iOS 1.35](https://github.com/bsolutionrd/Plavia/releases/tag/ios-v1.35) release and install it by sideloading with your own certificate (AltStore, SideStore or similar). Requires iOS 16 or later.

</div>

---

<div align="center">

<h1><a id="contributing"></a>Contributing</h1>

We welcome contributions to Plavia! Please review our [Contributing Guide](CONTRIBUTING.md) and [Code of Conduct](CODE_OF_CONDUCT.md) before submitting a Pull Request.

[**Contributing Guide**](CONTRIBUTING.md) · [**Code of Conduct**](CODE_OF_CONDUCT.md) · [**Maintainers**](MAINTAINERS.md) · [**Additional Docs**](ADDITIONAL.md)

### Thanks to all contributors ❤

<a href="https://github.com/bsolutionrd/Plavia/graphs/contributors">
  <img src="https://raw.githubusercontent.com/bsolutionrd/Plavia/contributors/contributors.svg" />
</a>

</div>

---

<div align="center">

<h1><a id="support"></a>Support</h1>

Plavia is free and always will be — if it's earned a spot in your rotation, you can chip in here:

[**GitHub Sponsors**](https://github.com/sponsors/bsolutionrd)

</div>

---

<div align="center">

<h1><a id="disclaimer"></a>Disclaimer & Legal Notice</h1>

Plavia is an independent, community-driven third-party audio player and client. It is **not** associated with Google LLC, YouTube Music, Deezer, Telegram, or any of their parent companies.

* **No Media Hosting:** Plavia does not host, upload, or store copyrighted music files. It operates strictly as an interface to scan local device storage or stream media directly from public, public-facing, or user-authenticated APIs.
* **Fair Use & API Usage:** This software is created solely for personal research, educational, and fair-use purposes. The user is entirely responsible for ensuring their usage aligns with their local copyright laws and YouTube Terms of Service.
* **No Ad-Blocking Guarantee:** While Plavia focuses on providing a clean listening environment, it does not guarantee permanent bypasses or modifications to commercial third-party platform conditions.
* **Origins:** Plavia is a fork of [BitChord](https://github.com/kushagrasinghx/BitChord) by Kushagra Singh, licensed under the GPLv3. The original authors keep credit for the original work.
* **Copyleft:** Plavia is free software under the GPLv3. The license does not let anyone forbid others from selling or redistributing copies, but any distribution must come with the Corresponding Source under the same license.

</div>

---

<div align="center">

<h1><a id="license"></a>License</h1>

This project is licensed under the **GNU General Public License v3.0 (GPLv3)**. See the [LICENSE](LICENSE) file for details.

</div>
