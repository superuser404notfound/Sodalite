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
| Sonos Arc | Behind a TV on eARC | DD, DD+, DTS, the core of DTS-HD | DTS-HD whole ("unknown audio input format"). TrueHD got through for other players' testers only with an HDMI audio extractor, or an LG TV changed to offer 192 kHz (source: [passthrough-chains](https://veranuvw.github.io/passthrough-chains/)) | Dolby Digital, DD+, DTS |
| Denon AVR-X1700H | Directly | DD+, DTS-HD in stereo | TrueHD and DTS-HD over 8 channels (noise) | Custom with TrueHD and "DTS-HD over 8 Channels" off |
| Denon AVR-X1800H | Directly | DD, DD+ Atmos, DTS-HD 7.1 in stereo | Eight channels still unclear | Custom with TrueHD and "DTS-HD over 8 Channels" off |
| Sony STR-DH790 | Directly | DTS:X | TrueHD (noise). Tested in another app on an older engine | Custom with TrueHD off |

DTS-HD in stereo leaves no room for the loudest DTS:X frames, so those go as the DTS core for a moment. That is why some receivers show plain DTS in loud scenes.

## Which TVs pass eight channels

These reports come from testers of another tvOS player that sends eight channels the same way, collected on the community list [passthrough-chains](https://veranuvw.github.io/passthrough-chains/). They apply to Sodalite because the TV sees the same signal.

- **Sony Bravia (A95L, A90J, Bravia 8, Bravia 8 II)**: pass TrueHD and DTS:X untouched and also add the mark that tells the receiver it is getting Dolby or DTS. Receivers that play noise straight from the Apple TV played TrueHD Atmos behind one of them (Marantz Cinema 40 and 70s, Sony STR-AN1000). An older Sony XH9505 did not.
- **LG**: only when rooted with the [lg-earc-192k](https://github.com/qooode/lg-earc-192k) unlock (C3, G4 and C6 reported). Turn its AV Receiver Fix on for a receiver. Unrooted LGs pass only Dolby Digital, DD+ and DTS. LG TVs from 2025 on (C5, G5, C6) have no DTS at all, rooted or not.
- **Hisense U7N** passed TrueHD Atmos to a Sonos Beam (Gen 2).
- **Samsung (S90D, S90F), Philips and Panasonic HZ1000** change the stream. TrueHD arrives as PCM or not at all.

If your receiver plays noise straight from the Apple TV and no TV in your chain adds that mark, eight channels will not work in your setup. Keep TrueHD and "DTS-HD over 8 Channels" off.

Sources: the tester reports in [AetherEngine#1302](https://github.com/superuser404notfound/AetherEngine/issues/1302), the Sodalite Discord, our own Sonos tests, and the community list [passthrough-chains](https://veranuvw.github.io/passthrough-chains/) for TVs and extractors. The engine keeps the same list with technical detail in its [formats doc](https://github.com/superuser404notfound/AetherEngine/blob/main/docs/formats.md).

## Silence or noise

- **Silence for one format**: your device probably has no decoder for it, or does not recognise it in stereo. Turn that format off under Custom and it plays decoded. For DTS-HD, try "DTS-HD over 8 Channels" first.
- **Noise with TrueHD or DTS-HD**: your device does not recognise eight channels. Turn TrueHD and "DTS-HD over 8 Channels" off.
- **Noise on a receiver that is connected directly**: a Sony TV in between can fix it (see [Which TVs pass eight channels](#which-tvs-pass-eight-channels)). An HDMI audio extractor cannot.
- **An HDMI audio extractor helps a soundbar behind a TV that changes the stream.** Pick one with an eARC output. The Apple TV plugs into the extractor, the picture goes on to the TV, and the sound goes straight to the soundbar, so the TV can neither cap it at 48 kHz nor mix eight channels down. Results so far are mixed (source: [passthrough-chains](https://veranuvw.github.io/passthrough-chains/), testers of another tvOS player). An ezcoo EZ-EX11HA21-EO got TrueHD Atmos onto a Sonos Beam (Gen 2), with lip sync off. Another ezcoo to a Sonos Arc Ultra fell back to PCM, a FeinTech AX310 gave static, and a FeinTech AX340 capped the Sonos at 48 kHz.
- **Nothing works at all**: check Continuous Audio Connection is off, then start the title again.

Night Mode, Dialogue Boost and Speakers need the decoded sound, so with one of them on, a track plays decoded. Live TV, speeds other than 1x, AirPlay and Bluetooth always play decoded.

## Add your device

Post in the Sodalite Discord (#testflight) or open a GitHub issue with:

- The device and its model number, and its firmware if you know it.
- How it is connected: straight to the Apple TV, or behind a TV (and which TV).
- Your Apple TV model, tvOS version and Sodalite build.
- The setting you used, and for each format what the device showed or played (format name on its display, silence, noise).
