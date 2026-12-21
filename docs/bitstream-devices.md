# Bitstream to Receiver: what works where

Bitstream to Receiver (Apple TV, Settings → Playback) sends the original Dolby or DTS track to your receiver or soundbar instead of decoding it. Whether a format plays depends on the device at the end of the HDMI cable and on anything in between. This page collects what testers reported, so you can pick a setting before you try.

These are reports from single setups, not promises. A different firmware, TV or cable can change the result. If your device is missing or behaves differently, please tell us (see the end of this page).

## Where to start

| Your setup | Start with | Then try |
| --- | --- | --- |
| Soundbar or receiver behind a TV (eARC) | **Dolby Digital, DD+, DTS** | For TrueHD: an HDMI audio extractor with eARC out (see below). Without one, TrueHD and DTS-HD whole rarely get through a TV. |
| Soundbar connected straight to the Apple TV | **All Formats (AV Receiver)** | If one format is silent or noisy, switch to **Custom** and turn that one off. |
| AV receiver connected straight to the Apple TV | **Dolby Digital, DD+, DTS** | **Custom** with TrueHD on, tested on a short clip. Many receivers play it as noise. |

Before any of this, turn off Continuous Audio Connection in the Apple TV's Settings → Video and Audio → Audio Format.

## Two words you will see below

- **Stereo transport**: Dolby Digital, DD+, DTS, and DTS-HD unless you pick "over 8 channels". Most devices recognise it.
- **Eight channels**: TrueHD, and DTS-HD with "DTS-HD over 8 Channels" turned on. Fewer devices recognise it. The ones that do not play noise or nothing.

An app on Apple TV can only mark its sound as plain PCM. The device has to notice the Dolby or DTS track inside by itself, which is why results differ so much from one model to the next.

## What testers reported

| Device | Connected | Plays | Does not play | Suggested setting |
| --- | --- | --- | --- | --- |
| Samsung HW-Q990F | Directly | DD+, DTS, TrueHD, DTS-HD over 8 channels | | All Formats, then Custom with "DTS-HD over 8 Channels" on |
| Samsung HW-Q995GF | Directly | DD, DD+, DTS, TrueHD | DTS-HD in stereo (silent). Over 8 channels not tested yet | Custom with "DTS-HD over 8 Channels" on |
| Samsung HW-Q935GH | Directly | DD, DD+ Atmos, TrueHD Atmos | DTS (silent, the bar most likely has no DTS decoder) | Custom with DTS off, so DTS plays decoded |
| Sonos Beam (Gen 2) | Behind a Samsung TV on eARC | DD, DD+, DTS | DTS-HD whole, TrueHD ("Multichannel PCM", no sound) | Dolby Digital, DD+, DTS |
| Sonos Arc | Behind a TV on eARC | DD, DD+, DTS, the core of DTS-HD | DTS-HD whole ("unknown audio input format"). TrueHD got through for other players' testers only with an HDMI audio extractor, or an LG TV changed to offer 192 kHz | Dolby Digital, DD+, DTS |
| Denon AVR-X1700H | Directly | DD+, DTS-HD in stereo | TrueHD and DTS-HD over 8 channels (noise) | Custom with TrueHD and "DTS-HD over 8 Channels" off |
| Denon AVR-X1800H | Directly | DD, DD+ Atmos, DTS-HD 7.1 in stereo | Eight channels still unclear | Custom with TrueHD and "DTS-HD over 8 Channels" off |
| Sony STR-DH790 | Directly | DTS:X | TrueHD (noise). Tested in another app on an older engine | Custom with TrueHD off |

DTS-HD in stereo leaves no room for the loudest DTS:X frames, so those go as the DTS core for a moment. That is why some receivers show plain DTS in loud scenes.

Sources: the tester reports in [AetherEngine#1302](https://github.com/superuser404notfound/AetherEngine/issues/1302), the Sodalite Discord, and our own Sonos tests. The engine keeps the same list with technical detail in its [formats doc](https://github.com/superuser404notfound/AetherEngine/blob/main/docs/formats.md).

## Silence or noise

- **Silence for one format**: your device probably has no decoder for it, or does not recognise it in stereo. Turn that format off under Custom and it plays decoded. For DTS-HD, try "DTS-HD over 8 Channels" first.
- **Noise with TrueHD or DTS-HD**: your device does not recognise eight channels. Turn TrueHD and "DTS-HD over 8 Channels" off.
- **An HDMI audio extractor helps a soundbar behind a TV, not a receiver that plays noise.** Pick one with an eARC output. The Apple TV plugs into the extractor, the picture goes on to the TV, and the sound goes straight to the soundbar, so the TV can neither cap it at 48 kHz nor mix eight channels down. The extractor tells the Apple TV it takes eight channels at 192 kHz. That is how testers of another tvOS player got TrueHD onto a Sonos Arc. It cannot make a receiver recognise eight channels it already plays as noise when connected directly.
- **Nothing works at all**: check Continuous Audio Connection is off, then start the title again.

Night Mode, Dialogue Boost and Speakers need the decoded sound, so with one of them on, a track plays decoded. Live TV, speeds other than 1x, AirPlay and Bluetooth always play decoded.

## Add your device

Post in the Sodalite Discord (#testflight) or open a GitHub issue with:

- The device and its model number, and its firmware if you know it.
- How it is connected: straight to the Apple TV, or behind a TV (and which TV).
- Your Apple TV model, tvOS version and Sodalite build.
- The setting you used, and for each format what the device showed or played (format name on its display, silence, noise).
