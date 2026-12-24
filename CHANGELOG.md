# Changelog

## Unreleased

- Make every sidebar row a single library scope (All Games, Installed, Favorites, each store, Hidden) with its own count, and remember the last one. Move Settings to its own window.
- Show in the library filter bar how many games each filter would leave. Offer sorting, reverse order, grouping, grid or list and cover sizes from the toolbar in every scope, and add sorting by size.
- Rebuild the library list as a native table with selection, sortable columns, favorites and row menus.
- Add Hidden Games, where a game removed from the library can be restored, and explain an empty scope, an empty search and empty filters separately.
- Add Refresh Library (⌘R) and Find (⌘F), remove the duplicate View menu, and repair the "Manage runtimes…" and console "Controller Settings" buttons.
- Rebuild the sections of the game page as one column with a strip of key figures, and remove the side rail that repeated the same information on every tab. Keep tabs in one row with a More menu, and merge Files and Audio into Installation.
- Show screenshots and trailers as a mosaic, and open them in a full-window viewer with a filmstrip, keyboard control, save, copy and retry.
- Order Compatibility by verdict, what to do before playing, and launch plan. Group activity over 90 days or more by week, and refresh it every second only while the game runs.
- State that removing downloads affects all games, ask before clearing any storage, and offer Resume for a paused installation.
- Use the same layout for apps added by hand, and add missing Polish translations in the library, downloads, accounts, console mode, installation and game details.
- Rebuild the Mods tab in the style of the game page. It fits narrow windows, and key figures, filters with counts and details of the selected mod replace the fixed three-column layout. Several selected mods can be switched together, and the row menu holds the actions for one mod.
- List every problem with deployed mod files by name, block Skyrim deployment in the Mods tab until its plugin problems are solved, and work out conflicts once per profile change instead of once per row.
- Say correctly when mod files reach the game: a new order, updates, and Skyrim and GTA SA:DE imports are deployed right away. Offer only the file formats the selected game accepts.
- Translate the Mods tab, mod installation, the GTA IV patch and The Witcher 3 startup fix into Polish.
- Translate the errors, warnings and requirements of mods into Polish, also for mods that are already installed, and word them more plainly.
- Translate the remaining errors into Polish: starting games, stores and accounts, cloud saves, snapshots, runtimes, graphics components and upscaling, with the dialogs and launch diagnoses that show them.
- Fix the tabs of a game page, such as Compatibility, Activity and Files, not reacting to clicks. The hidden part of the header artwork covered them; the same is fixed for covers, the gallery and Discovery.
- Fix the game page being almost unusable while a GOG game was checked. Every update of the page searched the whole game executable on the main thread; the page now uses results prepared in the background, and the check only redraws the parts that show it.
- Check GOG games faster: requests of one page share a session instead of starting the sign-in helper for each of them.
- Show on the game page why the last launch failed, and offer the one repair that fits: turn on AVX, install the missing component, change the renderer or rebuild the environment. The game starts again afterwards.
- Fix the price history, which never loaded, and its "All" range, which only asked for three months. The chart now shows the lowest price across all shops as one line.
- Fix offers with a date-only end being able to discard every price. Show discount codes, the end of an offer and the lowest price ever.
- Say why a price is missing (no key, rejected key, request limit, no connection, unknown game) and offer to try again.
- Load the prices of all saved games with one request, sort them by deal, and choose the price region from a list that follows the Mac by default.
- Add a ratings section to the game page with Steam, Metacritic and other critics, show the number of reviews, sort the library by rating, and show Steam ratings for the same game from Epic and GOG.
- Fix ProtonDB scores being shown as "0/5", and failed ProtonDB lookups being remembered until restart.
- Recognise a newer Nexus Mods archive as an update instead of installing a second copy, and read the mod's version and page from the file name.
- Import several mod archives at once or drop them on the list, switch all listed mods on or off, open a mod's Nexus page, and warn on the game page when mod changes are not deployed yet.
- Download one fixed, verified version of winetricks instead of whatever is current.
- Start games faster: an environment whose settings have not changed no longer runs any Wine command before the game, and a changed one is updated with one registry import instead of about twenty separate commands.
- Recognise a crash, a missing Windows function and an unavailable processor instruction as the reason a game stopped. The diagnosis reads the end of long logs and only accepts lines that describe the failure, so it no longer blames anti-cheat, a missing component or a damaged environment by accident.
- No longer list .NET Framework or XNA as required because of the libraries inside a Unity, FNA or MonoGame game.
- Add an AVX switch and a frame rate limit for each game. The limit works with DXMT, DXVK and VKD3D.
- Keep the display awake while a game runs, also when it is played with a controller.
- Fix the stutter between the library and a game page. Only the opened cover moves now, the other covers are no longer rebuilt and loaded again, the rest of the page is built after the cover has landed, and its data loads after that.
- Look up installed Steam games, external disks and mod support once for a whole page instead of reading the disk for every value, and decode gallery thumbnails at the size they are shown.
- Rework the animations: covers tilt towards the pointer and arrive one after another, tabs share one sliding mark, artwork fades in instead of popping, and progress, percentages and running games move only while something happens. Everything stands still with Reduce Motion.
- Reveal the game page in steps while its cover flies in, and keep the game name and main action in a slim bar once the header is gone.
- Resize library covers with a pinch or from the View menu (⌘+ and ⌘−), and animate covers when the filter, sort order or number of columns changes.
- Tint console mode with the artwork of the focused game, and slide gallery pictures in the direction of travel.
- Decode covers at the size they are shown, and keep a loaded cover when it scrolls back into view.
- Redesign the library: artwork covers with the title and status underneath, adjustable cover size, and a Continue playing section.
- Redesign the header of the game page around one prominent action.
- Give Discovery, Downloads, Accounts, app details, installation sheets and settings the same spacing, neutral surfaces and status colours in light and dark appearance.
- Never read a rebuilt or missing save folder as deleted saves during Cloud Save sync. Losing most files on one side now asks before anything is deleted, and being offline no longer blocks a launch.
- Back up save data before rebuilding or removing an environment, stop when the backup fails, and carry saves into the rebuilt environment. Backups can be restored after a rebuild or a reinstallation.
- Keep an environment that still contains an installed game, including during automatic cleanup.
- Read the library record by record, keep a copy of a damaged file, fall back to the last good library and never overwrite data of a newer version.
- Save library changes in order and while quitting. Library refreshes no longer replace changes made while they run, and owned GOG games stay listed while the GOG catalog is unavailable.
- Fix a force quit being reported as a failed launch, sessions being closed twice, and launches updating the wrong game when the library changes in the meantime.
- Fix deadlocks of external tools with long output, follow Steam game processes reliably, and repair DLSS and OptiScaler installation and rollback.
- Store the IsThereAnyDeal API key in the keychain instead of the preferences file.
- Show progress and check the free space when Boreal data moves to another disk.
- Build and test every push with Xcode 27, check concurrency more strictly, and split the 10,900-line store into files by topic.

