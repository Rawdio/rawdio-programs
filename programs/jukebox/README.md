# Community Jukebox

Listen to music together. Start a listening group with internet radio, your own Subsonic server (Navidrome, Airsonic, Gonic, Funkwhale, ...) or a direct HTTPS audio link, and everyone who joins hears the same song at the same moment.

## What it does

- **Listening groups.** Several groups can play at once; anyone can join one, start their own, or move between them.
- **Shared libraries.** A group can share up to four Subsonic libraries. Members browse playlists, new albums and search them as if they were their own.
- **One queue per group.** Now playing and Up next are the same for everyone in the group.
- **Fresh lists and seeking.** Refresh (or Ctrl+R) reloads a library, playlist or album; drag the seek bar to preview a position and let go to jump there.
- **Internet radio.** Thousands of stations from the free [radio-browser.info](https://www.radio-browser.info) directory: popular and trending, genres, a country, and search. Star stations to keep them; the stations people in your group star show up as Group favorites. Your stars and the group's still play when the directory is down.
- **Links.** Paste any HTTPS audio stream, or a `radio.garden/listen/...` page.
- **On your phone's lock screen.** The song shows with play / pause, next, previous and seek; they act for the whole group, like the player bar (needs a Rawdio app with lock-screen controls).
- **Plays nice with voice.** Music is ducked while people talk, and echo cancellation removes it from your mic.

## Privacy

Your Subsonic password is never kept or sent anywhere: the app keeps only a salted token (the standard Subsonic login). When you share your library with a group, that token goes only to the group's members, directly through the community relay, so they can stream from your server; the server keeps no copy, and the public group list holds only names and hostnames. Share your library only with people you would let use your Subsonic account. Before the program reaches a site it didn't declare (a Subsonic host, a pasted link), Rawdio asks you first, because that site will see your IP address. Radio stations are the exception: the program may play any radio station without asking each time (the install card says so), and the station you listen to sees your IP address, as with any radio app. Your starred stations stay on your device; your 12 newest are shared with the people in your listening group.

## Asks for

`media` (streams audio, from any radio station), `http` (talks to radio-browser.info, Subsonic and Radio Garden), `storage` (remembers your server and starred stations), `room` (member names, to show who is listening). Up to 32 people per session.
