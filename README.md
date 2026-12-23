<p align="center">
  <img src="site/logo.png" width="88" alt="Rawdio">
</p>

<h1 align="center">Rawdio Programs</h1>

<p align="center">
  Shared music, games and tools that run inside your <a href="https://rawdio.app">Rawdio</a> community.<br>
  <b><a href="https://rawdio.github.io/rawdio-programs/">Browse and install them →</a></b>
</p>

---

### Games

| Program | What it is | Asks for |
|---|---|---|
| [**Chess**](programs/chess) | Two seats at each table and up to three tables at once: sit as White or Black, start your own game when a table is busy, or watch any of them. | `audio` |
| [**Reversi**](programs/reversi) | Place a disc so it traps a line of the other colour, and they all turn yours. | `audio` |
| [**Four in a Row**](programs/fourrow) | Drop discs and get four in a line. | `audio` |
| [**Minefield**](programs/mines) | Clear a minefield together: one board for everyone in the program, with each person's last squares ringed in their colour and an end card that says who cleared what. | `audio` |
| [**Bricklight**](programs/bricklight) | A neon brick breaker. | `audio` `storage` |
| [**Skyhop**](programs/skyhop) | Bounce up through a sky that changes as you climb. | `audio` `storage` |
| [**Rawdio Pong**](programs/pong) | Classic two-player paddle tennis inside your community. | `audio` |

### Party & quiz

| Program | What it is | Asks for |
|---|---|---|
| [**Quiz Blitz**](programs/quiz) | A live multiple-choice quiz game. | `audio` `storage` |
| [**Quiz Buzzer**](programs/buzzer) | A game-show buzzer for quiz nights in voice. | `audio` |
| [**Spin the Wheel**](programs/wheel) | Let chance decide who goes first, what to play or who pays. | `audio` `storage` |
| [**Pixel Board**](programs/pixels) | A shared 32 × 32 pixel canvas everyone paints together: pen, eraser, fill, colour picker, a mirror for symmetric drawings and undo of your own strokes. | `storage` |
| [**Soundboard**](programs/soundboard) | A rimshot for a bad joke, applause for a good one, an air horn for a win. | `audio` |

### Tabletop

| Program | What it is | Asks for |
|---|---|---|
| [**Dice Tray**](programs/dice) | Roll dice for the whole table, or privately for yourself. | `audio` `storage` |
| [**Initiative**](programs/initiative) | Turn order, hit points and conditions for a tabletop fight, shared with the whole table. | `audio` `storage` |
| [**Scoreboard**](programs/score) | Keep score for a board game, a quiz or a tournament night. | `audio` `storage` |

### Music & sound

| Program | What it is | Asks for |
|---|---|---|
| [**Community Jukebox**](programs/jukebox) | Listen to music together. | `media` `http` `storage` `room` |
| [**Beat Grid**](programs/beats) | A 16-step beat everyone edits and hears together: four drum rows, a five-note melody on a pentatonic scale (so any combination sounds good) and a bass line. | `audio` `storage` |
| [**Soundboard**](programs/soundboard) | A rimshot for a bad joke, applause for a good one, an air horn for a win. | `audio` |

### Plan & decide

| Program | What it is | Asks for |
|---|---|---|
| [**Quick Poll**](programs/poll) | Ask everyone in the program a question and watch the answers come in live. | nothing extra |
| [**Find a Time**](programs/schedule) | Everyone paints when they are free this week, and the grid shows when most people can make it, in each person's own time zone. | `storage` |
| [**Planning Poker**](programs/estimate) | Estimate a task together without anchoring on the first number said. | `audio` `storage` |
| [**Shared List**](programs/list) | One checklist everyone edits together: groceries, packing, chores, a to-do. | `storage` |
| [**Focus Room**](programs/focus) | One Pomodoro timer for everyone in the program, alone or together: focus, a short break, and a long break every fourth round. | `audio` `storage` |
| [**Spin the Wheel**](programs/wheel) | Let chance decide who goes first, what to play or who pays. | `audio` `storage` |

## Install a program in your community

