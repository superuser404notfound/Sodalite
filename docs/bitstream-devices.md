# Bitstream to Receiver: what works where

Bitstream to Receiver (Apple TV, Settings → Audio) sends the original Dolby or DTS track to your receiver or soundbar instead of decoding it. Whether a format plays depends on the device at the end of the HDMI cable and on anything in between. This page collects what testers reported, so you can pick a setting before you try.

These are reports from single setups, not promises. A different firmware, TV or cable can change the result. If your device is missing or behaves differently, please tell us (see the end of this page).

## Where to start

Turn on **Bitstream to Receiver** and leave the switches as they are. Dolby Digital, DD+ and DTS then go to your device.

| What you want or hear | What to do |
| --- | --- |
| A format stays silent or plays noise | Turn that format off. The Apple TV then decodes it. |
| DTS-HD lossless instead of plain DTS | Turn on **DTS-HD** and try a short clip. Some devices stay silent. |
| The sound drops out in DTS:X films | Turn off **DTS:X**, below DTS-HD. |
| Some Dolby tracks are quieter than others | Turn on **Ignore Dialnorm**, below Dolby Digital, DD+. [Quiet Dolby tracks](#quiet-dolby-tracks) explains it. |

### Quiet Dolby tracks

Dolby tracks carry a value for how loud their dialogue is, the dialnorm. The receiver uses it to turn louder tracks down, so that voices sit at the same level everywhere. A track marked -27 plays 4 dB quieter, one marked -31 is not lowered.

**Ignore Dialnorm** writes -31 into the track before it goes to your receiver. The sound itself stays as it is.

- It counts for Dolby Digital and DD+ over bitstream. DTS goes out unchanged. A track the Apple TV decodes with Bitstream to Receiver off does not need it as far as we measured (a Dolby Digital track). We have not measured Atmos.
- TrueHD needs no switch. The Apple TV always decodes it, your receiver gets PCM without the value, and neither of our decoders applies it.
- If your receiver no longer shows Atmos, turn it off again. Atmos data can carry a check of its own that covers the old value.
- One report so far, from a Samsung HW-Q995GF on build 19. DD and DD+ played clean with the switch on, but a DD+ Atmos track showed no Atmos. Whether it does with the switch off is not checked yet. Tell us what yours does.

### TrueHD and settings on the Apple TV

TrueHD is not in the list of switches, the Apple TV always decodes it. [Why TrueHD is decoded](#why-truehd-is-decoded) explains it.

Before any of this, turn off Continuous Audio Connection in the Apple TV's Settings → Video and Audio → Audio Format.

Turn off Navigation Clicks too (Settings → Video and Audio). tvOS mixes the click into the same sound, and the device then plays loud static. A Samsung HW-Q990F user heard it on every seek and when the playback menu opened ([AetherEngine#1302](https://github.com/superuser404notfound/AetherEngine/issues/1302)).

On 1.2.0 build 19, turn off Theme Songs as well (Settings → Appearance → Detail Pages) and restart the app. In one tester's log every movie after a theme song was noise or played decoded, and every one without was clean. We think the player of the theme song held on to the HDMI output. The next build lets it go.

If a format still sounds wrong, also turn off Enhance Dialogue, Reduce Loud Sounds, and Sound Effects and Music on the same page. One tester had clean DTS:X and DTS-HD only with all four off (longlongdede, Discord). We have not tested which of them matters.

DTS and DTS-HD go out at 48 and 44.1 kHz only. A 96 kHz track, as on some music Blu-rays, plays decoded whatever you set.

Bitstream only works when the file plays directly. If your server transcodes it, even just the video, the Apple TV decodes the sound and the receiver shows PCM.

Test clips need a picture for the same reason. Jellyfin transcodes a sound-only file in a video library, because it finds no video codec to match ([StreamBuilder.cs](https://github.com/jellyfin/jellyfin/blob/v10.11.0/MediaBrowser.Model/Dlna/StreamBuilder.cs#L1332-L1337)).

## What testers reported

Some reports come from Sodalite builds that could still send TrueHD, and DTS-HD over eight channels. The table keeps them, the last column only names what you can set today. "In stereo" is how Sodalite sends DTS-HD.

| Device | Connected | Plays | Does not play | Suggested setting |
| --- | --- | --- | --- | --- |
| Samsung HW-Q990F | Directly | DD+, DTS, TrueHD, DTS-HD over 8 channels | | Leave the switches as they are, then try DTS-HD on a short clip. In stereo it was not reported |
| Samsung HW-Q995GF | Directly | DD, DD+, DTS, TrueHD | DTS-HD and DTS:X in stereo (silent, although the soundbar shows the format. Checked again on build 19 without theme songs). DTS-HD over 8 channels: the picture flickers, then it plays decoded. The log shows a bug in the engine, a fix is not in a Sodalite build yet. In another app's DTS:X test clips, the full bandwidth types 61, 65, 66 and 210 played. Two whole DTS:X movies then ran clean with type 61. Most limited bandwidth types he tried were silent, though some made the bar show DTS:X. A few did play, but all of the sound came from the front. Limited type 32 played with the right channels, and the bar showed DTS:X. On Apollo 13 with type 32, the German DTS:X track showed DTS:X and ran clean. The English one has about twice the bit rate (7.2 Mbit/s on average) and showed plain DTS, most likely because its frames do not fit. On 1.2.0 build 19, DTS-HD and DD came out as loud noise or played decoded, each time after a detail page had played a theme song. Without one, DD and DD+ were clean. With theme songs off the noise in DTS-HD was gone too. The next build changes that, not confirmed yet (FunnyBoy, Discord) | DTS-HD off, so DTS-HD and DTS:X play as plain DTS 5.1. Turn DTS off as well to have the Apple TV decode them. On build 19 also Theme Songs off, then restart the app |
| Samsung HW-Q990C | Directly | DD, DD+ Atmos | TrueHD and DTS-HD over 8 channels (static). DTS-HD in stereo failed for one tester. Tested in NuvioTVOS, which uses the same engine | DTS-HD off |
| Samsung HW-Q990D | Directly | TrueHD Atmos, DTS-HD. Tested in NuvioTVOS | Short TrueHD dropouts in loud scenes. A fix in the engine worked for a tester, but it is not in a Sodalite build yet | Leave the switches as they are, then try DTS-HD on a short clip |
| Samsung HW-Q990D (another one) | Directly, and behind a Samsung S90F on eARC (Pass-through) | Only decoded sound was clean | Static with every format when connected directly, and with DD+ behind the TV. Cause unknown, no log yet (Mozart, Discord) | Off until we know more. Check Continuous Audio Connection and Navigation Clicks first |
| Samsung HW-Q990D (a third one) | Behind a Sony Bravia 8 II on eARC | TrueHD Atmos, DTS:X and DTS-HD MA 5.1 over 8 channels. Tested in another app on the same engine ([psykix](https://github.com/superuser404notfound/AetherEngine/issues/1321)) | For DTS:X in stereo the soundbar shows nothing | Leave the switches as they are, then try DTS-HD on a short clip |
| Samsung HW-Q930B | Directly | DD, DD+, DTS-HD in stereo (shown as "DTS:X"). Tested in another app on the same engine ([Savahd](https://github.com/superuser404notfound/AetherEngine/issues/1321)) | DTS-HD over 8 channels (noise). TrueHD was not tested | DTS-HD on |
| LG S80TR | Behind an unmodified LG G6 on eARC (Pass Through) | DD+, TrueHD Atmos. Tested in NuvioTVOS | The same TrueHD dropouts as the HW-Q990D | Start with DTS-HD off, DTS was not reported |
| Samsung HW-Q935GH | Directly | DD, DD+ Atmos, TrueHD Atmos | DTS (silent, the bar most likely has no DTS decoder) | DTS off, so DTS plays decoded |
| Sonos Beam (Gen 2) | Behind a Samsung TV on eARC | DD, DD+, DTS | DTS-HD whole, TrueHD ("Multichannel PCM", no sound) | DTS-HD off |
| Sonos Arc | Behind a TV on eARC | DD, DD+, DTS, the core of DTS-HD | DTS-HD whole ("unknown audio input format"). TrueHD got through for Zappy's testers only with an HDMI audio extractor, or an LG TV changed to offer 192 kHz (source: [passthrough-chains](https://veranuvw.github.io/passthrough-chains/)) | DTS-HD off |
| Denon AVR-X1600H | Directly | DTS-HD in stereo, shown as "DTS-HD Hi Res". DTS:X in stereo, with two dropouts while it switches to plain DTS and back at the start | TrueHD and DTS-HD over 8 channels (static, "LPCM"). A DD EX 6.1 test clip showed "LPCM" because it has no video track and the server transcoded it, so it says nothing about the receiver (BurgerMage27, Discord) | DTS-HD on. DTS:X off if the dropouts bother you |
| Denon AVR-X1700H | Directly | DD+, DTS-HD in stereo | TrueHD and DTS-HD over 8 channels (noise) | DTS-HD on |
| Denon AVR-X1800H | Directly | DD, DD+ Atmos, DTS-HD 7.1 in stereo | Eight channels: the tvOS audio service crashes before any sound goes out, on 27.3.1 and the 27.4 beta. The first TrueHD movie then stops with an error, the second try decodes it (Tchet, Discord, and mikhoeg-stack, [AetherEngine#1302](https://github.com/superuser404notfound/AetherEngine/issues/1302)) | DTS-HD on |
| Denon AVR-S970H | Behind a Samsung S90D on eARC (Pass-Through) | DD ("Dolby Digital 5.1") | DTS (silent). TrueHD never goes out as it is, because tvOS offers two channels behind this TV, not eight ([LukeE7565](https://github.com/superuser404notfound/Sodalite/issues/291)) | DTS off, so DTS plays decoded |
| Yamaha RX-V6A | Directly | DD, DD+ Atmos, DTS, DTS-HD (shown as DTS-HD MA) and DTS:X | TrueHD sent raw (static, the receiver shows "PCM"). Since build 19 the Apple TV decodes it, which plays clean, and the receiver shows Dolby MAT ([jarvismeier](https://github.com/superuser404notfound/Sodalite/issues/293)) | DTS-HD on |
| Onkyo TX-NR7100 | Not reported | TrueHD Atmos, DTS-HD and DTS:X in stereo, both shown as "DTS-HD". Tested in NuvioTVOS ([bobsupra](https://github.com/superuser404notfound/AetherEngine/issues/1302#issuecomment-7956430526)) | DTS-HD over 8 channels is not tested yet | DTS-HD on |
| Sony STR-DH790 | Directly | DTS-HD and DTS:X in stereo, but demanding DTS:X scenes keep switching to plain DTS and back, and you can hear it | TrueHD (noise, tested in another app on an older engine) (vZone71, Discord) | DTS-HD on. DTS:X off if the switching bothers you |

DTS-HD in stereo leaves no room for the loudest DTS:X frames, so those go as the DTS core for a moment. That is why some receivers show plain DTS in loud scenes.

If your receiver drops out at each of these switches, turn **DTS:X** off. DTS:X then plays decoded and lossless, and other DTS still goes to the receiver. A few DTS:X tracks are labelled as plain DTS-HD and go out anyway.

Sources: the tester reports in [AetherEngine#1302](https://github.com/superuser404notfound/AetherEngine/issues/1302), the Sodalite Discord, our own Sonos tests, and the community list [passthrough-chains](https://veranuvw.github.io/passthrough-chains/) for TVs and extractors. The engine keeps the same list with technical detail in its [formats doc](https://github.com/superuser404notfound/AetherEngine/blob/main/docs/formats.md).

## Silence or noise

- **Silence for one format**: your device probably has no decoder for it, or does not recognise it in stereo. Turn that format off and it plays decoded.
- **Noise**: your device does not recognise the format. Turn it off and it plays decoded.
- **Loud static when you seek or open a menu**: turn off Navigation Clicks in the Apple TV's Settings → Video and Audio.
- **Nothing works at all**: check Continuous Audio Connection is off, then start the title again.

Night Mode, Dialogue Boost and Speakers need the decoded sound, so with one of them on, a track plays decoded. Live TV, speeds other than 1x, AirPlay and Bluetooth always play decoded.

## Why TrueHD is decoded

TrueHD, and DTS-HD over eight channels, need an audio setting in tvOS that Apple does not document. Apps in the App Store may only use documented ones ([App Review Guidelines, 2.5.1](https://developer.apple.com/app-store/review/guidelines/)). So the Apple TV decodes TrueHD, and DTS-HD goes in stereo. We asked Apple for a documented way.

The rest of this section collects what testers found out about eight channels. You only need it for other players that send them.

### Which TVs pass eight channels

These reports come from testers of Zappy, another tvOS player that sends eight channels the same way. A Zappy tester collects them on the community list [passthrough-chains](https://veranuvw.github.io/passthrough-chains/). None of them was tested with Sodalite.

A TV in between does one of three things with the sound, as Leon, Zappy's developer, sorts it (Discord, 2026-12-21):

- **Passes it as it is.** The soundbar or receiver has to recognise Dolby or DTS by itself.
- **Notices Dolby or DTS marked as PCM and breaks it.** The TV sends it through its own PCM path, so even a soundbar that would recognise it gets a broken stream.
- **Notices it and fixes the mark.** Rooted LGs and some Sony and TCL TVs do this, but not every model of these brands.

In the list below, receivers that played noise when connected directly worked behind some Sony TVs. For a rooted LG there are only soundbar results so far.

- **Sony A90J and Bravia 8 II** pass TrueHD and DTS:X. A Marantz Cinema 40 and a Cinema 70s play them behind these TVs, though not when connected directly. The list says the Sony "adds the missing flag" ([passthrough-chains](https://veranuvw.github.io/passthrough-chains/)).
- **Sony A95L** passes. A Sony STR-AN1000 that played static on everything when connected directly plays every format behind it ([passthrough-chains](https://veranuvw.github.io/passthrough-chains/)).
- **Sony Bravia 8** passes TrueHD Atmos, DTS-HD and DTS:X to a Samsung HW-Q930F ([passthrough-chains](https://veranuvw.github.io/passthrough-chains/)).
- **Sony XH9505** does not pass TrueHD or DTS-HD ([passthrough-chains](https://veranuvw.github.io/passthrough-chains/)).
- **LG G6** passed TrueHD Atmos to an LG S80TR soundbar without being rooted (tested in NuvioTVOS, [AetherEngine#1302](https://github.com/superuser404notfound/AetherEngine/issues/1302)).
- **LG (C3, G4, C6)** passes TrueHD only when rooted with the [lg-earc-192k](https://github.com/qooode/lg-earc-192k) unlock, so far only to soundbars. Unrooted, only the lossy formats get through ([passthrough-chains](https://veranuvw.github.io/passthrough-chains/)).
- **LG C6** passes no DTS at all, rooted or not, and the list says the same of every LG from 2025 on ([passthrough-chains](https://veranuvw.github.io/passthrough-chains/)).
- **Hisense U7N** passes TrueHD Atmos to a Sonos Beam (Gen 2) ([passthrough-chains](https://veranuvw.github.io/passthrough-chains/)).
- **Samsung S90D** changes the stream. TrueHD arrives at a Sonos Arc as PCM ([passthrough-chains](https://veranuvw.github.io/passthrough-chains/)).
- **Philips OLED951** does not pass TrueHD. The list says Philips Pentonic TVs block it in firmware ([passthrough-chains](https://veranuvw.github.io/passthrough-chains/)).
- **Panasonic HZ1000** changes the stream. Even DD and DD+ fail through it ([passthrough-chains](https://veranuvw.github.io/passthrough-chains/)).

If your receiver plays noise straight from the Apple TV and no TV in your chain makes it lock on, eight channels will not work in your setup (Leon, Zappy's developer, on Discord).

### Fixing noise with eight channels

- **Noise on a receiver that is connected directly**: some Sony TVs in between fixed it for Zappy's testers (see the list above). An HDMI audio extractor does not, since the receiver still gets the same signal (Leon, Zappy's developer, on Discord).
- **An HDMI audio extractor helps a soundbar behind a TV that changes the stream.** Pick one with an eARC output. The Apple TV plugs into the extractor, the picture goes on to the TV, and the sound goes straight to the soundbar, so the TV can neither cap it at 48 kHz nor mix eight channels down. Results so far are mixed ([passthrough-chains](https://veranuvw.github.io/passthrough-chains/), Zappy's testers). An ezcoo EZ-EX11HA21-EO got TrueHD Atmos onto a Sonos Beam (Gen 2), with lip sync off. Another ezcoo to a Sonos Arc Ultra fell back to PCM and is still being debugged. A FeinTech AX310 gave static on a Sonos Beam (Gen 2). A FeinTech AX340 used as a TV bypass did not help, because it kept the Sonos at 48 kHz.

## Add your device

Post in the Sodalite Discord (#testflight) or open a GitHub issue with:

- The device and its model number, and its firmware if you know it.
- How it is connected: straight to the Apple TV, or behind a TV (and which TV).
- Your Apple TV model, tvOS version and Sodalite build.
- The setting you used, and for each format what the device showed or played (format name on its display, silence, noise).
