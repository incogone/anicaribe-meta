# AniCaribe metadata index

A free, static index of anime and manga, including manhwa and manhua, built for the AniCaribe app.
A GitHub Action rebuilds it every day, and jsDelivr serves it. Each build is also copied to
[GitLab](https://gitlab.com/Incogone/anicaribe-meta), which builds it itself once a week if GitHub
stops. There is no server.

| | Source | How often it is read |
| --- | --- | --- |
| Anime | [AniList](https://anilist.co) | every day |
| Manga, manhwa, manhua | [AniList](https://anilist.co), [MangaDex](https://mangadex.org) | every day |
| | [MyAnimeList](https://myanimelist.net) (through [Jikan](https://jikan.moe)), [MangaUpdates](https://www.mangaupdates.com) | weekly |
| | The title lists of the manga servers the app reads from: Weeb Central, MangaPill, MangaFox, MangaRead, ManhuaPlus, WebtoonClub, BaeToon, MangaBall, Mangago, Mangakakalot, Manganato, Toonily | weekly |

Records of the same work are merged into one entry. Three things link them:

- the ids each site gives for the others (AniList ↔ MyAnimeList, MangaDex → AniList, MyAnimeList and MangaUpdates)
- for MangaUpdates, the title and year
- for the servers, the title

A work that only one catalogue knows still gets an entry of its own. That includes titles that are
only on the servers.

## Where to read it

Start from `latest.json` on `main`. It names the commit that holds the current data:

```
https://cdn.jsdelivr.net/gh/incogone/anicaribe-meta@main/latest.json
```

```json
{
  "built": "2026-11-16T05:01:09Z",
  "commit": "<sha>",
  "base": "https://cdn.jsdelivr.net/gh/incogone/anicaribe-meta@<sha>/",
  "fallback": "https://raw.githubusercontent.com/incogone/anicaribe-meta/<sha>/",
  "counts": { "anime": 0, "manga": 0, "manhwa": 0, "manhua": 0, "mangaTotal": 0, "onAServer": 0 }
}
```

The GitLab copy is served by GitLab Pages, each build in a folder named after its commit, with
its own `latest.json`:

```
https://incogone.gitlab.io/anicaribe-meta/latest.json
```

Pages is used rather than GitLab's raw file addresses because those allow only 60
unauthenticated requests an hour from one IP address; Pages allows 1,000 every 50 seconds.

The app reads both and uses the newer build. When both name the same commit, either host can
serve its files.

Every other file is read from `base`. A commit's files never change, so they can be cached for as
long as you like. jsDelivr can take up to 12 hours to notice a new `latest.json`. Until it does,
the previous commit keeps working.

## Ids

| Id | Meaning | Full entry in |
| --- | --- | --- |
| `21` (a number) | AniList id | `anime/{id/1000}.json.gz` or `manga/{id/1000}.json.gz` |
| `md:<uuid>` | only on MangaDex | `extra/{bucket}.json.gz` |
| `mal:<id>` | only on MyAnimeList | `extra/{bucket}.json.gz` |
| `mu:<id>` | only on MangaUpdates | `extra/{bucket}.json.gz` |
| `x:<hash>` | only on the manga servers | `extra/{bucket}.json.gz` |

`{bucket}` is the first two hex characters of the SHA-1 of the id. For example, `mu:dkd0yz5` is in
`extra/` + `sha1("mu:dkd0yz5")[:2]` + `.json.gz`.

## Files (all gzipped JSON)

| File | Contents |
| --- | --- |
| `manifest.json` | Build time, counts, how many entries each source gave, bucket lists, cover address patterns (plain JSON) |
| `search/anime.json.gz` | One row per anime: `[id, format, year, popularity, adult, cover, [titles…]]`, most popular first |
| `search/manga/{n}.json.gz` | One row per manga work: `[id, kind, year, popularity, adult, cover, [titles…], [servers…]]`, in parts of 50,000 rows (jsDelivr serves files up to 20 MB). `manifest.json` lists the parts under `search.manga`. AniList entries come first, then the others. `servers` lists the app's server ids that carry the work |
| `anime/{n}.json.gz` | Full anime entries keyed by AniList id |
| `manga/{n}.json.gz` | Full manga entries keyed by AniList id, plus `mangadex`, `mangaupdates`, `altNames`, and `servers` (server id → that server's id for the title) |
| `extra/{bucket}.json.gz` | Entries for works AniList does not have |
| `maps/mal.json.gz` | MyAnimeList id → entry id, for anime and manga |
| `maps/mangadex.json.gz` | Entry id → MangaDex id |
| `maps/mangaupdates.json.gz` | Entry id → MangaUpdates id |
| `airing.json.gz` | Airing anime: `[id, nextEpisode, airingAt]`, soonest first |

Covers are stored short. `manifest.json` gives the address pattern for each kind:

- a plain file name is an AniList cover
- `md:…` is a MangaDex cover
- `mal:…` is a MyAnimeList cover
- `mu:…` is a MangaUpdates cover

## How it updates

`.github/workflows/build.yml` runs every day at 04:23 UTC. It can also be started from the
Actions tab. Tick "refresh" to read the weekly catalogues again straight away.

1. `scripts/build.py` reads all of AniList (400 ids per request, at its rate limit) and all of
   MangaDex. AniList counts every page of a request against its limit of 30 a minute, so reading
   all of it takes almost 3 hours. A copy of it is kept on the `cache` branch for GitLab.
2. The weekly catalogues are kept on the `cache` branch and read again once their copy is a week
   old. A catalogue that fails, or comes back with less than half of what it had, keeps its last
   copy.
3. The result is pushed as the only commit on the `data` branch, tagged `data-YYYYMMDD-HHMM`. Only
   the last 14 tags are kept.
4. `latest.json` on `main` is updated to point at it.
5. The same commit, its tag, the `cache` branch and a `latest.json` that points at GitLab are
   pushed to the GitLab copy (`scripts/copy_to_gitlab.sh`). This needs the `GITLAB_TOKEN`
   repository secret: a GitLab personal access token with the `write_repository` scope. Without
   it the copy is skipped.

### On GitLab

A pipeline schedule runs `.gitlab-ci.yml` once a day (`scripts/gitlab_build.sh`). While GitHub's
copy can be read, it stops within seconds and leaves Pages as it is. If GitHub's copy cannot be
read, it puts the newest build in the repository on Pages. Once the copy there is a week old,
it runs the build on GitLab, publishes it to the repository the same way, and puts it on
Pages. A build there takes 45 to 65 minutes, so a month of weekly builds stays within the 400 CI
minutes of GitLab's free plan. If the minutes run out, the builds pause
until the 1st; nothing is charged. It needs the same token as a masked, protected CI/CD variable
named `GITLAB_TOKEN`. "Run pipeline" with `FORCE_BUILD` set to `true` builds straight away, and `FORCE_DEPLOY` set
to `true` only puts the newest build on Pages, straight away.

A GitLab job may run for 3 hours, which is not enough to read all of AniList, so a build there
differs from GitHub's:

- AniList is updated from its copy on the `cache` branch for 35 minutes (`--anilist-minutes`),
  while MangaDex is read anyway: first the ids added since, then the titles releasing or about to
  be, most popular first, then the next stretch of ids from where the last build stopped. Every
  title is read again every six weeks or so, and titles AniList removed are dropped then. Only the
  titles that changed cannot be asked for: AniList marks thousands of titles as updated every hour.
  If AniList stops answering, the titles not read keep their copy.
- The slower catalogues are read again once a month, not weekly, and a read stops after an hour
  (`--slow-minutes`). One that fails or stops short keeps its copy for another month.

The first copy of AniList has to come from a full read, on GitHub or on a PC.

The code lives on GitHub. Each copy replaces the code on GitLab's `main` with GitHub's, so change
it on GitHub.

A build is not published if any of these happens. The previous data stays in place.

- AniList or MangaDex fails. (On GitLab, AniList's copy is used for what could not be read.)
- The build loses more than 10% of its anime or AniList manga.
- The data comes close to jsDelivr's 150 MB limit, or one file is over its 20 MB limit.

GitHub pauses scheduled workflows in repositories that have had no activity for 60 days. If the
daily runs stop, re-enable them from the Actions tab.

## Sources and terms

This index is a cache of other sites' data and is not affiliated with any of them. Their terms
apply to the data. The code in this repository is MIT-0 licensed.