## 1.0.26 — 2026-11-03

- Load bundled Wine libraries during Sikarugir prefix creation and game launch.

## 1.0.25 — 2026-11-03

- Restore Counter-Strike 1.6 audio by moving the patched GoldSrc installation to the compatible Sikarugir runtime when available.

## 1.0.24 — 2026-11-01

- Adapt game details to light and dark appearance with semantic content surfaces, separators and native secondary controls while retaining the dark artwork header.
- Keep all detail tabs visible in narrow windows, enlarge header targets, and allow longer metadata and activity captions to wrap.

## 1.0.23 — 2026-10-31

- Prevent Skyrim mod archive inspection and extraction from hanging when archive-tool output fills the pipe.
- Keep the deployment button label stable while the existing operation banner reports archive inspection or other mod operations.

## 1.0.22 — 2026-10-30

- Preserve shared Skyrim and GTA SA DE packages when removing mods from a profile. Stop loading or deploying mods when an existing deployment record is damaged or incompatible.
- Require an exact payload match for renamed mod updates, preserve distinct missing-master warnings, and serialize profile edits with background library loading.
- Reload saved profiles after failed installation/deployment and activate a switched profile only after it loads successfully. Separate the mod service contract, update identity rules and shared persistence safeguards.

## 1.0.21 — 2026-10-30

- Keep sidebar navigation available from game details. Switching sections, library sources or filters dismisses game details and clears the previous navigation path immediately, including during artwork transitions.

## 1.0.20 — 2026-10-30

- Unify interaction, navigation, scrolling and progress timing; respect Reduce Motion for button and card geometry.
- Apply favorite changes immediately and finish artwork navigation before revealing game details.
- Cache filtered desktop and console library results, skip unused search normalization and avoid repeated controller scene traversal for unchanged input.

## 1.0.19 — 2026-10-30

- Adapt settings and controller layouts to narrower windows, use semantic content surfaces in light and dark appearance, and improve keyboard access to featured games.
- Separate library projection, discovery artwork loading, controller scene construction, settings categories, game installation and media presentation from their root views.
- Respect Reduce Motion in controller previews and increase small detail and overlay labels to at least 11 points.

## 1.0.18 — 2026-10-26

- Fixed Play for Drakensang Online (Steam 2067850): authenticate through the existing Steam client and the official Drakensang portal, then start the game with the verified GPTK 3.0-2 host instead of the failing Qt launcher.
- Bundle the game-specific DirectX 9 cursor correction and keep the game's Wine environment in permanent Boreal storage. Preserve unrelated game DLLs and the selected macOS audio output.
- Keep temporary Steam tickets and portal cookies in memory. A separate native controller retains the ticket for the full game session, including after closing Boreal.
