# Roadmap

What is being built next, and nothing else. There are no dates on this page. Sodalite is built by
one person in his spare time, and a date here would be a guess wearing the costume of a promise.

The buckets, once they have content:

- **Next**: being designed or built right now
- **Later**: decided, not scheduled
- **Considering**: still an open question, feedback welcome
- **Not planned**: decided against, with the reason

Only buckets that hold something appear below. Everything else lives in
[Issues](https://github.com/superuser404notfound/Sodalite/issues) and
[Discussions](https://github.com/superuser404notfound/Sodalite/discussions). A request that is
not on this page has not been rejected, it has simply not been picked up yet.

## Later

### Something to browse before you type ([#107](https://github.com/superuser404notfound/Sodalite/issues/107))

Search is the only tab that shows nothing at all until you start typing, which on a remote is the
most expensive thing it could ask for. It gets the two things that belong on an empty search
screen: your recent searches, and a grid of genre tiles you can walk into. The genres are the same
tiles Home already shows, pointing at the same grids Home has already loaded, so picking one lands
on content instead of a spinner.

The search field itself is settled. On Apple TV the tab runs on the system search (the one the App
Store and the Apple TV app use), with dictation, the system keyboard and system focus handling, so
the browse screen goes into the empty space under its keyboard.

### Pinning a Silo server's certificate

Sodalite remembers the TLS key a Silo server showed the first time and refuses a different one
later. Today a Silo, like a Jellyfin, proves itself by answering with its own server id before it
gets your sign-in. That keeps a stranger on another Wi-Fi out, but it cannot tell a real
certificate from one a machine in the middle presents.

### The A to Z rail on Silo

The letter rail comes to Silo grids too. Silo pages its grids with a cursor instead of a position,
so the rail Jellyfin uses has nothing to jump to there. Silo can list which letters a grid holds and
start a page at a letter, and the rail would use exactly that.

### Silo's own TV channels

The channels Silo makes from your library, with a schedule of films and episodes, appear in Live TV
next to the real ones. Silo plays them as library files from a position in the schedule, not as a
stream, so the player needs a way to follow the schedule from one file to the next. Channels from a
tuner or a playlist already play.

### Silo box sets from the movie page

A movie that belongs to a Silo box set links to it from its page. Sodalite can already open a Silo
box set and list its films, but nothing leads there yet. Silo's library grids never show box sets,
and Jellyfin's movie pages have no such link either, so it needs a small piece of new UI.

## Considering

### A Home that keeps up on its own ([#117](https://github.com/superuser404notfound/Sodalite/issues/117))

Jellyfin can say what changed instead of being asked. The server keeps a socket open and announces
it, and Home could follow that live: a row moves while you are looking at it, and how old the shelf
is stops being a question at all.

Today Home refetches at moments Sodalite can recognise: coming back to the tab, the app coming back
to the foreground, anything you changed yourself, and about every five minutes while you stay on it.
That covers what it can see, and it will always be a guess about what it cannot. Start a film on a
laptop in another room and it appears in Continue Watching the next time one of those moments comes
round, rather than the moment it happens.

What is not settled is whether it earns its keep. It means a second live connection held open on a
device that spends most of its life asleep, and reconnect handling for every way that connection
can quietly die, to replace something that already refreshes when you come back. That is why it
sits here rather than in Later. Thoughts welcome in the issue.

### Simkl next to Trakt

Connect a Simkl account the way you connect Trakt today, with a code you enter on your phone. What
you watch would be scrobbled, and watched status and your ratings would sync. Asked for on Reddit.

Simkl's API [has the pieces for it](https://api.simkl.org/guides/sync.md). Two things are open. Its
[terms](https://api.simkl.org/api-rules.md) ask for a commercial license above a certain income, and
a free Simkl account gets [500 requests a day](https://api.simkl.org/resources/rate-limits.md), so a
sync has to be frugal. It would not make 1.2.