1. Open the [install page](https://rawdio.github.io/rawdio-programs/) and press **Copy link** on the program you want.
2. In Rawdio, go to **Server Settings → Programs**, paste the link and press **Fetch**. Rawdio downloads it, computes its SHA-256 and shows what it asks for.
3. Press **Install Program**. Members open it from **Programs** in the channel list.

Every link names one exact version (`bundles/jukebox-3.0.0.rprog`) and never changes once published. Rawdio pins the file's SHA-256 at install, so what your members run is exactly what you reviewed. To update, install the newer version's link.

## What a program can do

Programs are Lua 5.4 running in Rawdio's sandbox: no files, no OS access, no bytecode, capped memory (8 MiB) and CPU per frame. Before a program runs, each member sees a consent card with what it asks for:

| Capability | Lets the program |
|---|---|
| *(always)* | Draw its own UI, and send messages to the others who joined it |
| `media` | Stream audio from HTTPS URLs (mixed under voice, echo-cancelled) |
| `http` | Make HTTPS GET requests |
| `audio` | Play bundled sounds and generated tones |
| `storage` | Keep a small key/value store (64 KiB) for this community |
| `room` | See member names and who is speaking |

A program reaches only the sites listed in its manifest's `domains`. With `allow_user_urls`, it may ask for others, and Rawdio asks the member first, because that site will see their IP address.

## Repository layout

```text
programs/<slug>/      Program source: manifest.json, main.lua, lib/, assets/, README.md (not bundled)
programs/categories.json  The install page's filters (Games, Tabletop, ...) and which programs are in each
site/                 The GitHub Pages site
site/bundles/         Published .rprog bundles, one per version, never rewritten
site/shots/<slug>.webp  The program's screenshot on the install page (optional)
site/programs.json    Catalog the page reads (generated)
docs/api.md           The functions a program can call, its callbacks and limits
tools/build.py        Packs bundles and writes the catalog
```

## Contribute

Anyone can write a program and offer it here. You need the Rawdio desktop app, Python 3 and some Lua.

1. Fork this repository and create a branch.
2. Start from a program close to your idea: [Quick Poll](programs/poll) and [Shared List](programs/list) are good first reads. `lib/shared.lua` keeps a document in step between everyone who joined, and `lib/kit.lua` draws the usual headers, buttons and rows. [**Writing a program**](docs/api.md) has a complete small example and every function you can call.
3. Run it from its folder while you write (see [Develop](#develop)), then follow [Add a program](#add-a-program), or [Publish a change](#publish-a-change) for one that exists.
4. Open a pull request against `main`. Say what the program does, add a screenshot, and explain each capability and domain it asks for. A check runs `tools/build.py --check` on it.

Once it is merged, your program is on the install page, and any community can add it.

What we look for:

- It works with several people in it, and when someone joins late or leaves.
- It asks only for the capabilities and domains it needs.
- It is readable source: no minified or obfuscated Lua.
- Code, pictures and sounds are yours to share under the [MIT license](LICENSE), with no other company's names, characters or logos.
- Its `id` in the manifest is your own (for example `io.github.yourname.example`), and `author` is your name or handle.

Found a bug or have an idea, but no code? [Open an issue](https://github.com/Rawdio/rawdio-programs/issues).

## Develop

Run a program straight from its folder; saving `main.lua` reloads it within half a second:

```bash
rawdio_app --dev-program programs/jukebox
```

**Dev** in the program's title bar shows Lua memory, frame time and `print()` output.

### Publish a change

1. Edit the program and bump `"version"` in its `manifest.json`.
2. Build the new bundle and catalog:

   ```bash
   python3 tools/build.py
   ```

3. Commit the program, the new `site/bundles/<slug>-<version>.rprog` and `site/programs.json`, and push to `main`. The Pages workflow checks that every bundle matches its source and deploys the site.

CI fails if a program's files change while its version stays the same, so a published bundle is never replaced.

### Add a program

Make `programs/<slug>/` with a `manifest.json`:

```json
{
  "schema": 1,
  "id": "app.rawdio.example",
  "name": "Example",
  "version": "1.0.0",
  "author": "You",
  "entry": "main.lua",
  "capabilities": ["audio"],
  "domains": [],
  "allow_user_urls": false,
  "max_peers": 16
}
```

and a `README.md` whose first paragraph becomes the description on the install page. Add its slug to at least one category in `programs/categories.json` (`build.py` refuses a program in none), and, if you like, a screenshot as `site/shots/<slug>.webp` (960 px wide, the program's page without the window's title bar). Bundles are limited to 512 KiB zipped, 2 MiB unzipped and 64 files; `build.py` checks this.

## License

[MIT](LICENSE). Copyright (c) 2026 Rawdio.
