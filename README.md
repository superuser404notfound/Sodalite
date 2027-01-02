<p align="center">
  <img src=".github/sodalite-logo.png" alt="Sodalite" width="160">
</p>

<h1 align="center">Sodalite</h1>

<p align="center">
  <b>Your Jellyfin library and Seerr, together on every Apple screen.</b><br>
  A free, native app for Apple TV, iPhone, iPad and Mac.<br>
  Instant playback, real HDR, Dolby Atmos and lossless height channels.
</p>

<p align="center">
  <a href="https://apps.apple.com/app/sodalite/id6764418563"><img src=".github/app-store-badge.svg" alt="Download on the App Store" height="64"></a>
</p>

<p align="center">
  <a href="https://sodalite.superuser404.de">Website</a> ·
  <a href="https://testflight.apple.com/join/nWeQzmBX">TestFlight beta</a> ·
  <a href="https://github.com/superuser404notfound/Sodalite/issues/new/choose">Report a bug</a> ·
  <a href="https://discord.gg/P7NvpzNqnG">Discord</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/tvOS-26%2B-black?logo=apple">
  <img src="https://img.shields.io/badge/iOS%20%7C%20iPadOS-26%2B-black?logo=apple">
  <img src="https://img.shields.io/badge/macOS-26%2B-black?logo=apple">
  <img src="https://img.shields.io/badge/languages-26-blue">
  <img src="https://img.shields.io/badge/license-GPL--3.0%20%2B%20App%20Store%20Exception-lightgrey">
  <a href="https://ko-fi.com/superuser404"><img src="https://img.shields.io/badge/Ko--fi-Support-FF5E5B?logo=kofi&logoColor=white"></a>
</p>

<p align="center">
  <img src=".github/media/readme/hero.webp" alt="Sodalite Home on Apple TV" width="900">
</p>

## What it is

