---
paths:
  - "Koda/Podcasts/**"
  - "KodaCore/Sources/KodaCore/Models/Podcast.swift"
  - "KodaCore/Sources/KodaCore/Parsing/PodcastPages.swift"
  - "KodaCore/Sources/KodaCore/Library/PodcastLibrary.swift"
  - "KodaCore/Tests/**/*Podcast*"
---

# Podcasts: shows, episodes, resuming, following

How this area works today. When a change here adds a feature, file, setting, persisted key or
non-obvious decision, update its line in this file (short, where it lives and how it works, no history).

- **An episode is a `Song` with `episode` set** (`EpisodeInfo`: the show's `MPSP…` id, the date as YouTube writes it), its show in `artistLine`, so the queue, player, downloads and rows carry it. `Song.isEpisode` is what everything else asks. `Rows` sets it only when a row links a show: YouTube's own mark (`MUSIC_VIDEO_TYPE_PODCAST_EPISODE`, an `MPED…` title) is also on songs that labels upload into "podcasts" (Trending, New music videos), and those stay songs. A song from `/next` with no such link plays as one too, so an episode opened from a pasted link does.
- **A show** (`PodcastSummary`, `YouTubeMusic.podcast`) is two pages of one playlist read together, either enough: `MPSP<id>` (cards: notes, rough lengths, newest first) and `VL<id>` (rows: exact lengths and dates, 100 a page). `Pages.podcast` lists the rows when they run in the cards' order, else the cards (a playlist kept oldest first would open the show on its oldest). `podcastShelves()` is `FEmusic_non_music_audio`, or Explore's Popular episodes when that gives nothing.
- **`PodcastLibrary`** (`Library.podcasts`, `<profile>/podcasts.json`, opened, flushed, backed up and cleared by `Library`): followed shows and `EpisodeProgress` by video id (500 kept, finished ones dropped first). Written at most every 20 s while an episode plays. Under 10 s in isn't begun; within 30 s to 2 min of the end is played. `savesListeningHistory` off records nothing; Clear History clears progress, not shows.
- **Player:** `loadCurrent()` with no position asks `resumePoint`; explicit positions (a handoff, a reload) stand. `onEpisodeProgress` comes from `sampleTime`, `onEpisodeFinished` from `itemEnded`. No crossfade or AutoMix into or out of an episode (`blends(into:)`): the next one still waits on the standby player and starts when this one ends; an episode with a place to resume loads then instead. AutoMix's player doesn't wait for the network, so an episode never loads on one (`loadCurrent` takes a fresh player). No radio or autoplay after one, no stream caching (downloads only). The Lock Screen gets skip 15 / 30 (`updateRemoteCommandState`), next/previous from headphones skip too, and `previous()` goes back 15 rather than to the top, so a stray press doesn't lose the place.
- **Kept out of music:** history, stats and Recap (`Player.report` tells nobody of an episode's play), Last.fm, likes (`Library.setLiked`), lyrics, animated covers, Downloads and Ready Offline (`Downloads.tracks`/`.episodes`, `AudioStore.completeSongs`). A signed-in account's YouTube history still gets them.
- **Screens (`Koda/Podcasts/`):** `PodcastsView` (`Route.podcasts`, Library's Podcasts row, the Podcasts tile in Search, `MacSection.podcasts`): Continue Listening, Your Podcasts, Downloaded Episodes, YouTube's shelves. `PodcastView` (`Route.podcast`), `EpisodeRow`, `EpisodeCard`, `EpisodeMenuItems` (in place of the song menu everywhere). Search has Podcasts and Episodes filters. Now Playing swaps previous/next for the skips and drops the heart and lyrics; its byline opens the show.
- **Account:** following is `LibraryChange.podcast` → `setSaved` on the show's playlist id; `libraryPodcasts` (`FEmusic_library_non_music_audio_list`, as Koda for Android reads it) comes in with the library sync, on its own so a failure holds up nothing. Koda Cloud doesn't carry shows or places yet, and its messages call an episode a song: Play Here looks it up again (`CloudLive.takeOver`), but a room's guests hear it as a song.
- **Speed and pitch** are the player's one setting (`playback.md`), so they reach episodes too and stay for songs. A different speed for podcasts isn't kept. Episodes stretch with `.timeDomain`, which suits voices (`Player.timePitch(for:)`).
