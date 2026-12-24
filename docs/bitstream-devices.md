# Bitstream to Receiver: what works where

Bitstream to Receiver (Apple TV, Settings → Playback) sends the original Dolby or DTS track to your receiver or soundbar instead of decoding it. Whether a format plays depends on the device at the end of the HDMI cable and on anything in between. This page collects what testers reported, so you can pick a setting before you try.

These are reports from single setups, not promises. A different firmware, TV or cable can change the result. If your device is missing or behaves differently, please tell us (see the end of this page).

## Where to start

| Your setup | Start with | Then try |
| --- | --- | --- |
| Soundbar or receiver behind a TV (eARC) | **Dolby Digital, DD+, DTS** | **Custom** with TrueHD on, if your TV passes it untouched (see [Which TVs pass eight channels](#which-tvs-pass-eight-channels)). Otherwise an HDMI audio extractor with eARC out. |
| Soundbar connected straight to the Apple TV | **All Formats (AV Receiver)** | If one format is silent or noisy, switch to **Custom** and turn that one off. |
| AV receiver connected straight to the Apple TV | **Dolby Digital, DD+, DTS** | **Custom** with TrueHD on, tested on a short clip. Many receivers play it as noise. Some Sony TVs fix that when they sit in between. |

Before any of this, turn off Continuous Audio Connection in the Apple TV's Settings → Video and Audio → Audio Format.

Turn off Navigation Clicks too (Settings → Video and Audio). tvOS mixes the click into the same sound, and the device then plays loud static. A Samsung HW-Q990F user heard it on every seek and when the playback menu opened ([AetherEngine#1302](https://github.com/superuser404notfound/AetherEngine/issues/1302)).

If a format still sounds wrong, also turn off Enhance Dialogue, Reduce Loud Sounds, and Sound Effects and Music on the same page. One tester had clean DTS:X and DTS-HD only with all four off (longlongdede, Discord). We have not tested which of them matters.

Bitstream only works when the file plays directly. If your server transcodes it, even just the video, the Apple TV decodes the sound and the receiver shows PCM.

Test clips need a picture for the same reason. Jellyfin transcodes a sound-only file in a video library, because it finds no video codec to match ([StreamBuilder.cs](https://github.com/jellyfin/jellyfin/blob/v10.11.0/MediaBrowser.Model/Dlna/StreamBuilder.cs#L1332-L1337)).

## Two words you will see below

- **Stereo transport**: Dolby Digital, DD+, DTS, and DTS-HD unless you pick "over 8 channels". Most devices recognise it.
- **Eight channels**: TrueHD, and DTS-HD with "DTS-HD over 8 Channels" turned on. Fewer devices recognise it. The ones that do not play noise or nothing.

An app on Apple TV can only mark its sound as plain PCM. The device has to notice the Dolby or DTS track inside by itself, which is why results differ so much from one model to the next.

## What testers reported

| Device | Connected | Plays | Does not play | Suggested setting |
| --- | --- | --- | --- | --- |
| Samsung HW-Q990F | Directly | DD+, DTS, TrueHD, DTS-HD over 8 channels | | All Formats, then Custom with "DTS-HD over 8 Channels" on |
| Samsung HW-Q995GF | Directly | DD, DD+, DTS, TrueHD | DTS-HD in stereo (silent). DTS-HD over 8 channels: the picture flickers, then it plays decoded. The log shows a bug in the engine, a fix is not in a Sodalite build yet. In another app's DTS:X test clips, the full bandwidth types 61, 65, 66 and 210 played. Two whole DTS:X movies then ran clean with type 61. Most limited bandwidth types he tried were silent, though some made the bar show DTS:X. A few did play, but all of the sound came from the front. Limited type 32 played with the right channels, and the bar showed DTS:X (FunnyBoy, Discord) | Custom with DTS-HD off, so DTS-HD goes as its DTS core |
| Samsung HW-Q990C | Directly | DD, DD+ Atmos | TrueHD and DTS-HD over 8 channels (static). DTS-HD in stereo failed for one tester. Tested in NuvioTVOS, which uses the same engine | Dolby Digital, DD+, DTS |
| Samsung HW-Q990D | Directly | TrueHD Atmos, DTS-HD. Tested in NuvioTVOS | Short TrueHD dropouts in loud scenes. A fix in the engine worked for a tester, but it is not in a Sodalite build yet | All Formats |
| Samsung HW-Q990D (another one) | Directly, and behind a Samsung S90F on eARC (Pass-through) | Only decoded sound was clean | Static with every format when connected directly, and with DD+ behind the TV. Cause unknown, no log yet (Mozart, Discord) | Off until we know more. Check Continuous Audio Connection and Navigation Clicks first |
| LG S80TR | Behind an unmodified LG G6 on eARC (Pass Through) | DD+, TrueHD Atmos. Tested in NuvioTVOS | The same TrueHD dropouts as the HW-Q990D | Custom with TrueHD on |
| Samsung HW-Q935GH | Directly | DD, DD+ Atmos, TrueHD Atmos | DTS (silent, the bar most likely has no DTS decoder) | Custom with DTS off, so DTS plays decoded |
| Sonos Beam (Gen 2) | Behind a Samsung TV on eARC | DD, DD+, DTS | DTS-HD whole, TrueHD ("Multichannel PCM", no sound) | Dolby Digital, DD+, DTS |
| Sonos Arc | Behind a TV on eARC | DD, DD+, DTS, the core of DTS-HD | DTS-HD whole ("unknown audio input format"). TrueHD got through for Zappy's testers only with an HDMI audio extractor, or an LG TV changed to offer 192 kHz (source: [passthrough-chains](https://veranuvw.github.io/passthrough-chains/)) | Dolby Digital, DD+, DTS |
| Denon AVR-X1600H | Directly | DTS-HD in stereo, shown as "DTS-HD Hi Res". DTS:X in stereo, with two dropouts while it switches to plain DTS and back at the start | TrueHD and DTS-HD over 8 channels (static, "LPCM"). A DD EX 6.1 test clip showed "LPCM" because it has no video track and the server transcoded it, so it says nothing about the receiver (BurgerMage27, Discord) | Custom with TrueHD and "DTS-HD over 8 Channels" off |
| Denon AVR-X1700H | Directly | DD+, DTS-HD in stereo | TrueHD and DTS-HD over 8 channels (noise) | Custom with TrueHD and "DTS-HD over 8 Channels" off |
| Denon AVR-X1800H | Directly | DD, DD+ Atmos, DTS-HD 7.1 in stereo | Eight channels: the tvOS audio service crashes before any sound goes out, on 27.3.1 and the 27.4 beta. The first TrueHD movie then stops with an error, the second try decodes it (Tchet, Discord, and mikhoeg-stack, [AetherEngine#1302](https://github.com/superuser404notfound/AetherEngine/issues/1302)) | Custom with TrueHD and "DTS-HD over 8 Channels" off |
| Onkyo TX-NR7100 | Not reported | TrueHD Atmos, DTS-HD and DTS:X in stereo, both shown as "DTS-HD". Tested in NuvioTVOS ([bobsupra](https://github.com/superuser404notfound/AetherEngine/issues/1302#issuecomment-7956430526)) | DTS-HD over 8 channels is not tested yet | All Formats |
| Sony STR-DH790 | Directly | DTS-HD and DTS:X in stereo, but demanding DTS:X scenes keep switching to plain DTS and back, and you can hear it | TrueHD (noise, tested in another app on an older engine) (vZone71, Discord) | Custom with TrueHD off. If the switching bothers you, turn DTS and DTS-HD off too, then DTS:X plays decoded and lossless |

DTS-HD in stereo leaves no room for the loudest DTS:X frames, so those go as the DTS core for a moment. That is why some receivers show plain DTS in loud scenes.

## Which TVs pass eight channels

These reports come from testers of Zappy, another tvOS player that sends eight channels the same way. A Zappy tester collects them on the community list [passthrough-chains](https://veranuvw.github.io/passthrough-chains/). They apply to Sodalite because the TV sees the same signal, but none of them was tested with Sodalite yet.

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

If your receiver plays noise straight from the Apple TV and no TV in your chain makes it lock on, eight channels will not work in your setup (Leon, Zappy's developer, on Discord). Keep TrueHD and "DTS-HD over 8 Channels" off.

Sources: the tester reports in [AetherEngine#1302](https://github.com/superuser404notfound/AetherEngine/issues/1302), the Sodalite Discord, our own Sonos tests, and the community list [passthrough-chains](https://veranuvw.github.io/passthrough-chains/) for TVs and extractors. The engine keeps the same list with technical detail in its [formats doc](https://github.com/superuser404notfound/AetherEngine/blob/main/docs/formats.md).

## Silence or noise

- **Silence for one format**: your device probably has no decoder for it, or does not recognise it in stereo. Turn that format off under Custom and it plays decoded. For DTS-HD, try "DTS-HD over 8 Channels" first.
- **Noise with TrueHD or DTS-HD**: your device does not recognise eight channels. Turn TrueHD and "DTS-HD over 8 Channels" off.
- **Noise on a receiver that is connected directly**: some Sony TVs in between fixed it for Zappy's testers (see [Which TVs pass eight channels](#which-tvs-pass-eight-channels)). An HDMI audio extractor does not, since the receiver still gets the same signal (Leon, Zappy's developer, on Discord).
- **An HDMI audio extractor helps a soundbar behind a TV that changes the stream.** Pick one with an eARC output. The Apple TV plugs into the extractor, the picture goes on to the TV, and the sound goes straight to the soundbar, so the TV can neither cap it at 48 kHz nor mix eight channels down. Results so far are mixed ([passthrough-chains](https://veranuvw.github.io/passthrough-chains/), Zappy's testers). An ezcoo EZ-EX11HA21-EO got TrueHD Atmos onto a Sonos Beam (Gen 2), with lip sync off. Another ezcoo to a Sonos Arc Ultra fell back to PCM and is still being debugged. A FeinTech AX310 gave static on a Sonos Beam (Gen 2). A FeinTech AX340 used as a TV bypass did not help, because it kept the Sonos at 48 kHz.
- **Loud static when you seek or open a menu**: turn off Navigation Clicks in the Apple TV's Settings → Video and Audio.
- **Nothing works at all**: check Continuous Audio Connection is off, then start the title again.

Night Mode, Dialogue Boost and Speakers need the decoded sound, so with one of them on, a track plays decoded. Live TV, speeds other than 1x, AirPlay and Bluetooth always play decoded.

## Add your device

Post in the Sodalite Discord (#testflight) or open a GitHub issue with:

- The device and its model number, and its firmware if you know it.
- How it is connected: straight to the Apple TV, or behind a TV (and which TV).
- Your Apple TV model, tvOS version and Sodalite build.
- The setting you used, and for each format what the device showed or played (format name on its display, silence, noise).
