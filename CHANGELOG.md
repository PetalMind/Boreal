# Changelog

## 1.0.29 — 2026-12-24

- Rebuild the Mods tab in the style of the game page. It fits narrow windows, and key figures, filters with counts and details of the selected mod replace the fixed three-column layout.
- Turn several mods on or off at once, and change mods from the row menu.
- List every problem with the deployed files, name the files changed outside Boreal, and block Skyrim deployment until its plugin problems are solved.
- Say correctly when files reach the game: a new order, updates, and Skyrim and GTA SA:DE imports are deployed right away.
- Show only the file formats the selected game accepts, and work out conflicts once per profile change instead of once per row.
- Translate the Mods tab, mod installation, the GTA IV patch and The Witcher 3 startup fix into Polish.

## 1.0.28 — 2026-12-24

- Rebuild the game page as one column with a strip of key figures, and remove the side rail that repeated the same information on every tab. Keep tabs in one row with a More menu, and merge Files and Audio into Installation.
- Show screenshots and trailers as a mosaic, and open them in a full-window viewer with a filmstrip, keyboard control, save, copy and retry.
- Order Compatibility by verdict, what to do before playing, and launch plan. Keep technical details collapsed.
- Group activity over 90 days or more by week, and refresh it every second only while the game runs.
- State that removing downloads affects all games, ask before clearing any storage, and block it while a game operation is active.
- Offer Resume for a paused installation, and show the current number of Steam players.
- Use the same layout for apps added by hand, and add missing Polish translations on the game page and in Cloud Saves.

## 1.0.27 — 2026-12-23

- Make every sidebar row a single library scope (All Games, Installed, Favorites, each store, Hidden) with its own count, and remember the last one. Move Settings to its own window.
- Replace the two permanent filter rows with one row that shows how many games each filter would leave. Offer sorting, reverse order, grouping, grid or list and three cover sizes from the toolbar in every scope, and add sorting by size.
- Rebuild the library list as a native table with selection, sortable columns, favorites and row menus.
- Add Hidden Games, where a game removed from the library can be restored.
- Explain an empty scope, an empty search and empty filters separately, each with a matching action.
- Show running, starting and installing games by their actual state, and keep text on covers legible in light appearance.
- Add Refresh Library (⌘R) and Find (⌘F), remove the duplicate View menu, and repair the "Manage runtimes…" and console "Controller Settings" buttons.
- Add over 240 missing Polish translations, mainly in the library, downloads, accounts, console mode, installation and game details.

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
