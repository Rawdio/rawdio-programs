<p align="center">
  <img src="site/logo.png" width="88" alt="Rawdio">
</p>

<h1 align="center">Rawdio Programs</h1>

<p align="center">
  Shared music, games and tools that run inside your <a href="https://rawdio.app">Rawdio</a> community.<br>
  <b><a href="https://rawdio.github.io/rawdio-programs/">Browse and install them →</a></b>
</p>

---

| Program | What it is | Asks for |
|---|---|---|
| [**Community Jukebox**](programs/jukebox) | Listening groups in sync: your Subsonic library (Navidrome, Airsonic, Gonic, ...), any HTTPS stream or Radio Garden. Shared queue, shared libraries, several groups at once. | `media` `http` `storage` `room` |
| [**Rawdio Pong**](programs/pong) | Two-player paddle tennis; everyone else watches live. Keyboard, mouse or touch. | `audio` |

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
site/                 The GitHub Pages site
site/bundles/         Published .rprog bundles, one per version, never rewritten
site/programs.json    Catalog the page reads (generated)
tools/build.py        Packs bundles and writes the catalog
```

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

and a `README.md` whose first paragraph becomes the description on the install page. Bundles are limited to 512 KiB zipped, 2 MiB unzipped and 64 files; `build.py` checks this.

## License

[MIT](LICENSE). Copyright (c) 2026 Rawdio.