Sodalite plays your [Jellyfin](https://jellyfin.org), [Emby](https://emby.media), [Silo](https://siloserver.org) or [Plex](https://www.plex.tv) library on Apple TV, iPhone, iPad and Mac. It is one universal app: the same library, the same player and the same settings on every device.

It plays your files directly, in the quality they were made in, so your server rarely has to convert anything. And it has [Seerr](https://github.com/seerr-team/seerr) built in: when something is missing, you request it from inside the app.

## Screenshots

<table>
  <tr>
    <td width="50%"><img src=".github/media/readme/tvos-detail.webp" alt="Detail page"></td>
    <td width="50%"><img src=".github/media/readme/tvos-player.webp" alt="Player with the audio menu"></td>
  </tr>
  <tr>
    <td align="center">Detail page (Apple TV)</td>
    <td align="center">Player (Apple TV)</td>
  </tr>
  <tr>
    <td><img src=".github/media/readme/tvos-livetv.webp" alt="Live TV guide"></td>
    <td><img src=".github/media/readme/tvos-catalog.webp" alt="Seerr catalog"></td>
  </tr>
  <tr>
    <td align="center">Live TV guide (Apple TV)</td>
    <td align="center">Seerr catalog (Apple TV)</td>
  </tr>
</table>

<table>
  <tr>
    <td width="14%"><img src=".github/media/readme/iphone-home.webp" alt="iPhone Home"></td>
    <td width="14%"><img src=".github/media/readme/iphone-detail.webp" alt="iPhone detail page"></td>
    <td width="36%"><img src=".github/media/readme/ipad-home.webp" alt="iPad Home"></td>
    <td width="36%"><img src=".github/media/readme/mac-home.webp" alt="Mac Home"></td>
  </tr>
  <tr>
    <td align="center">iPhone</td>
    <td align="center">iPhone</td>
    <td align="center">iPad</td>
    <td align="center">Mac</td>
  </tr>
</table>

## Install

Get Sodalite free from the **[App Store](https://apps.apple.com/app/sodalite/id6764418563)**. One download covers Apple TV, iPhone, iPad and Mac. To try new versions before they ship, join the [public TestFlight beta](https://testflight.apple.com/join/nWeQzmBX) (see [BETA.md](BETA.md)).

| Device | Needs |
| --- | --- |
| Apple TV | Apple TV 4K (any generation), tvOS 26 |
| iPhone / iPad | iOS 26 / iPadOS 26 |
| Mac | macOS 26 |
| Jellyfin server | 10.9 or later recommended |
| Emby server | 4.9 or later (tested against 4.10.2) |
| Silo server | API v2 (tested against builds `f87aae6a`, `e97518e2` and `1324d2af`) |
| Plex Media Server | tested against 1.43.6 |
| Seerr (optional) | 2.0 or later |

An Apple TV HD runs the app too, but 4K HDR needs the 4K model. iPhone and iPad show HDR on their own screen.

## What runs where

Almost everything works on every device. A few things are specific to one platform:

| | Apple TV | iPhone & iPad | Mac |
|---|:---:|:---:|:---:|
| Library, Direct Play, HDR, subtitles | ✓ | ✓ | ✓ |
| Seerr requests, Trakt, Live TV, music | ✓ | ✓ | ✓ |
| Watch Stats, parental controls, 26 languages | ✓ | ✓ | ✓ |
| Picture in Picture | ✓ | ✓ | ✓ |
| Dolby Vision | ✓ | ✓ | |
| Multiview, Top Shelf, profiles per Apple TV user | ✓ | | |
| Offline downloads, AirPlay, HDMI adapter out | | ✓ | |
| Rotation lock, child lock, portrait player | | ✓ | |

The Mac app is native (SwiftUI on AppKit, not Catalyst): a sidebar, pages with a back button and Cmd-[, the player in its own window with keyboard control and full screen, Settings under Cmd-, and right-click menus. Live TV shows a channel list instead of the guide grid, and styled ASS/SSA subtitles show as plain text.

To change a setting on the Mac, click the arrows next to its value. With keyboard navigation turned on in macOS, Tab reaches a setting and the left and right arrow keys change it.

The display stays awake while a video plays. After a pause, your usual display sleep timer takes over again within half a minute.

## Emby servers

Sodalite works with Emby servers as well as Jellyfin. You add one the same way, found on your network or typed in, and Sodalite tells the two apart by itself.

Almost everything works the same. Where Emby works differently, Sodalite does it Emby's way:

| | On Emby |
|---|---|
| Sign in, profiles, Home rows, libraries, filters, search | ✓ |
| Mixed content libraries (movies and shows in one) | ✓, listed under My Media like any other library |
| Playback, resume, watched, favorites, Top Shelf | ✓ |
| Downloads on iPhone and iPad | ✓, they use the same stream as playback |
| Skip Intro and the early next-episode card | ✓, when the server detected intros (an Emby Premiere feature) |
| Live TV, recordings, pre-rolls | need Emby Premiere on the server, not tested yet |
| Quick Connect | no, Emby has no Quick Connect. Sign in with your password |
| Your own rating | no, Emby does not keep one Sodalite could read back |
| Skip Recap, Skip Commercial | no, Emby has no markers for them |
| Server scrub images (trickplay) | no, Sodalite makes its own previews on the device |
| Edit metadata, Identify, refresh | ✓, for an administrator |

Continue Watching on Emby shows one episode per series, the one you watched last, because that is what Emby's server sends. Emby servers can be combined with Jellyfin servers on one Home.

## Silo servers

Sodalite talks to [Silo](https://siloserver.org) through Silo's own API, not through its Jellyfin compatibility. You add a Silo like any other server. It shows up on your network by itself, or you type its address, and Sodalite recognises it.

Sign in with your Silo account, or with a code you approve in the Silo app or on its activation page. Every profile of the account lands in the profile picker at once. A profile with a Silo PIN asks for it every time you enter it.

| | On Silo |
|---|---|
| Home rows, libraries, filters, search, Top Shelf | ✓ |
| The server's own Home rows | ✓, add them under Customize Home → From your server |
| Playback, resume, watched, favorites | ✓ |
| Your own rating | ✓, in whole steps from 1 to 10 |
| Skip Intro, Skip Recap, the countdown on the credits | ✓, from the markers Silo found |
| Subtitle search and download, theme songs | ✓, when the server has them turned on |
| Server scrub images (trickplay) | ✓ |
| Format badges on posters (4K, HDR, Dolby Vision, Atmos) | ✓, from the summary Silo sends with each card |
| Downloads on iPhone and iPad | ✓, Silo prepares the file. Hidden when the server has downloads turned off |
| Combine servers | ✓, also together with Jellyfin, Emby and Plex. A profile with a Silo PIN stays out of a combined Home |
| Edit metadata, Identify, refresh | ✓, on the main profile of an admin account or one with the metadata curation right. Identify keeps Silo's own artwork choice |
| Live TV | ✓, channels from a tuner or a playlist, with the guide and favorites. Needs Silo [0.24.0](https://github.com/Silo-Server/silo-server/releases/tag/v0.24.0) or newer |
| Live TV recordings | no, Silo records nothing |
| Silo's own channels (a schedule made from your library) | not yet |
| Music, playlists, pre-rolls, deleting from the app | no, Silo offers none of them |
| A to Z rail | not yet. Silo grids load page by page without it |
| Box sets | not yet. Silo's library grids never list them, and a movie's page does not link to its box set yet |

A few things behave the Silo way:

- **A long pause ends playback.** Silo closes a session that stays paused for more than 15 minutes. Sodalite then closes the player with a short notice, and Resume continues at the same second.
- **Proxy nodes work.** If your Silo sends video through a proxy node, Sodalite plays from that node's address. The Apple TV or iPhone has to reach the node's public URL itself.
- **Live TV is off on a new Silo.** An admin turns on TV and live sources in Silo's settings and adds a tuner or a playlist. Then the Live TV tab appears for every profile that may see a channel.
- **Live channels arrive untouched where Silo allows it.** Sodalite asks for the channel's own stream, so interlaced channels, HDR10 and Dolby Digital are not converted on the server. Where Silo cannot pass a channel on, it sends its own version with stereo sound. The same happens when a channel's own stream does not play or keeps breaking off.
- **Silo sets how far live TV rewinds.** The limit comes from the server (30 minutes unless the admin changed it), and a child profile cannot rewind. A channel paused for longer than that ends with a notice.
- **Genres in the guide look a few programs ahead.** The whole-guide genre filter checks what is on and the next five programs of each channel.
- **A server restart costs one reopen.** If Silo loses the session while you watch, Sodalite opens it again once at the same spot. If that fails too, the player closes.
- **Downloads follow the server.** A finished download is checked once a day while you are online. If an admin revoked it and the server asks for the copy to go, Sodalite deletes it; otherwise it stays playable and is marked as revoked.
- **Your sign-in stays with your Silo.** A local address gets your login only after it answered as your own Silo, the same rule as for Jellyfin. Sodalite does not pin Silo's TLS certificate yet.

Sodalite was tested against three Silo builds. Build and contract digest come from the server's `/api/v2/system/info`.

| Silo build | API contract digest |
|---|---|
| `1324d2af` (0.24.3, January 2027) | `10e7d192f2a1db001c2b243995a478267e3e8feca6a3ec191b4b78592e14fb66` |
| `e97518e2` (December 2026) | `e176eda3a38811ae5578c0ec752d09db6b6a50c3f9d00c02ddd0f99d3959f99c` |
| `f87aae6a` (November 2026) | `d822beeecdb680ac7bd0b12f17b50bd4ff975de5c94d1c725c78c8150f7f8c87` |

**Added your Silo before 1.2?** Then Sodalite knows it as a Jellyfin server on port 8096, Silo's compatibility layer. Once that address has proved it is your server, Home shows a banner that moves it to the direct connection. You sign in with your Silo account, and each profile's settings, Sodalite's own profile locks and finished downloads move to the Silo profile of the same name. The old entry goes away on that device only, and your other devices offer the same move.

## Plex servers

Sodalite talks to Plex Media Server through Plex's own API. You sign in through plex.tv. Sodalite shows a four-character code and a QR code, you approve it at plex.tv/link, and every server of your account shows up. A server on your network also shows up by itself, and it opens the same sign-in.

Every Plex Home user becomes a profile in the profile picker, and a Home user with a PIN asks for it. One device can hold several plex.tv accounts.

| | On Plex |
|---|---|
| Home rows, libraries, filters, search, A to Z rail, Top Shelf | ✓ |
| The server's own Home rows | ✓, add them under Customize Home → From your server |
| Playback, resume, watched, your own rating | ✓. What the device cannot play, and every quality below Original, goes through Plex's transcoder |
| Skip Intro, Skip Commercial, the countdown on the credits | ✓, when the server found the markers (that needs Plex Pass on the server) |
| Subtitle search and download | ✓, through the server |
| Server scrub images (trickplay) | ✓, when the server made preview thumbnails |
| Downloads on iPhone and iPad | ✓, the server prepares the file. A user whose share does not allow downloads gets the same refusal as on Jellyfin |
| Music | ✓, albums and tracks |
| Live TV and recordings | need Plex Pass on the server and a tuner, not tested on a real tuner yet |
| Combine servers | ✓, also together with Jellyfin, Emby and Silo. A Home user with a PIN stays out of a combined Home |
| Edit metadata, Identify, refresh | ✓, on the server owner's own profile |
| Favorites | no, Plex has none |
| Playlists, pre-rolls, theme songs, deleting from the app | no |

**Away from home, video needs Plex Pass.** Since September 2026 a Plex server refuses video outside your home network unless the server owner or the viewer has Plex Pass (or a Remote Watch Pass). Sodalite cannot see that in advance. When the server says no, the player closes with a short notice instead of retrying. Music is exempt. At home everything plays without Plex Pass.

A few more things behave the Plex way:

- **Embedded subtitles are drawn by the server during a transcode.** Plex has no file for them, so Sodalite asks the server to burn the picked subtitle into the picture. A subtitle file next to the video still comes as its own track.
- **The relay is slow.** When only Plex's relay reaches your server, Settings → Servers and Stats for Nerds in the player say so. The relay carries about 2 Mbit/s, so pick a lower quality there.
- **Your sign-in stays with your server.** A local address gets your token only after it proved it is your server, by its certificate or by answering with its own id.

## Features

Every feature is free. Settings are named as they appear in the app.

### Browse and discover

- **Finds your server**: Jellyfin, Emby, Silo and Plex servers on your network are found automatically, or you type the address.
- **Several servers**: keep more than one Jellyfin, Emby, Silo or Plex server and switch without logging out (Settings → Servers).
- **Quick server switch**: with a second server saved, the profile tab on Apple TV (the profile badge on iPhone, iPad and Mac) shows up even if each server has one profile. Its server card under the profiles opens the server list, so you switch without going through Settings.
- **One Home for all servers**: turn on Combine servers and Home merges up to five servers into one. Continue Watching becomes one timeline, a film on two servers shows once, and a server that does not answer drops out quietly. Combine servers is set on each device and is not synced through iCloud, since who you are on the second server can differ per device. Search, genres, streaming services, Live TV, Music and the Apple TV Top Shelf work across all of them.
- **Versions from every server**: when a film is on two combined servers, its version menu lists both servers' copies under their names. Picking one from the other server moves the page to that copy, so progress and playback belong to that server.
- **Local and remote address**: give a server a local and a remote URL. Sodalite uses whichever one answers, so it also works over a VPN. Editable on iPhone, iPad and Mac (the pencil next to a server in the server list, and Edit URLs in the Seerr settings) for every server type except Plex, with a badge for the active route.
- **Your sign-in stays with your server**: a local address gets your login only after it has answered as your own server. On someone else's Wi-Fi the same address can be another device, and Sodalite sends it nothing. A second address that turns out to be a different server is refused when you save it.
- **Pages refresh themselves**: Home, libraries, the Catalog, movie and show pages, music and recordings read the server again when you come back to them after more than a minute, and about every five minutes while you stay. Your place in the list stays. Nothing is read while the player is open. On iPhone and iPad you can also pull down, and on the Mac View → Refresh (Cmd+R) does the same.
- **Home rows**: Continue Watching, Next Up, Latest Movies, Latest Shows and My Media. Turn every row on or off, change the order, merge Continue Watching and Next Up, add a Latest row per library, and give any row a name of your own.
- **Rows like on your server**: every movie and show library has a Latest row of its own in Customize Home, also the only one of its kind. On Jellyfin and Emby a first setup and Restore Defaults switch on the libraries the server shows on its own home screen (Jellyfin's "Display on home screen"). Match Server does the same for a layout you already have and leaves your other rows alone.
- **Show All**: a Home row that has more than it shows ends in a Show All card, and the list opens in the row's own order. Latest rows open newest first, Top Rated highest first, and a library's Latest row opens that whole library. Favorites (also Favorite Movies and Favorite Shows), Collections and Playlists open A to Z and can be sorted. Continue Watching, Next Up and Upcoming stay short.
- **Cards slide into place**: when you come back to Home and the order of a row has changed, its cards move to their new spot and new ones fade in. With Reduce Motion on, the row changes at once.
- **Genres row**: shows the main genres, such as Comedy or Drama, also when your server names them in another language. Set Genres to All in Customize Home and the row shows every genre your server lists, your own ones such as Christmas included.
- **Home banner**: pages through Recently Added (the newest titles you have not watched yet), Discover (unwatched titles picked at random) or Favorites, or stays off. Customize Home also sets which movie and show libraries it picks from. On Apple TV, a movie you have started shows Resume there, with the time left and a progress bar.
- **Paging the banner on Apple TV**: Left on Play goes one title back, Right on the info button one forward, round at the ends. With the sidebar, Left on Play opens the sidebar, so only Right pages. Down goes straight into the first row. The dots only show where you are, and the current one fills up until the next title. It moves on by itself, and holds while you are down in the rows.
- **Recently Released**: two optional rows that sort by release date instead of by when a title reached your server.
- **Upcoming**: an optional row with the next episode of every show you are caught up on, and when it airs. Needs a metadata plugin that lists unaired episodes; Seerr fills in the rest.
- **Arrange My Media**: Customize Home sets the order of your libraries and hides the ones you do not need, also across combined servers.
- **All Movies and All Series tiles**: once you have two movie or two series libraries, on one server or across combined ones, My Media gets a tile that opens all of them in one grid. When two servers share a library name, each tile shows its server in the corner.
- **Libraries**: Movies, Series and Collections as poster grids, with an All / Unwatched / Watched filter. Sort by title, release date, date added, rating or runtime; the sort is remembered per library and synced. Movies can be grouped into collections, following your server's setting or your own.
- **Filters**: every library grid has a Filter button next to Shuffle and Sort, with the groups Jellyfin's web client offers. Favorites and Continue Watching, features (subtitles, trailers, extras, theme songs and videos), video type (SD, HD, 4K, 3D, DVD, Blu-ray, ISO), genres, parental ratings, tags, years, studios, audio and subtitle languages, and series status on grids with shows. The lists come from the library you opened, and a group your server has nothing for stays hidden. Long lists such as Tags and Studios have a search field and run A to Z. Play/Pause on Apple TV, or Done elsewhere, closes the menu from any page and applies it.
- **Grids stay current**: a library grid checks the server again when you come back from a title or reopen the app, so a title edited on another device shows its new name and poster without leaving the grid.
- **How filters combine**: they narrow on top of All / Unwatched / Watched, and Shuffle plays from what is left. Values inside one group match any of them. Features are the exception: a title needs every feature you tick, and 3D narrows whatever video type you picked next to it. A library opens unfiltered again next time. Audio and subtitle languages show up only when your server lists them.
- **Library header**: the library name and its buttons share one line, so the posters start right below. The first button names the watch filter in use (All, Unwatched or Watched) and opens the choice. On Apple TV, Shuffle, Sort and Filter show as icons and open their label when focused. Filter keeps its count while a filter is on.
- **Library buttons on a narrow screen**: an iPhone keeps the name above the buttons. Where they still do not fit with their labels (an upright iPhone in some languages), they show as icons too.
- **A to Z rail**: every grid sorted by title has a letter rail on its edge, small libraries and combined servers included. Tap or drag a letter on iPhone and iPad, move onto it on Apple TV. The cards shrink a few points so the rail never costs a column.
- **Landscape covers on iPhone**: a library or collection whose covers are wide shows two of them side by side. With Large Cards it shows one per row, across the full width.
- **Home videos**: a Home Videos library opens as folders, and Shuffle plays everything below the folder you are in.
- **Series**: season picker, episode list and Up Next highlight. Each episode card shows its length and the day it aired. Its image plays the episode. On iPhone, iPad and Mac its title opens the episode's details, and so does Show Details under the full description on every device. Show Series next to Play leads back to the show. With Seerr connected, the episode list also shows the episodes still to come, and the season bar the seasons your library does not have yet (marked with a calendar), each episode with its date. They cannot be played. Pressing one opens the request for its season right on the page, and so does Request in Seerr, which then also shows on a show that has ended. A season's own extras (the `extras` folder inside the season folder) get a row right under its episodes.
- **Season synopsis**: three lines of it sit under the season bar. Pressing the season that is already selected opens the whole text, or uncovers it first while spoilers are hidden. On iPhone, tap the text.
- **Where a show opens**: on the episode you watched last. If you stopped inside it, that episode; if you finished it, the next one. This also holds when you started a show midway or are watching it again, where the server's own Next Up points somewhere else. Back from a few episodes in a row, the episode row and Play are on the one you just watched.
- **Collections and playlists**: open on their list of titles and play in order, starting at the first one you have not finished. A collection keeps the order set on your server, which is by release date unless you or an addon changed it. A show inside a collection is listed as the show and opens its own page. Play and Shuffle play its episodes. In a collection sorted by release date they sit between the films by air date, in any other order the show plays whole at its place. Large collections open as a grid with a Movies / Shows filter. Each collection library and your playlists can get their own Home row.
- **Search**: across your whole server, results as you type. With Seerr, actors and directors come back as people with photo, biography and filmography.
- **Recent searches**: before you type, Search lists the last eight terms you opened a result from. Pick one to search again, or clear the list. They are kept per profile and only on this device.
- **Detail pages**: the first screen is artwork, with three lines of the plot, year, runtime, ratings and format badges. More Details shows the full plot plus every audio and subtitle track, and the bottom line names the file, size, codecs and bitrate. Further down: cast, director, writer, studios, trailers and extras, and similar titles (what you have, and with Seerr what you could request).
- **The button row**: the actions you use all the time (Play, version, audio and subtitles, restart, trailer, favorite, watched) stay in the row. The rest sits behind More at its end, as a list with names: your rating, the Trakt watchlist, a show's spoiler setting, More Details, Edit Metadata and Delete. When only one of them applies, it shows as its own button instead.
- **Named ratings**: with Seerr connected, the ratings say where they come from: TMDB for movies and shows, IMDb for movies, and Rotten Tomatoes where your server has no critic score.
- **An honest Play button**: it names the episode it will start, shows the time left when you can resume, and says Play Again when you have finished.
- **Format badges**: the detail page shows what your copy really is: 4K, 1080p or 1080i for interlaced TV recordings, Dolby Vision, HDR10+, HDR10 or HLG, the audio codec, and Atmos or DTS:X. Optional badges on poster cards show the same at a glance (Settings → Appearance).
- **Spoiler protection**: optionally blur episode images and descriptions until you have started them. Each series can override it under More on its page (hold the entry for all three choices).
- **Title logos and full-bleed artwork**: title logos over the backdrop, full episode synopses, and a page that keeps text readable as you scroll. Both switchable in Appearance.
- **Watched status**: mark movies, episodes, seasons or whole series as watched or unwatched. Part-watched cards show the time left.
- **Favorites**: heart movies, series, collections or single episodes. Favorite episodes get their own Home row.
- **Favorite Movies and Favorite Shows**: two optional Home rows that split your favorites by kind. They are off until you switch them on in Customize Home, and the Favorites row keeps listing everything.
- **Your own rating**: rate a movie, show or episode from 1 to 10. Sodalite can ask when you finish a film, also when you leave during the credits (from the point where it counts as watched, at the latest 90% in). The rating is stored on your server, so other tools can read it, and an optional star shows it on cards. Not on Emby, see [Emby servers](#emby-servers).
- **Cast & Crew**: the director and writer come first, then the cast and the producers, up to 50 people. How many actors there are is up to your server, Jellyfin often stores 15 per title.
- **Filmography**: open anyone in that row to see their photo, biography and filmography. What you own comes first, and an episode they guest in opens right at that episode.
- **Delete from the app**: remove movies, series or seasons from your server, and optionally the matching Radarr / Sonarr entries through Seerr.
- **Fix metadata**: with admin rights, Edit Metadata on a movie, show or episode page changes its title, sort title, year, release date, tagline, synopsis, genres, studios, age rating and TMDB / IMDb / TVDB ids. Identify matches a wrongly recognised title to the right one, and Refresh Metadata has the server fetch it again. A title, overview, genre, studio or age rating you change is locked, so a later refresh keeps your edit.
- **Fast images**: posters and backdrops load before you reach them.

### Trakt

- **Built in, no server plugin**: connect Trakt in Settings → Trakt with a code you enter on your phone.
- **Scrobbling and sync**: what you watch is scrobbled. Watched status syncs both ways and only ever adds (nothing is marked unwatched by a sync). Marking a whole series or season watched sends only the episodes Trakt is missing, dated when you watched or marked them.
- **Ratings and resume points**: your ratings go to Trakt, Trakt ratings fill in what you have not rated, and a position you paused at in another Trakt app becomes your Continue Watching spot here.
- **Watchlist and lists as Home rows**: a title on your server opens its page; one that is missing opens in Seerr so you can request it.
- **Watchlist button**: movie and show pages have one under More, and so does a Seerr page for a title that is not on your server yet.
- The connection belongs to one profile on one device. If your server runs the Jellyfin Trakt plugin, use only one of the two. Sodalite uses Trakt but is not endorsed or certified by Trakt.

### Watch

- **Direct Play for almost everything**: H.264, HEVC (including Main10), AV1, VP9, VP8, MPEG-4 Part 2 (XviD / DivX), MPEG-2, VC-1, old Microsoft formats (MS-MPEG4 v1 to v3, WMV1 to WMV3) and old Flash video (Sorenson Spark, On2 VP6). Containers: MKV, MP4, MOV, AVI, MPEG-TS, M2TS, VOB, 3GP, WebM, OGG, ASF / WMV and FLV, with their audio. Only rare codecs like Theora and RealVideo still go through the server.
- **Fast start**: a movie's page, or a show's page with an episode picked, loads the first few megabytes of the file before you press Play, and so does the next episode near the end of the one playing. It never starts a transcode for this.
- **Preload Video** (on by default, Settings → Servers, one switch per server): turn it off for a server that fetches each stream when it is opened, for example one that downloads on demand. Then nothing reads the video before Play, and Play starts a moment later. Version, audio and subtitle choices still load as before. Silo servers never preload, so they have no switch.
- **Resuming starts sooner**: the detail page reads the first seconds at your resume position as well as the start of the file. On a slow connection to the server that is the wait you notice after Play. It adds up to 8 MB per page and follows the Preload Video switch.
- **Preload Video covers music too**: with the switch off, the next track of an album is not read ahead either, and there is a short pause between tracks.
- **Resume anywhere**: pick up where you left off, on any device. A Restart button plays from the start instead.
- **Quick return**: close a title and resume it later while the app is still open, and it starts right away from what was already loaded instead of fetching it again. Switching profile or server drops what was kept.
- **Pick your version**: when a title has several versions (rips, resolutions, editions), choose which one to play. Episodes too, also from the show's page for the episode Play starts.
- **Shuffle a series**: random episodes across all seasons.
- **Trailers**: local trailers play from your server. A title without one plays its YouTube trailer instead. On iPhone, iPad and Mac it plays inside the app.
- **YouTube trailers on Apple TV**: tvOS has no way to play YouTube inside an app, so the trailer opens in the YouTube app, right at the video. Without the YouTube app installed, only local trailers show. Menu in YouTube stays in YouTube; use the TV button or the app switcher to come back.
- **Trailers for titles you don't have yet**: a Seerr page has a Trailer button too, from the trailers TMDB lists for the title.
- **Pre-rolls** (on by default, Settings → Playback): if your server hands out pre-roll videos, for example through the Local Intros plugin, they play before a movie or episode that starts from the beginning. Skip Pre-roll jumps to the next one or straight to the movie. A resume never plays them.
- **Theme songs** (optional, Settings → Appearance → Detail Pages): a movie or show page plays its theme song from your server, fades in and out, and never starts over music from another app.
- **Theme song volume**: the same setting picks Quiet, Medium or Loud. Each step is half as loud as the next one up, and Loud is the level theme songs always had.
- **Skip Intro and Skip Recap**: one tap, using the markers your server detected. Recap auto-skip has its own setting.
- **Next episode**: plays automatically with a countdown of 5 to 30 seconds, or none. The countdown can sit on the credits or wait until the episode really ends. Without a countdown, credits and post-credit scenes play out first.
- **Stopping the countdown**: Back on the Apple TV remote (with the controls hidden), the ✕ next to the button on iPhone and iPad, Escape on the Mac. The episode then plays to its end and moves on from there.
- **Credits in the middle of a file**: a two-part episode stored as one file has credits halfway through. Sodalite only treats credits as the end when they sit within the last five minutes (a tenth of the runtime for anything longer than 50 minutes), so the card waits for the real end.
- **Daily shows**: shows that Jellyfin sorts by air date and not by episode number (talk shows, news) go on to the next air date the same way. Offline, the next air date you downloaded plays.
- **Picture in Picture**: from a player button on Apple TV, automatically when you swipe home on iPhone and iPad. Also works there for titles the software decoder plays. The window goes on with the next episode and closes after the last one.
- **Picture in Picture from an upscaled title (Apple TV)**: the title reloads for a moment without upscaling first, and stays that way for the rest of that video unless you turn upscaling back on. A live channel jumps back to live when it does that.
- **iPhone Duo**: stand it half folded and the picture plays on the upper half, while the controls, the subtitles and, in live TV, the channel list stay on the lower half. Music shows the cover above and the queue below.
- **iPhone Duo unfolded**: the inner display gets the iPad tab bar, with libraries as tabs and Settings as a gear at the end.
- **Streaming quality**: limit the bitrate when the connection is slow (Original, or 40 down to 2 Mbit/s). Files that already fit keep playing directly. Set a default (on iPhone and iPad separately for Wi-Fi and cellular) or change it in the player; it reopens at the same second.
- **Network buffer**: choose how far ahead Sodalite reads, from about 40 seconds up to Unlimited (as much as free space safely allows), so a flaky connection does not stop the picture.
- **Each byte loaded once**: subtitles inside the file use what the video already loaded, instead of fetching it a second time. Scrub previews made from the file do the same when it plays directly. On an Apple TV with a 38 Mbit/s film and picture-based subtitles that saved a fifth of the data.

### Picture and sound

- **HDR10, HDR10+, Dolby Vision and HLG**: detected automatically and played with their full metadata, including HDR10+ per-frame data. Apple TV switches your TV to the matching mode (Match Content); iPhone and iPad show it on their own screen.
- **Dolby Vision Profiles 5, 8.1 and 8.4**, and **Profile 7 too**: Blu-ray remuxes with Profile 7 are converted on the device to Profile 8.1, so your TV still shows Dolby Vision. A FEL title keeps the disc's own mapping and has its enhancement layer's brightness folded in scene by scene, which brings the picture much closer to the disc.
- **Dolby Vision on panels without it** (experimental, Settings → Picture & Streaming): the Apple TV can apply the per-frame Dolby Vision data itself instead of sending the static HDR10 layer.
- **HDR10+ first on TVs without Dolby Vision**: with Dolby Vision on HDR10 Displays set to HDR10+ First (the default on Apple TV), a file that carries both keeps its HDR10+, so a TV with HDR10+ gets it. Only files without HDR10+ take the Dolby Vision route. Pick On to use Dolby Vision for every file, for example on a TV with static HDR10 only.
- **HDR10+ as Dolby Vision** (Settings → Picture & Streaming, off by default): for a TV that has Dolby Vision but no HDR10+, many LG and Sony models for example. Such a TV shows an HDR10+ film as plain HDR10. With this on it gets the brightness of each scene as Dolby Vision.
  - The brightness comes across, the HDR10+ tone curves do not. On a TV that also has HDR10+, leave it off.
  - It works for HEVC films, not for live TV.
  - While Bitstream to Receiver sends the sound, the film plays without this data. The TV can still switch to Dolby Vision then.
  - The setting greys out when your screen has no Dolby Vision.
- **Fill that zooms past black bars** (Picture Size, in Settings → Picture & Streaming and in the player): many wide films arrive as a 16:9 file with the bars painted into the picture, so a plain fill had nothing to crop. Fill now finds where the picture really sits and zooms until it covers the screen, on every device. A film with IMAX passages keeps its full picture, and the zoom eases out before such a passage if one turns up later. In the player you can also pick the ratio yourself (4:3, 1.85, 2.00 or 2.39). Fill (Auto) greys out where it would change nothing.
- **Fit keeps the whole picture** (Picture Size, next to Original and Fill): it zooms past the same painted bars, but only until the picture reaches the screen's edge, so nothing is cut off. On an iPhone, which is narrower than a 2.39 film, a scope film then fills the width with bars above and below, where Fill would cut its sides. It greys out where it would look the same as Original, for example a film whose file already has no bars.
- **The picture uses the whole iPhone screen** (every Picture Size): iOS keeps a wide film clear of the Dynamic Island, which left black areas on the left and right. Sodalite lays the picture out across the full width, the part behind the island included.
- **Dolby Atmos**: Dolby Atmos from Dolby Digital Plus tracks lights up your receiver's Atmos sign over Apple TV, and plays as spatial audio on iPhone and iPad where supported.
- **Lossless height channels from TrueHD and DTS:X**: Apple TV cannot pass TrueHD or DTS-HD to a receiver, so these tracks normally lose their height channels. Sodalite keeps them: the engine renders the track into a mix for your speaker layout (5.1.2, 5.1.4, 7.1.2, 7.1.4 or the default 9.1.6) and sends it over HDMI as 24-bit PCM, bit for bit (AirPods get Spatial Audio, AirPlay gets Apple Positional Audio). DTS:X IMAX tracks keep their heights too. A film that has such a track opens on it in your language. On by default; pick the layout your receiver drives, or Off, under Height Channels next to Prefer Lossless Audio in Settings → Audio.
- **Lossless TrueHD, DTS-HD and 7.1** (Prefer Lossless Audio, on by default): tracks Apple TV cannot pass through reach the receiver as lossless multichannel PCM, up to 7.1. Off sends Dolby Digital Plus 5.1 instead.
- **Bitstream to Receiver** (Apple TV, experimental, Settings → Audio, off by default): sends the original Dolby Digital, Dolby Digital Plus and DTS track undecoded, so your receiver or soundbar decodes it and shows the format. It works through a TV on eARC. Turn off Continuous Audio Connection in the Apple TV's Settings → Video and Audio → Audio Format first; with it on, Sodalite notices and decodes as before.
  - Which devices play which format, as testers reported it, and what to pick for yours: [docs/bitstream-devices.md](docs/bitstream-devices.md).
  - Turn it on and each format gets its own switch. On means your receiver decodes it, off means the Apple TV does. If a format stays silent or plays noise, turn that one off.
  - **Ignore Dialnorm** (off by default) stops the receiver from turning Dolby Digital and DD+ tracks down. [What it does](docs/bitstream-devices.md#quiet-dolby-tracks).
  - **Dolby Digital, DD+** and **DTS** start on and work with most devices, also behind a TV. Some Samsung soundbars have no DTS decoder and stay silent, so turn DTS off there.
  - **DTS-HD** (under DTS, starts off) sends DTS-HD MA lossless. Without it, DTS-HD goes as plain DTS. Some soundbars stay silent with it, a Sonos for example.
  - **DTS:X** (under DTS-HD, starts on) is for a receiver that drops out because DTS:X keeps switching between DTS-HD and DTS. Turn it off and DTS:X plays decoded and lossless, while other DTS still goes to the receiver.
  - TrueHD is always decoded by the Apple TV. Sending it undecoded needs an audio setting that Apple does not document, and apps in the App Store may only use documented ones.
  - A TV that offers only 48 kHz over eARC keeps DTS-HD from going out, and Dolby Digital Plus too, which needs 192 kHz. Dolby Digital Plus then plays decoded, and DTS-HD goes as plain DTS.
  - Night Mode, Dialogue Boost and Speakers need the decoded sound, so with one of them on a track plays decoded.
  - The first sound after starting a title took about a second in our tests, or two to three when the Apple TV had to switch its HDMI output over first. Please tell us what your receiver shows. A pause and a seek keep the format on the receiver.
  - Live TV, playback speeds other than 1x and AirPlay or Bluetooth outputs always play decoded. Changing the speed or the output during a film switches to decoded sound on the spot; back at 1x the receiver gets the original track again.
- **Soundbar on legacy ARC** (not eARC): it takes only stereo PCM, so turn off both Height Channels and Prefer Lossless Audio to keep surround; those tracks then play as Dolby Digital Plus 5.1. Sodalite cannot tell ARC from eARC on its own, since tvOS reports the same channel count for both.
- **Film on NTSC DVDs**: a film-shot show or film on an NTSC DVD (24 fps film with its 3:2 pulldown baked into 29.97i video) gets its original film frames back and plays at 23.976 fps, instead of being deinterlaced. With Match Frame Rate on, Apple TV switches the TV to 23.976 Hz. The player looks at the first frames when it starts, and true interlaced video keeps the deinterlacer. Stats for Nerds shows it as IVTC and says whether it runs on the GPU or the CPU.
- **Decomb Interlaced Video** (Settings → Picture & Streaming, on by default): many 1080i and 480i broadcasts were filmed as whole pictures (news, studio shows, many series) and only sent as interlaced fields. The usual deinterlacer softens them wherever something moves. Sodalite puts those fields back together, so they keep their full detail; true interlaced video such as live sports looks as before. It needs an A14 chip or newer (Apple TV 4K 3rd generation, recent iPhones and iPads, any Mac with Apple silicon); older devices keep the usual deinterlacer. On an Apple TV 4K with A15 it uses about 58% of the time each 1080i frame allows, against 43% for the usual deinterlacer, and drops no frames. Turn it off to compare. Stats for Nerds names the filter as bwdecomb_videotoolbox when it runs.
- **Enhanced Upscaling** (Settings → Picture & Streaming, on by default): sharpens SD, 720p and 1080p video before it reaches a larger screen. One setting with three values: Off, On, and On + Animation (the default), which gives animated titles a scaler made for drawn lines. Apple TV itself stretches 1080p to a 4K TV with simple bilinear scaling; Sodalite uses Lanczos, which keeps clearly more fine detail (hair, foliage, text). A player button turns it off and on for the video that is playing.
  - Upscaled titles play in Sodalite's software player, live channels in 1080i included. HDR and Dolby Vision are never upscaled.
  - Channels you add in Multiview are not upscaled. If you keep watching one of them, it is upscaled from the next channel change on.
  - **Atmos on Apple TV:** with Height Channels on (the default), a title with Dolby Digital Plus Atmos is upscaled too, and Apple TV decodes the Atmos itself, heights included. With Height Channels off, a title that starts on such a track is not upscaled, so its Atmos is not lost. The player then has no upscaling button for it.
- **Animation Style** (Settings → Picture & Streaming, used with "On + Animation"): how the scaler for drawn lines treats animated titles. Sharp (the default) cleans up blur and compression and draws lines darker, which suits most anime. Soft is gentler, for clean 720p sources. Natural only sharpens and keeps film grain and painted texture. Apple TV and iPhone run the small version of the scaler; Macs and iPads with an M chip run a larger one (on a MacBook Air M1 it takes about 22 ms of each 42 ms frame of 1080p film). A device that cannot keep up steps down to a smaller version by itself. Stats for Nerds shows the step that runs, for example "Restore M → Line Art 2x M".
- **EWA Lanczos**: where the picture grows by a whole number (720p to a 4K TV is 3x, 1080p is 2x), Enhanced Upscaling uses EWA Lanczos, which draws slanted and curved edges with fewer jagged steps. Other sizes keep the plain Lanczos. If the device cannot keep up, the player drops back to Lanczos for that video by itself. Stats for Nerds names the scaler that runs ("EWA Lanczos", or "Lanczos (fallback)" after such a drop).
- **Surround**: 5.1 and 7.1 with the correct channel layout.
- **Dialogue Boost, Night Mode and Speakers**: lift voices over music and effects, compress loud scenes (always, or between two hours you set), and fold surround down to stereo or 5.1. Set them in Settings → Audio, per device. Dialogue Boost and Night Mode in the player's audio menu change only the film or show that is playing (a show keeps it for every episode), so turning Night Mode off for one film leaves it on for everything else; stepping back to the Settings value ends the exception. Speakers in the player still change the device. While one is on, the track is no longer passed through as its original bitstream.
- **Audio Delay**: shifts the sound against the picture in 25 ms steps, up to half a second either way. For a TV or receiver whose processing puts lips and voices out of sync. Plus plays the sound later, minus earlier. One value per device, set in Settings → Audio or in the player's audio menu (left and right step it, Select resets it). A change while playing holds the picture for a moment while the engine re-times the audio.
- **LFE in Stereo Downmix**: with Speakers on Stereo, the .1 bass channel (LFE) goes into left and right instead of being dropped. Meant for a 2.1 system whose subwoofer hangs off a stereo amp or streamer, behind a TV that only passes two channels on.
- **Surround on headphones**: set Speakers to Headphones and surround sound, height channels from TrueHD and DTS:X included, is rendered into stereo that sounds around you instead of inside your head. It works on any headphones, Bluetooth too, because it leaves as plain stereo. Apple's spatial mixer places each speaker of the mix around the listener, without head tracking. Not meant for speakers.

### Subtitles and tracks

- **Every subtitle format, drawn on the device**: SubRip, ASS, SSA, WebVTT, mov_text, PGS, DVB, DVD, CEA-608 closed captions and DVB Teletext, embedded or as `.srt` / `.ass` / `.vtt` files. Your server never burns them into the picture.
- **Subtitles at a lower streaming quality**: when the server converts the video, it hands each subtitle track over as a file of its own, picture-based ones included. The first pick of a text track can take up to a minute on a large file, because the server reads every subtitle out of the whole file first. Until the first line arrives, the player shows "Loading subtitles…" where it will appear.
- **No wait on the first subtitle (server tip)**: install Jellyfin's [Subtitle Extract](https://github.com/jellyfin/jellyfin-plugin-subtitleextract) plugin and the server extracts subtitles ahead of time, so a pick at a lower quality shows at once. Its setting "Extract subtitles and attachments during library scan" covers titles as they are scanned. For titles already in your library, run its scheduled task "Extract Subtitles" once (it has no schedule of its own). The extracted copies take up space on the server.
- **Why Sodalite does not extract early itself**: extraction reads the whole file from the same disk the conversion reads from. On a test server that slowed a converted stream below real time, so the app only asks for a subtitle once you pick it.
- **Tracks the server missed**: the subtitle menu lists every track inside the file, also the ones your server's scan did not record, and closed captions carried in the video picture itself.
- **Styled ASS / SSA**: original fonts, colors and positions, or plain text if you prefer (Settings → Subtitles).
- **Characters no font has**: when a styled track needs characters that neither the file's fonts nor the device's have (Chinese next to English, say), that track switches to plain text so nothing goes missing. A few odd symbols do not count, it takes five different characters the track cannot draw. Your setting stays on styled, and styling comes back if the file's own fonts arrive later and cover them.
- **Forced subtitles**: signs and foreign dialogue still show while subtitles are off, like a disc player. On by default, Settings → Subtitles → Automatic forced subtitles turns it off.
- **Subtitles on skip back**: skipping back turns subtitles on until you are past where you jumped from, then off again. Also works in live TV's timeshift.
- **Search and download subtitles** in the player when your server has none. Matches by file hash get a badge.
  Chinese comes as two entries, ZH-CN (Simplified) and ZH-TW (Traditional), because the OpenSubtitles plugin reads plain Chinese as Simplified.
- **Dual subtitles**: show a second text track above the first, for example the original plus a translation.
- **Audio track switcher**: change language or mix while you watch. At a lower streaming quality the server converts one audio track, so a new pick restarts the stream at the same second.
- **Pick tracks before Play**: the Audio & Subtitles button next to Version on a movie or episode page picks the audio and subtitles of the version Play starts. The pick plays from the first second and is remembered like one made in the player. Untouched, it says Automatic and the player chooses as usual.
- **Subtitles always on**: set Settings → Subtitles → Preferred Subtitle Language, and every title that has a track in that language starts with it on, whatever the audio (a track you picked yourself for that title or series still wins). Left on Auto, subtitles only come on by themselves for foreign audio, if that switch is on.
- **A second subtitle language**: once a preferred subtitle language is set, Fallback Subtitle Language below it says what to show when a title has none in the first one, for example Swedish, else English. A preferred language that has only forced or signs subtitles counts as missing here. Subtitles on skip back follow the same order.
- **Remembered tracks**: your audio and subtitle choice comes back for that movie, or for the whole series. Matched by language and type, not track number, and synced with your profile. A remembered track plays from the first second, even when the file has another track in the same language before it.
- **Subtitle style** (Settings → Subtitles → Subtitle Style): font, weight, size, color, background, position and delay. Text Opacity makes the words see-through, and with the Box background, Box Opacity sets how dark the box behind them is (60% by default) and Box Shadow puts a shadow under the words as well. These work on text subtitles only; picture-based ones like PGS keep the look they came with.

### Player controls

- **Custom player**: our own transport bar and info panel, with the gestures and feel of Apple's player.
- **Scrub previews**: frame-exact thumbnails, generated on the device, so they work even without trickplay images on your server. Optionally use your server's trickplay images instead. Those are fetched in the background a few seconds into playback, so a fast swipe has a picture at every step.
- **Click to pause** (Apple TV): a click pauses and resumes right away. Up or Down shows the controls. Works well with TV remotes over HDMI-CEC.
- **Instant skip**: left or right seeks at once; quick presses add up into one seek.
- **Fast forward and rewind**: hold left or right on the Apple TV remote for 8x, press again for 32x and 128x (256x on long films). Select plays from there, Back cancels.
- **Separate skip intervals**: 5, 10, 15 or 30 seconds, set separately for back and forward.
- **Scrub by Touch** (Settings → Playback): pick how the Siri Remote's touch surface moves the playhead. **Swipe** (the default) drags left and right. **Circle the Ring** is the jog gesture from Apple's own player, for the Siri Remote 2nd generation or later. Circle your thumb around the outer ring, clockwise to go forward or anticlockwise to go back. Like a swipe, it works while the video plays or is paused. Turn slowly to find a single line of dialogue (a minute per circle), faster to cross a long film (up to a fifth of it per circle). It also works from the buttons above the timeline. There it takes a quarter circle first, then focus returns to the timeline. Click to jump there. While you scrub, an uneven swipe stays on the timeline. Press up to reach the buttons. **Off** leaves only the left and right presses, so a resting thumb cannot move the timeline.
- **From Start**: jump back to the beginning without leaving the player.
- **Playback speed**: 0.5× to 2×. Where the app decodes the video itself, for example while it upscales a 1080p film, the menu goes on to 2.5× and 3×.
- **Clock and end time** (on by default, Settings → Playback): while the controls are up, the player shows the time and when the title will end. The end time sits by the remaining time, counts in the playback speed and follows a scrub, so it also says when you would finish from there. Live TV shows the clock only.
- **Now Playing controls**: the skip buttons in Control Center and the Apple TV Now Playing panel work too. On the Mac, the play/pause key and the other media keys control the player.
- **Buttons that say what they are**: the player buttons show only their icon until you move to one. Then it reads "Subject: value", for example "Subtitles: English" or "Speed: 1.5×". A switch that is on (upscaling, Stats) and a button away from its usual setting (subtitles on, a lower quality, a speed other than 1×) show their icon in your accent color. Skip, Next Episode and Return to Live always keep their words. On iPhone and iPad VoiceOver reads the same "Subject: value", and on the Mac it is the tooltip.
- **Your own button layout**: Settings → Player Controls lists every player button. Hide what you never use and set the order, separately for video and live TV. On iPhone and iPad this includes the top bar buttons and the brightness and volume swipes.
- **Stats for Nerds**: an optional panel with everything about the stream: codecs, resolution, exact frame rate (23.976, not 24), HDR format, audio format and channels, bitrate, buffer, network speed, dropped frames and A/V sync. On Apple TV it also shows the refresh rate the TV is running at, so you can see whether Match Frame Rate landed on the right mode. A second switch adds engine diagnostics.

### iPhone and iPad

- **Offline downloads**: movies, episodes or whole seasons, in the original or a smaller version, with your audio and subtitle choice. A title with several versions downloads the one selected on its page. What you watch offline syncs back to your server later.
- **Download from any list**: hold a movie or episode (right-click on the Mac) and pick Download. It takes the version Play would start.
- **Download quality**: Sodalite asks for the quality on every download until you pick one under Settings → Downloads → Download Quality. Then every download starts at once, whole seasons included. A file already smaller than the picked quality downloads as it is.
- **Paused downloads stay with your server**: a paused download continues only on the address it started from. Resumed on another network, it starts over, so your sign-in never goes to an address that has not proved it is your server.
- **AirPlay** to any AirPlay display, with HDR and surround preserved.
- **AirPlay with software-decoded titles**: these draw on the phone itself, so an AirPlay device gets only the sound, and the player says so. For interlaced TV recordings and channels it offers Show on TV, which moves the title to a route the Apple TV plays itself, at the same position (fast motion can show some combing there, since the phone's deinterlacer is not in the chain). Screen Mirroring carries the picture anyway, so the hint stays away while the screen is mirrored.
- **HDMI adapter**: plug in a USB-C to HDMI adapter and the video fills the TV, with HDR, Dolby Vision and frame rate matching. Subtitles and software-decoded titles (MPEG-2, for example) move to the TV too, while the phone keeps the controls. The picture stays on the TV when the device locks.
- **Rotation lock**, **child lock** (blocks all touches, hold the pill to release) and a **format badge** showing what is playing.
- **Made for touch**: swipe to scrub, tap to pause, controls that stay clear of the notch in portrait and landscape.
- **Keyboard on iPad**: Space plays and pauses, arrow keys skip, holding one scrubs with previews.

### Live TV and recordings

- **Overview**: Live TV opens on what is on right now, sorted by category.
- **Program guide**: a full grid with channel column, time ruler and a live now-line. Open a program to watch or record it.
- **Channel favorites**: star channels; favorites come first.
- **Large IPTV playlists**: every channel loads, even on playlists with tens of thousands of entries, so search and favorites reach all of them. The first 200 show right away, the rest follow in the background.
- **Channel up and down** (Apple TV): Up and Down, or the channel keys on a TV remote, switch channels in the player.
- **Multiview** (Apple TV): up to four channels at once. Sound follows the selected tile, a click makes it full screen, holding picks another channel.
- **Timeshift**: pause and rewind live TV with frame previews, then Return to Live. Keep 10, 30 or 90 minutes or 3 hours (Settings → Picture & Streaming), within the free space.
- **Live delay**: play 10 to 45 seconds behind the broadcast so a slow connection does not stall. Off by default.
- **A real programme bar**: the bar shows the programme on air with its start, end and what is already recorded, and names what comes next.
- **Tuners are given back**: when the Apple TV sleeps or the TV turns off, the tuner is released.
- **Recordings and timers**: record a show or a whole series, manage timers, and watch recordings while they are still running.
- **Fast channels**: most channels play straight from their source in seconds, with a fallback through Jellyfin. Dead sources fail fast with a clear message.
- **Broadcast picture**: interlaced channels (1080i, 576i) are deinterlaced on the fly.
- **Live subtitles**: channel subtitles in your style and language, including the WebVTT tracks public broadcasters send.

### Music

- **Your music library**: browse by album and play with a Now Playing screen, cover art, scrubbing and background playback.
- **Albums play without a gap**: while a track plays, Sodalite hands the next one to the engine, so a live album or a DJ mix runs from track to track without a pause. That holds when both tracks play the same way. A pair the engine plays through different paths (a FLAC followed by an M4A, for example) is loaded at the end instead, with a possible short gap. It follows the Preload Video switch of the server in Settings → Servers.
- **Ambient Now Playing** (Apple TV): after a few seconds the controls step aside and leave the artwork, like Apple Music.
- **Atmos music keeps its heights**: a Blu-ray audio rip with TrueHD Atmos or DTS:X in your music library (an `.mka` file, for example) plays with its height channels, like a film does. It follows Height Channels and Prefer Lossless Audio in Settings → Audio.
- **Volume Normalization** (optional, Settings → Audio → Music): every track plays at the loudness Jellyfin measured, so an old quiet master no longer sits below a loud new one. Per Track evens out every song, Per Album keeps an album's own quiet and loud moments. Quiet tracks are raised too, with a limiter so they don't clip. It needs the LUFS scan on your music library (library settings in Jellyfin, then the Audio Normalization task).

### Request what's missing (Seerr)

- **Browse**: trending, popular and upcoming movies and shows, right in the app.
- **Request**: a movie, a whole series or single seasons, in one sheet.
- **Episodes**: a show's page lists the episodes of each season, each with its length and the day it aired or will air.
- **Film series**: a movie that belongs to a collection (John Wick, Toy Story) links to it and requests every missing part at once.
- **Status**: see what is approved, declined or downloading. A movie or season that is not out yet shows its release date, and one that is out but that Radarr or Sonarr found no release for reads No source found.
- **Download progress**: while Radarr or Sonarr fetches a title, its card, My Requests and its page show how far along it is, and the page shows the time left. Once the files are in, it reads Importing until the title is ready. The progress updates while you watch.
- **Badges that keep up**: a card in the Discover rows shows its new status as soon as you request it or it becomes available. The rows refresh in place, without losing your scroll position.
- **Honest availability**: a title deleted in Radarr / Sonarr shows as gone, not "available", and can be requested again.
- **Single sign-on**: sign in once; Sodalite handles the Seerr session.
- **Admin**: with admin rights, approve, decline, edit or delete anyone's requests.

### Make it yours

- **Appearance**: artwork style, card size, title logos, badges, and whether ratings show at all. Three free accent colors and Graphite Glass or OLED Black backgrounds. The optional Supporter Pack adds Pastel, Bold, Electric and Cinematic palettes and animated Aurora and Noir backgrounds. On Apple TV HD and Apple TV 4K (1st generation) those two stay still, since the older chips stutter under them.
- **Tab bar or sidebar** (Apple TV): navigate from the bar at the top or from a sidebar that carries your accent color. The bar loads a page only once you stop on its tab, so moving past others does not slow it down.
- **Tabs**: choose which tabs show and in what order. Turning off Catalog also hides Seerr results in Search, for a family setup.
- **Libraries as tabs** (Apple TV, iPad, iPhone Duo unfolded): pin a library like Movies as its own tab, anywhere between Home and Settings.
- **Favorites and My Media as tabs**: turn them on under Settings > Tabs and each gets a tab right after Home, on every device. A tab loads when you first open it.
- **More on iPhone**: the iPhone bar holds five tabs. The ones that do not fit go into More, where each opens with its own back button and keeps its place when you switch tabs.
- **Quick Connect with a QR code**: next to the code, Sodalite shows a QR code. Scan it with your phone and your Jellyfin server's approval page opens with the code filled in (on Silo, its activation page). If you are not signed in there, the page asks for that first. On iPhone, iPad and Mac, **Open sign-in page** opens the same page in your browser, so there is nothing to scan.
- **Profiles**: keep several sign-ins per server and switch without a password. The picker can come back after the app was in the background. Sign out on all devices revokes a sign-in on the server (Jellyfin, Emby and Silo; on Plex you sign out per plex.tv account). On Plex, Add another profile signs in another plex.tv account.
- **Playback settings on four pages**: Playback (episodes, skipping, player controls), Picture & Streaming (picture size, upscaling, quality, buffers), Audio (language, speakers, night mode, music) and Subtitles (language and style).
- **Settings per profile**: each profile has its own playback and appearance settings, tabs, Home rows and sorts, synced through iCloud. Settings that describe the device (buffers, audio output, Dialogue Boost, Night Mode, Audio Delay, Top Shelf) stay with the device (a Dialogue Boost or Night Mode set in the player belongs to that profile and title), and the settings screens say which is which.
- **Parental controls**: a Guardian PIN, and per profile: opens freely, needs a PIN to open, or needs the PIN to leave. A profile can have its own PIN. The Guardian PIN protects logging out, servers, tabs, Seerr, iCloud and the parental settings.
- **iCloud Sync**: servers, sign-ins and settings sync across your devices, end-to-end encrypted. Manage it in Settings → iCloud Sync, push or pull by hand, or delete your iCloud data.
- **Watch Stats**: your totals, completion rate, hours, top genres and most-rewatched titles, worked out on the device.
- **26 languages**: Czech, Danish, Dutch, English, Finnish, French, German, Greek, Croatian, Hungarian, Italian, Japanese, Korean, Norwegian, Polish, Portuguese (Brazil and Portugal), Romanian, Russian, Slovak, Spanish, Swedish, Turkish, Ukrainian, Chinese (Simplified and Traditional).
- **Design**: dark and minimal with the artwork first, Liquid Glass accents, and controls made for each input: Siri Remote, touch, keyboard and mouse.
- **Posters that lean** (Apple TV): a focused poster, episode still or cast photo tilts with your thumb on the remote's touch surface and settles back when you let go. Reduce Motion turns it off.

### Privacy and troubleshooting

- **No tracking**: no analytics, no ads, no third-party SDKs. Sign-ins stay in your Keychain and your own iCloud.
- **What your server sees**: Sodalite names itself by device type (Apple TV, iPhone, iPad or Mac), never by the name you gave the device. Jellyfin shows it in its device list, and addons can use it to tell your devices apart, for example to offer smaller versions on the phone.
- **Self-signed certificates**: accept a certificate once, by its fingerprint, for that one address. A changed certificate asks again; there is no "allow anything" switch. Seerr asks the same way, for its own address.
- **Diagnostic Log** (Settings → Diagnostic Log): the last 300 lines from the app, so a bug report can carry the real error. Access tokens are removed. Profiles and servers appear as short ids instead of their names, and the public address of your server as an alias like `host-3f2a91bc`. Jellyfin's item ids are replaced the same way (`id-7c1e5a90`), because Jellyfin plays a file to anyone who knows the server address and the item id, without a login ([jellyfin#13984](https://github.com/jellyfin/jellyfin/issues/13984)). Addresses in your home network and the titles you play stay readable. A log file started before 1.2 keeps the names, addresses and ids it already holds. Nothing is uploaded. Copy it on iPhone and iPad; on Apple TV, Export shows a QR code that opens it on your phone. An optional log file keeps up to 32 MB across restarts, and Delete Persistent Log removes it. While it is on, the log also says why the app crashed last time, except when the system ended the app for using too much memory or for hanging. It also notes why subtitles came on or stayed off when a title starts, whether from a remembered pick, the language settings or a forced track.

## Under the hood

Sodalite is a native SwiftUI app on top of **[AetherEngine](https://github.com/superuser404notfound/AetherEngine)**, our own open source video engine. AetherEngine reads the files with FFmpeg, plays HEVC, H.264 and hardware AV1 through Apple's own player, decodes everything else in software, and does the audio work (Atmos, height channels, Dialogue Boost). Its [website](https://aetherengine.superuser404.de) and README explain how.

## Report a bug or ask a question

- **[Issues](https://github.com/superuser404notfound/Sodalite/issues/new/choose)**: bugs and concrete feature requests. A copy of the Diagnostic Log helps a lot.
- **[Discussions](https://github.com/superuser404notfound/Sodalite/discussions)**: questions, ideas, show and tell.
- **[Discord](https://discord.gg/P7NvpzNqnG)**: quick questions and release news.

Discord is the fast lane, GitHub is the record: anything that should still be findable next year goes into an Issue or a Discussion. Not sure which? Start a Discussion.

What is planned next is in [ROADMAP.md](ROADMAP.md).

New issues and pull requests are first read by Quint, an automated assistant (Claude). It labels an issue and asks for missing details, and it reviews a pull request after every push. It never merges, closes or decides anything; a person reads everything too.

## Build from source

```bash
git clone https://github.com/superuser404notfound/Sodalite.git
cd Sodalite
open Sodalite.xcodeproj
```

Pick the `Sodalite-tvOS` or `Sodalite-iOS` scheme and a matching destination, then run. Xcode 26+ and Swift 6.0+ are required. AetherEngine is a Swift package pinned in `project.yml`; Xcode fetches it automatically.

- To work on the engine too, clone [AetherEngine](https://github.com/superuser404notfound/AetherEngine) next to this repo and point the package reference at your local copy.
- The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). The generated project is committed, so a plain checkout builds. After changing `project.yml`, run `Scripts/generate-project.sh`.
- A free Apple account (Personal Team) can sign a device build once the capabilities it may not use are gone from the entitlements: iCloud, User Management, Push, multicast networking and App Groups. Such a build runs with iCloud sync off. The app reads the embedded provisioning profile at launch and leaves sync off when the profile lists no iCloud container, so it no longer crashes there (#274). Without App Groups the Top Shelf has no session to read.
- AetherEngine has a macOS command line tool for testing playback without a device: see its [CLI docs](https://github.com/superuser404notfound/AetherEngine/blob/main/docs/cli.md).
- Jellyfin, Emby, Silo and Plex all meet one set of backend tests (`SodaliteTests/BackendContractTests.swift`). They run against fakes on every test run, and against a real server when you name one, for example `TEST_RUNNER_SODALITE_SILO_URL`, `_USER` and `_PASSWORD` (`JELLYFIN` and `EMBY` work the same way, Plex takes `TEST_RUNNER_SODALITE_PLEX_URL` and `_PLEX_TOKEN`). A live run marks one movie played and back, and favorite and back where the server has favorites (Plex has none), plays it for 15 seconds, and leaves the server as it found it.
- The App Store screenshots are rendered by a small Node + Playwright pipeline in [`Tools/appstore-shots/`](Tools/appstore-shots/README.md).

## Open source

Sodalite is **GPL-3.0 with an Apple Store / DRM exception**: study it, fork it, build your own, but changes must stay open. The exception keeps App Store and TestFlight distribution legal. AetherEngine is **LGPL-3.0** with the same exception, so other apps can use it while engine improvements flow back.

Sodalite is free and stays free. If you want to say thanks, there is a [Ko-fi](https://ko-fi.com/superuser404), an in-app Tip Jar and an optional Supporter Pack with cosmetic extras. Every functional feature stays free.

Built by [Vincent Herbst](https://github.com/superuser404notfound) in close pair programming with **Claude** (Anthropic); nearly every commit carries a `Co-Authored-By: Claude` trailer.

## Related

- [AetherEngine](https://github.com/superuser404notfound/AetherEngine): the video engine behind Sodalite
- [Jellyfin](https://github.com/jellyfin/jellyfin): the free software media system
- [Seerr](https://github.com/seerr-team/seerr): request management for Jellyfin

## License

[GPL-3.0 with Apple Store / DRM Exception](LICENSE).
