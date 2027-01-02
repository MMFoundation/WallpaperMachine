# Control panel

The app window is a native SwiftUI interface in
[`App/Views/ControlPanel/`](../../App/Views/ControlPanel), hosted in an AppKit window.
Menus, the status item, file pickers, confirmation sheets and the sign-in and preview
windows are AppKit; Sparkle manages software update windows. Renderer content is never drawn into the panel. How it
runs (controller, typed actions, observation, window hosting) is in
[architecture](../architecture.md).

Documented separately: the [first-run guide and support prompt](first-run.md),
[live preview, properties, presets, image placement, the compatibility check and
the black-bar check](wallpaper-properties.md), [local backup and restore](backup-restore.md), and
[app updates and the update window](updates.md).

## Language

The app ships in English, Simplified Chinese (简体中文), Traditional Chinese
(繁體中文), Japanese (日本語), Korean (한국어) and Brazilian Portuguese
(Português), including navigation, filters, wallpaper options,
download and sign-in guidance, settings, accessibility labels, menus and dialogs.
**Settings → General → Language** offers **System (Auto)** (default, follows the
macOS language list) and every shipped language under its own name.

- Choosing a language switches the panel immediately, without relaunching, and is
  remembered. The **Import → Choose wallpapers** picker follows immediately too,
  including a language chosen in the [welcome guide](first-run.md#first-run). Native menus,
  alerts and other dialogs use the new language after fully quitting and reopening the app,
  because macOS fixes a process's localization at launch. Returning to **System
  (Auto)** hands the choice back to macOS.
- Missing keys fall back to English. Wallpaper titles, descriptions, creator
  names, custom property labels and upstream diagnostic details remain as
  supplied; the panel translates its own labels and recognized Wallpaper Engine
  UI tokens, not authored prose. The one exception is a property or choice
  label that the wallpaper's own translation table covers: it follows the
  language, also in an inspector that is already open (see
  [Properties](wallpaper-properties.md#properties)). Steam filter
  values and identifiers do not change when labels are translated.
- A Steam Workshop search typed in Chinese, Japanese or Korean (or Portuguese while
  the app is in Portuguese) can be sent to Steam in English, translated on this Mac;
  the search field keeps what was typed
  ([Searching in another language](workshop-downloads.md#searching-in-another-language)).

How the language is resolved, how the layers fit together and how to add a
language: [Localization](../localization.md).

## Layout

Use **Library**, **Playlists**, **Steam Workshop**, **pixiv** and **Settings** in the
sidebar. The title bar identifies the current page, collection or Settings section. The
[window material](appearance.md#window-material) continues across the whole window.
[Now Playing](#now-playing) stays below the workspace on every page.

| Region | Contents |
| --- | --- |
| Navigation | At 1,060 points and wider, the sidebar uses 184 points or collapses to a 56-point strip of symbols to make room for the open panels. Narrower windows use symbol buttons in the title bar. Each symbol has a tooltip and a VoiceOver label. The current destination is marked as selected. |
| Toolbar | The app mark, name and version sit beside the traffic lights. Compact windows keep the mark with a tooltip. Activities appear on the right during import, SteamCMD setup or pixiv saves. The target display picker, [Workshop updates](workshop-downloads.md#updates), Downloads and **Wallpaper details** appear when relevant. The Downloads button shows progress and flags jobs needing attention. |
| Search | Press Command-F in Library, Steam Workshop or pixiv. In Settings the search field heads the section list. Inside a Workshop collection the search field is hidden. |
| Library | Choose All wallpapers, Favorites or a collection. [Gallery, Preview and Displays](library-views.md) share one ordered set of results. **Make playlist** saves those results. Play starts the full named source on the target display. **Filter**, sort, **Select**, **Refresh** and **Import** remain available. Compact controls keep their names in tooltips and VoiceOver. |
| Refresh | **File → Refresh Library** (Command-R) reports changes in the footer. If the first scan fails, **Try again** retries the read. A later failed scan leaves the last successful results visible and reports the problem in a banner. |
| Online sources | Steam Workshop offers lists, collections, account sources, filters, sorting and paging. The standard page holds up to 30 tiles. Review missing downloads before queueing them. [pixiv](pixiv.md#browsing) shows works and the saved pages within each work. |
| Filters | The [Filters sidebar](#filtering) opens from the Filter button beside the browser on Library, Steam Workshop and pixiv. |
| Inspector | **Wallpaper details** toggles the trailing column. It opens by default at 1,060 points and above. Drag its leading edge to choose 260–420 points, initially 300. If space is tight, the inspector yields room to keep at least 420 points for the browser, then returns to its requested width. The header, facts, actions, personal metadata and [properties](wallpaper-properties.md) follow the inspected wallpaper. Preview already shows its artwork, so the inspector omits the second large image. |

Full screen and Split View need nothing of the panel's own: the toolbar and the traffic
lights are the system's, and the layout is the same in a full-screen
Space or either Split View tile.

The visual direction combines Wallpaper Engine's image-first gallery, filtering
and right-hand property workflow with macOS window chrome and controls; it does
not reproduce Windows window decorations. Filled accent color is reserved for
primary actions, selection and status, so Filter does not compete with Apply or
Download. Symbols are SF Symbols. Light/dark mode, surface tone and custom accent
preferences continue to apply ([appearance](appearance.md)).

Gallery uses landscape artwork at 12∶7 with a title and a line for type and available
resolution. Gallery and filmstrip thumbnails fill the frame without stretching the artwork.
Preview fits the whole image above the filmstrip and plays the selected animation in place of
the inspector. The filmstrip stays still. Reduce Motion, single frames and over-budget animations
keep the still image. Hiding the window releases the animation. The online grids retain
their own cover proportions. A long title appears in full in the caption's tooltip.
A focus ring follows the keyboard. An accent ring with a small gap marks the
selected wallpaper, even on artwork in the accent colour. **View → Zoom In**
(⌘+), **Zoom Out** (⌘−) and **Actual Size** (⌘0) adjust all three browsers.
The online grids use preferred widths of 112, 140, 176 and 220 points, with
14-point gaps. Gallery uses one and a half times those widths for landscape
cards. At standard zoom it keeps at least three columns. The two larger zoom
steps allow two columns in a narrow window. The step is saved as `WallpaperMachine.tileZoom`
(nothing at the standard size), travels with a [backup](backup-restore.md), and Reset all
settings returns it to Actual Size. **Help → WallpaperMachine Guides** opens the website's
guides, in Chinese for either Chinese and in English otherwise. The grids are lazy:
only the rows near the screen are built. Installed uses an `NSCollectionView` with a
bounded pool of reusable SwiftUI tile hosts. Its native clip view owns scrolling;
scrolling does not invalidate the collection layout or rebuild the panel's SwiftUI grid.
Each host receives only the panel appearance values its tile uses, and unchanged values
do not invalidate its view graph. Pointer, visibility and size tracking belong to the
native collection, so its tiles do not also run SwiftUI scroll-observation modifiers.
The collection and press-and-sweep use the same cell geometry, including after zooming
or resizing, and visible preview IDs are reported together as rows cross the viewport.
While a trackpad or wheel scroll (and its glide)
is under way, tiles ignore the pointer: no hover controls, no hover preview; they
come back under the pointer when the scroll stops, so content moving under a still pointer
does not cost frames. The **Assigned** mark identifies the current target's wallpaper,
even while it is paused. **Other display** marks a wallpaper assigned elsewhere.
The accent ring identifies the item being inspected. Checkmarks identify batch items.
Displays and Now Playing report each screen's actual playback state.

Discover tiles show cached still thumbnails first and then, for tiles on screen,
Steam's animated preview once it loads; the animation lifecycle, and why the
panel never reads animation pixels back, are in
[Workshop downloads](workshop-downloads.md#tile-thumbnails). An installed copy of
the same wallpaper shows its library cover on Discover.

A still that cannot be loaded (its file is gone or unreadable, a download did not arrive)
draws a small picture mark in its place, on every page and list that shows one
(`PanelImage`), so it is told apart from a still that is on its way. A load that was only
cancelled, by scrolling on or changing source, is not marked.

Installed tiles start from stills as well. Each wallpaper's own preview file
becomes a 512 px JPEG cover, made once by a `WorkshopThumbnailCache` of its own
(`Cache/LibraryThumbnails`, 128 MiB, four at a time, no animation kept) through `LibraryPreviewFetcher`, which
reads only an image inside the library up to 32 MiB and follows no symlink out of it,
and `PanelImagePipeline` decodes it at the size the tile draws. A cover is keyed by
the file's path, modification time and size, and the tile asks for it with a stamp of
the same two facts (`LibraryPreviewFetcher.coverStamp`), so a preview that an update
or reinstall replaced is covered again, while a rescan that replaced none (every
download, import and delete rescans) leaves each tile's image alone.
`LibraryCoverStamps` reads the stamps off the main thread after each rescan and
announces only a new or changed one; until a tile's is read the tile shows no image,
never the full-size preview. If a cover cannot be made the tile shows a downsampled
copy of the preview file, and tries the cover again when the preview changes.
Building the rows touches no file: a tile is offered an animation by its preview's
extension alone (`gif`, `webp`, `apng`).

By default every Installed tile on screen plays its animated preview, as the Steam
Workshop's grid does, with no pointer needed. `InstalledBrowserModel` reports each
tile's visibility to the same `LivePreviewScheduler` that Discover uses: at most six
animations load at once, in grid order, and a tile that scrolls away, a hidden window
(not merely one that lost focus), filtering the tile away or leaving the page releases
its animation. A preview that is a single picture or over the animation budget keeps
its cover and is not asked again by scrolling. Only the tiles on screen and those still
holding an animation are looked at, so a scroll through a large library never walks
all of it. Animation bytes are observed by wallpaper ID: loading or releasing one
preview during scrolling invalidates only that tile, rather than every visible tile.
Animated preview metadata and display-ready pixels are prepared off the main thread;
indexed frames are expanded and color-converted before Core Animation commits them.
The player retains the current frame and one upcoming frame, with the same resolution,
color and transparency, and discards preparation that finishes after its source changes.

**Settings → General → Play Library previews only on hover** (off by default, stored as
`WallpaperMachine.libraryPreviewsOnHover`, kept by a [backup](backup-restore.md) and
cleared by Reset all settings) plays one tile at a time instead: the tile the pointer
has rested on for 160 ms, or the tile keyboard focus is on (a mouse click alone
does not count). Sweeping across the grid, dragging a selection and a preview
that is a single picture start nothing, and moving between one tile's own buttons
keeps it playing. Leaving the tile, hiding the window or making it inactive,
filtering the tile away or changing page releases the animation. Switching the
setting applies to the grid at once.

The inspector's artwork is the preview file itself, so the selected wallpaper still
animates there while the window is on screen; hiding the window releases it, and showing the window reads the file again.

The window never shrinks below a 760×560 content area (capped by the visible
screen on small displays). `ControlPanelWindow.minimumContentSize` owns that
floor and `AppDelegate.windowWillResize` enforces it, because the SwiftUI hosting
controller resets `contentMinSize` once it attaches.

Arrow keys, `Home` and `End` move focus across a grid, and `Return` or `Space` on a
focused tile acts as a click. On Installed, Steam Workshop and pixiv, `Command`-`Return` does
what a double click does: on Installed it applies the wallpaper, on Steam Workshop it applies one
in the library and otherwise downloads it (or opens a collection, or the setup a download waits
for), and on pixiv it applies the page when it is already in the library and otherwise downloads it (the
page the inspector shows for that work, else its first). While the [welcome guide](first-run.md#first-run)
is open `Escape` is its **Skip setup**; otherwise it cancels a collection's name field, then closes an
open popover, then leaves selection mode. `Command-F` puts the keyboard in the page's
search field (on Settings, the one above its sections). **View → Show Filters** (⌃⌘S) and
**Show Wallpaper Details** (⌥⌘I) open and close the Filters sidebar and the inspector as their
buttons do, taking turns in a narrow window. The menu says Hide while the column
is open. Both commands are unavailable on Playlists, Settings and Workshop's
Following list, and while the guide is open. Errors show in a banner at the top of the page
with their original details, which can be selected and copied, and **Dismiss**; VoiceOver
announces them.

A wallpaper that was left out of the session because the app quit unexpectedly twice
while loading it gets its own banner row under the error line, one row per wallpaper:
a sentence naming it, which VoiceOver reads out when the row appears, and **Try again**. It is a warning, not an error, so it has no
Dismiss; it goes away when the wallpaper is retried or applied, and a retry the engine
refuses shows the reason in the error line and keeps the row. The menu-bar menu repeats
the state as a disabled line. See [crash recovery](crash-recovery.md).

While the drive of a library kept on another disk is ejected or unplugged, a warning
row under the error line names the library's folder and says its wallpapers come back
when the drive is connected again; it has no button and goes once they play again
([library location](library-location.md#a-drive-that-is-not-connected)).

## Pages and Settings

Choosing a page updates the sidebar or compact toolbar selection. Compact tabs use
a short transition, disabled with Reduce Motion. Pages change immediately so the old
grid stops handling keyboard events. The sidebar uses an outline for increased contrast
and an opaque background with Reduce Transparency. Use Command-1 through Command-4
for the first four destinations and Command-Comma for Settings.

- **Library** shows the local library on the Installed page. Its chips choose
  **All wallpapers** or **Favorites**, and the Filters sidebar's **Collections** group a
  local collection. Favorites is Installed's own Favorite filter and a collection is its
  collection filter, so Favorites can also be set from the [Filters sidebar](#filtering)'s
  Show only box, and the chips follow. The view chosen survives a visit to another tab.
- **Playlists** edits [saved playlists](playlists.md). A playlist made from Library
  results opens here for naming without starting playback.
- **Steam Workshop** opens the Discover page, which browses the Steam Workshop. See
  [Workshop downloads](workshop-downloads.md).
- **pixiv** browses pixiv's illustration rankings and tag search in the same grid,
  Filters sidebar and inspector, and saves a page of a work as a still wallpaper.
  See [pixiv](pixiv.md).
- **Settings** replaces the page with a sectioned settings view, described
  below.

Settings lists its sections down the page's leading edge, a 220-point column headed by
its search field (**Search settings**), each with a System Settings-style tile: a white SF Symbol on a coloured rounded
square. Settings opens on **Quick Settings** in every window; a section the app asks
for (**Check for Updates…**, an update notice) is shown once, even when the window
opens afterwards. The sections, in order, are Quick Settings, General, Appearance,
Desktop & Lock Screen, Desktop Widgets, Playback & Power, Performance, Displays, Keyboard Shortcuts,
Library & Steam, Storage and About. Each section opens with its name and a
summary that wraps to fit the available width. Related controls share a titled
card. Each row has its title and description on the left and its control on the
right. A long explanation keeps its first sentence under the title. The ⓘ
button opens the rest in a popover.
Desktop Widgets is the one section drawn otherwise: without a search it is a workspace of a large
canvas, the widgets' layers and an inspector with tabs, which do not scroll as one page
([desktop widgets](desktop-widgets.md#what-the-user-sees)).

- **Search** filters rows across every section by their own words in the language
  on show (section titles, group titles, row titles, explanations, keywords, choices
  and button labels) as well as live entries: display names, saved layouts, saved
  playlists, listed display wallpapers, app rules (name and bundle ID) and desktop
  widgets (label, type, city/time zone and pinned display). The page then
  lists every section with a match, one under another, with only the matching rows.
  The section list shows the number of matches. An arrow marks sections without
  matches and a hint explains that opening one clears the search. Disclosures holding a
  match (including **App rules** when an app rule matches) open for the search and fold
  again when it clears. Clicking a matching section in the section list scopes results to
  that section without discarding the search query, showing a bar with **All results**
  and **Clear search**. Choosing a section with no matches clears the search and
  opens it directly. `Escape` clears the field,
  and **No settings match “…”.** shows when nothing matches. Results load near the visible
  part of the list as it scrolls. Editing the query returns to the top without rebuilding
  every matching section or repeating its system-state reads; clearing it returns to the
  selected section with the person's disclosure choices intact.
- **Quick Settings** groups native switches that control the same
  preferences as their full rows. **Launch at login**, **Mute all wallpapers**,
  **Different wallpaper for each desktop**, **Only play on the display I’m using**
  and **Show property edits on the desktop as I make them** share those rows’ names.
  The previous short names still work in search. The desktop switch names the target when
  there are several displays and explains when Space choices are unavailable. The active
  display switch appears with two or more enabled displays or while on. Other switches include
  **Lock screen** and **Screen Saver** (both experimental), **Desktop Picture** and
  **Hide After Applying**. A switch that
  cannot be switched is disabled with its reason (Desktop Picture leaves the reason to
  its row). Below the switches are modules with
  segmented controls: the **Quality** preset (Low, Medium, High; Custom shows when
  the values match none), **On battery** (on a Mac with a battery, or when it is
  not Keep running), **When windows cover the desktop** (Pause, Mute, Reduce volume,
  Keep running; the level for Reduce volume is on its Playback & Power row) and **Appearance**
  (System, Light, Dark). Each module has a chevron to its full section. While a
  condition lowers quality, Quality names it under its segments in place of its hint,
  and On battery does too while the Mac runs on battery, so a choice another rule
  overrides never reads as the one in force ([performance](performance.md)). On
  battery also names a low-battery, Low Power Mode or heat rule that pauses or stops
  wallpapers, and that rule's Playback & Power row says **In effect now**; Focus
  filters, app rules and **When another app is in front** (its **Pause on battery**
  included) keep to their own rows
  ([performance](performance.md#low-battery-low-power-mode-heat-and-focus)).
- **General** starts with the [Language](#language) picker, **Play animated previews in the
  wallpaper carousel** ([wallpaper carousel](wallpaper-carousel.md#pictures)), **Clicking the
  menu bar icon** ([menu bar panel](#menu-bar-panel)) and **Show energy use in the menu bar**
  ([below](#energy-use-in-the-menu-bar)) and **Hide window after applying a wallpaper**
  under Interface, then Translation
  (**Translate Workshop searches into English**, see
  [Workshop](workshop-downloads.md#searching-in-another-language)), then Startup
  (**Launch at login**), Help (the
  [welcome guide](first-run.md), **Show again**) and Reset (**Reset all settings**,
  **Reset…**). Reset asks first; once confirmed, every setting the Settings pages
  offer returns to a fresh install's default: language, appearance, shortcuts, launch
  at login, desktop and lock-screen switches, playback, power and app rules, the
  engine's performance and scene choices, logging, web inspection, Steam update checks
  and download count, and performance data. Content is kept: the library, favorites,
  playlists, collections, presets, displays and their wallpapers, the desktop widgets, the
  storage location and sign-ins, as are macOS's own "Click wallpaper to reveal desktop" and Finder's desktop
  icons. A setting that fails to reset does not stop the others; the first failure goes to
  the banner.
  **Launch at login** is disabled with its reason while the app is outside
  Applications. When the user has switched WallpaperMachine off in System Settings →
  General → Login Items, macOS keeps it off however often the app registers it
  again: the switch stays usable but off, a note says to allow it there, and
  **Open Login Items…** opens that pane. Switching it on again while the note is
  showing changes nothing, because only the user can allow the item there; turning
  the switch off unregisters the item only while it is on. The panel checks the login
  item when Settings becomes visible or regains focus, so changes made in macOS
  appear even when the last wallpaper switch used a cached status. On other pages
  the panel checks on return only while approval is pending. Allowing the item in
  macOS clears the note and the button. The first-run Preferences page carries the
  same note.
- **Appearance** holds the window's look: appearance, accent color, surface tone,
  window style (**Solid** or **Liquid Glass** with a transparency slider), app icon,
  the Halloween and Christmas seasonal looks and **Reset appearance** ([appearance](appearance.md)).
- **Desktop & Lock Screen** holds the Desktop group (**Different wallpaper for each
  desktop** for the display the Library applies wallpapers to, named when there are several,
  with **Choose…** opening that display's card in Displays to pick each desktop's wallpaper;
  see [a different wallpaper for each desktop](spaces.md); the switch for using the
  wallpaper as the macOS desktop picture and the optional five-minute Mission Control
  picture update; see [desktop picture](desktop-picture.md#leaving-macoss-own-wallpaper-alone);
  keeping windows in place when clicking the wallpaper; **Hide desktop icons** and **Hide
  the notch**; see [desktop icons and the notch](desktop-picture.md#desktop-icons-and-the-notch);
  and the off-by-default switch that lets the displays follow a wallpaper's pending property
  edits as they are made;
  see [edits on the desktop](wallpaper-properties.md#showing-edits-on-the-desktop)),
  [Color adjustments for all wallpapers](wallpaper-properties.md#color-adjustments-for-all-wallpapers),
  then the Lock screen and Screen saver groups.
- **Desktop Widgets** adds clocks, dates and the other widgets drawn on the desktop over any
  wallpaper, and arranges and styles them: a list of the widgets, a picture of the display to
  drag one into place, position, look and format. Its controls never wait for the renderer. See
  [desktop widgets](desktop-widgets.md).
- **Playback & Power** holds the Playback group (mute all, occlusion, other-app
  audio (pause, mute or a lower volume), another app in front (always, or only on battery), display sleep, an inactive Mac, playing only on
  the display in use, battery, low battery, Low Power Mode, heat, Focus, app rules) and the **What these
  settings change**
  disclosure. The battery, low-battery, Low Power Mode and heat choices can each
  lower quality instead of pausing, and the page names which one is lowering it. See
  [Performance settings](performance.md).
- **Performance** opens with a live energy readout for the app, then quality
  (presets, frame-rate limit, render scale, 2D scene resolution) directly beneath it. The scene controls
  and the experimental switches stay under **Advanced**. See
  [Performance settings](performance.md). The inspector of an installed wallpaper
  adds its measured energy grade, and on a Mac with a battery its share of a charge
  per hour, once it has one
  ([Per-wallpaper energy rating](performance.md#per-wallpaper-energy-rating)).
- **Displays** holds each display's settings ([Target display](#target-display)).
  Enter numbers without thousands separators and use the region’s decimal separator.
  A mismatched separator leaves the saved value unchanged. Custom rotation takes whole minutes.
  Its sound controls save volume and mute for that wallpaper on that independent
  display; another display showing the same wallpaper keeps its own sound.
- **Keyboard Shortcuts** holds the shortcut rows and the **Shortcuts app and
  links** disclosure (see [automation](automation.md)).
- **About** opens with the app icon, name and version (`MARKETING_VERSION` in
  `project.yml`) and the Git revision. **Check Now** opens Sparkle; **Show Update** brings
  up a version already found. **Check for updates automatically** controls discovery
  only. Sparkle asks before downloading and restarting (see [updates](updates.md)).
  **Release notes** shows the installed build’s bundled history, including earlier versions.
  **Spread the word** has **Share WallpaperMachine…**, **Star on GitHub** and
  **Sponsor on Open Collective** (https://opencollective.com/mmfoundation, also in the
  Help menu; [sponsor prompt](first-run.md#sponsor-prompt)).
  On macOS 26 and later, **More from MMFoundation** shows OhMyShot, the capture app the same
  organization makes, and **Get OhMyShot** opens its website (https://www.ohmyshot.org/, the
  Chinese pages for either Chinese); **Help → OhMyShot Screenshot Tool** opens the same page.
  An older macOS, which OhMyShot does not run on, shows neither, and a search there does not find it.
  The section ends with the licence note and three links: **GNU General Public License
  v3**, **MMFoundation**, the website of the organization that makes the app
  (https://mmfoundation.dev/), and **Join Discord**, its Discord server
  (https://mmfoundation.dev/discord, also in the Help menu;
  [Discord invitation](first-run.md#discord-invitation)).
- **Storage** opens with **Wallpaper library location**: where the installed
  wallpapers and downloads are kept, along with the asynchronously measured wallpaper
  library total size and available space on its volume, **Show in Finder**, **Move…**
  to another folder or an external drive and **Move to This Mac…**
  ([library location](library-location.md)).
  It holds the wallpaper files chosen for properties (with their asynchronously
  measured folder size), **Clear unused
  caches…** with the shader cache, logs and completed downloads,
  [Backup](backup-restore.md), and ends with **Troubleshooting**: Detailed logging, *Allow inspecting web wallpapers*
  (Safari's Web Inspector on the running pages), the diagnostics report
  export and [Send performance data](telemetry.md) with **Show in Finder** (the report
  the next upload would send) and **What is sent**. See
  [Logs and diagnostics reports](diagnostics.md) and
  [inspecting a web wallpaper](diagnostics.md#inspecting-a-web-wallpaper).

Rows wrap within their available width, and in a narrow column a control too wide
for the row goes under its label. Live backend, quality, power and installation
readouts sit apart from the saved preference controls, and unknown, preparing and
fallback results stay distinct. A control shows the value just chosen until its
change has run, then what the stores report; a refused change puts the old value back
and reports the reason in the banner. While a wallpaper command runs, the controls
that would change the renderer wait, except the one whose change is running.
Explicit lock-screen unavailability disables its switch; language and appearance stay
usable before the renderer's settings arrive. A new snapshot keeps drafts,
disclosures and the scroll position. Settings text is non-selectable throughout
(version readouts, paths, release notes and status messages included); form
controls keep their normal editing and keyboard behavior.

A minimized, app-hidden or covered window keeps its state and does no panel work:
nothing in it animates, the energy readout does not sample and other displays'
options are not fetched; showing it again picks up the current state. Closing the
window (close button or Command-W) releases its hosting controller and the panel's
controller instead of keeping a hidden panel. Reopening, including from the Dock,
builds a fresh panel on the last native navigation section from the existing library,
playback and download stores. Installed's search text, sort key and direction, Show
only and exclude boxes, and the grids' scroll offsets come back too (see
[Reopening the panel](#reopening-the-panel)); disclosures and uncommitted input start
fresh. Imports and Workshop downloads run in app-owned stores, so closing the window
never cancels them.

The panel opens on the Space you are on rather than switching you to the Space it was
last left on, and so do the wallpaper preview and the Steam and pixiv sign-in
windows. A minimized panel comes back from the Dock when it is opened from the status
menu, the Dock icon or Command-comma, or when the app is activated; the green button still
offers full screen. The app keeps its Dock icon while any of these windows is open, on screen
or minimized, and leaves the Dock when the last one closes. The wallpaper itself keeps playing
on every Space as before, unless the display has a
[different wallpaper for each desktop](spaces.md): then only the desktop you are on plays.

### Reopening the panel

The first Focus filter delivery after launch can ask macOS to reopen the running app.
The reopen and activation handlers leave the panel alone while handling a background
reopen from the system `siriactionsd` or `linkd` agent. The event identifies the agent,
so this also covers other automations from those agents unless they request foreground
activation. A minimized Library stays minimized if activation follows in the same main
queue turn, even after the Apple event clears. A Dock or Finder reopen still brings the panel forward,
even immediately after a Focus change. If the sender is unknown, the panel opens as usual.

Installed's model reports its filters and the grid's scroll offset to
`ControlPanelNavigation.viewState` as they change: a click on a box, view or the sort menu at
once, typing and scrolling at most every 400 ms, and when the page goes away; the
Discover page merges its own scroll offset into the same value. `PanelViewState.normalized()`
checks each report (a known sort key, search text up to 200 characters, at most 32 tags of
128 characters each for the required, excluded and personal tag lists, a supported
minimum rating, an optional non-empty collection id
up to 128 characters, scroll offsets of 0 to
1,000,000 for the Installed, Discover and pixiv grids, 8 KB encoded) and the navigation
keeps the last valid one in memory, where it outlives the window. An invalid report is
dropped and the previous one stays. Reporting builds nothing and reaches no store.

A new window restores the stored state once. Installed:

- puts back the Library view, search text, sort key, direction, tag lists, minimum
  rating and shown collection
  (falling back to **All wallpapers** if that collection no longer exists);
- drops a required tag that no wallpaper in the library carries any more, once the
  library has loaded, so a library that changed in between shows its wallpapers
  instead of an empty grid. It keeps excluded tags, which only hide, and a tag the
  person ticked after the restore;
- scrolls the grid to the stored offset once the grid has settled, limited to what it
  holds.

Discover restores its own offset the same way; pixiv starts at the top. Nothing is
written to disk, so a fresh launch starts in Gallery unless a specific destination was requested. Property drafts, the selection and
disclosures are not restored.

Closing the window lets go of what Discover and pixiv read for it
(`WorkshopStore.unload()`, `PixivStore.unload()`) and of the decoded thumbnails
(`PanelImagePipeline.releaseMemory()`); next-page prefetching stops with it. Each keeps
its place: the search and filters, the page on show, the selected item, and for Discover
the lists Back returns through with their pages, selections and scroll offsets, and where
each page of screened collections starts among Steam's pages. The next visit to the page
reads the page on show again (`loadIfNeeded()`), and Back reads a list's page when it returns
to it; closing again before that visit keeps the same place. A resumed pixiv listing is asked
for as the account now allows. A search whose typing pause ends after the window closed is
dropped, as is a queued pixiv load that has not started. A pixiv account check may finish
after closing and update the sign-in state, but the selected work's pages remain unloaded
until the next visit. The thumbnails' disk caches stay, so those reads come back without
downloading the pictures again.

## Thumbnail corner marks

Installed, Discover and pixiv tiles wear status marks as small round badges:

- A pink heart identifies a local favorite, including the same item when it
  appears in Discover. On Installed it is the heart button in the tile's upper-right
  corner, shown while the wallpaper is a favorite and otherwise on hover, keyboard
  focus or in selection mode; it and the inspector's favorite button toggle it. This
  is the app's saved favorite list, not Steam-account favorites.
- A green trophy identifies **Approved** wallpapers. Discover uses Steam's
  `Approved` tag. Installed reads `approved: true` or an `Approved` tag from the
  local `project.json`, read off the main thread by `LibraryMetricsService`; wallpapers without that local
  metadata have no trophy, and the app does not fetch missing approval metadata
  for imported wallpapers.
- A download arrow on Installed marks a Workshop wallpaper whose author has
  published an update ([Updates](workshop-downloads.md#updates)).
- Discover and pixiv mark a wallpaper already in the library with the Library tab's own
  grid symbol, so it is never taken for a ticked tile; Discover also marks what the
  signed-in Steam account subscribes to with a bookmark
  ([subscriptions](workshop-downloads.md#subscriptions)) and a Workshop preset with
  sliders ([presets](workshop-downloads.md#workshop-presets)).

On Discover and pixiv the marks stack in the upper-left corner. On Installed the trophy and
the update arrow sit in the lower-right corner, clear of the selection check in the
upper-left corner, which the Active or Other display capsule sits beside. All three draw
each mark as the same small round chip, smaller on a compact pixiv tile: a glyph on a dark
disc in either appearance (a bright green trophy, a pink heart). An accent-filled disc is only
ever Installed's selection tick and its update arrow, something to act on. VoiceOver reads
the marks with the tile.

## Selection versus apply

Select an item to inspect it. Apply it explicitly to the chosen screen. Switching
views or changing the target keeps the selection and pending edits. A playlist or
automatic rule can change the display while you edit, including switching back to the
wallpaper you are editing. It loads the saved settings. Apply and Revert still act on
your draft. **Show in library** explicitly selects an assigned wallpaper.

The Installed inspector shows **Resolution** when known and every available tag,
without truncating the tag list. Local dimensions are read in the background:
the displayed video-track dimensions (including rotation), the original image
of an imported/pixiv still, or a loose scene's fixed orthographic canvas.
A preview image or a web viewport never supplies the wallpaper's resolution.
When local dimensions cannot be read, the Workshop's resolution tag is used;
otherwise the row is omitted. Packed scenes do not need to be unpacked or rendered.

**Date added** shows the day the wallpaper's folder entered the library, using the
same timestamp as the Installed sort. It falls back to the folder's creation date
and stays hidden if neither date is known.

The **Usage** row shows how many times the
wallpaper has been used and its total active duration (or **Not used yet** before
any use is recorded). `WallpaperUsageStore` keeps these per-wallpaper counts and
durations in `UsageStats.json` under app support, local to this Mac (not included
in [backup packages](backup-restore.md)) and pruned when a wallpaper is deleted.
Active duration is measured on the awake uptime clock without background polling
timers: showing the same wallpaper on several displays at once counts wall-clock
time once, time stops accumulating while playback is paused, displays sleep, the
session is locked or the Mac sleeps, and reapplying or update-reloading an active
wallpaper does not inflate its activation count. While the panel is open on an
actively tracked wallpaper, the row refreshes once a minute.

Workshop tags supplement the local manifest's tags and inferred facts, with
duplicates removed without regard to case. Selecting an installed Workshop
wallpaper reads missing or day-old public details in the background; downloads
and update checks also supply those details. The cache survives relaunch and
remains usable offline. A failed read leaves cached/local information visible,
and selecting the wallpaper again or refreshing the library can retry. Only
projects with a [verified Workshop origin](#downloads-and-import) can trigger
these lookups, even when automatic update checks are off. Closing the panel or
switching away cancels the selection's request.
Deleting a wallpaper clears its cached details, and a reinstall replaces them.

A right click on an Installed tile opens the actions for that tile without selecting it
first: **Apply wallpaper**, **Add to favorites** or **Remove from favorites**, then what
the inspector's **More actions** menu offers (Preview, **Show in Finder**, **Apply to
display** when two or more displays are connected, **Apply to all displays**,
**Collections** to toggle membership in any local collection or start **New collection…**,
the display's list, **Reinstall from Workshop…** and **Move wallpaper to Trash**), under
the same rules, with **View on Steam Workshop** after **Show in Finder** for a Workshop
wallpaper. Choosing a display in **Apply to display** applies the wallpaper directly to
that display without changing the window's target display (disabled and mirrored displays
are listed as unavailable). The two menus are one list of items (`WallpaperActionItems`);
sharing, the Steam subscription, the author's page and the problem report stay in the
inspector's. The menu acts on the tile that was clicked, never on the ticked selection,
whose tools are in the bar under the grid. With the keyboard, `Return` or `Space` on a
focused tile selects it, `Command`-`Return` applies it (as a double click does), and
`Shift`-`Arrow` (or `Shift`-`Home` / `Shift`-`End`) extends or contracts a contiguous
range selection in grid order around a fixed anchor.

- **Apply wallpaper** activates the selected wallpaper on the current target
  display; for the wallpaper already active there it reads **Reapply wallpaper**, with a
  circular arrow. The Installed, Steam Workshop and pixiv inspectors draw the same button.
  While two or more displays can show a wallpaper of their own, its help names the target
  display, as the toolbar's button names it; the label stays the bare verb.
  Applying has a symbol of its own, a display with a down arrow, also on **Download and
  apply** and a tile's **Apply wallpaper** item; the play symbol only ever starts a rotation
  (**Play**) or resumes playback.
  An Installed tile shows an **Applying** spinner while its apply runs and a quiet
  Apply mark while it waits behind another apply, on the dark disc a Steam Workshop or pixiv
  tile's download ring sits on. A picture under any of these statuses darkens the same way on
  every page, a little more under the **Applying** words so they read on a bright picture. A scene Native Metal refused with this
  app version and these files, when it last ran or its
  [Compatibility check](wallpaper-properties.md#compatibility-check) read it, asks first
  (**Native Metal can’t draw this scene**, with the renderer's reason): applied, it would show
  its preview picture instead of moving. The scene is read again first, since a refusal can depend
  on things its remembered verdict is not keyed to (the shared resources, loose files in the
  project, the saved options): one that now reads clean is applied without a question and
  remembered that way, and one that cannot be read again asks with the remembered reason. **Apply Anyway** applies it; **Cancel** leaves the
  display as it is. **Apply to all displays** asks the same; Reapply, choosing the scene a
  display already shows, playlists, schedules and shortcuts never ask.
- **Apply to all displays** (the inspector's **More actions** menu of an installed
  wallpaper, offered only when two or more enabled independent displays exist) puts the wallpaper on every one of
  them in a single step, whichever display is targeted, and is unavailable once they
  all show it. It is all-or-nothing: if one display fails, the others are put back
  as they were and the inspector says so. It refuses, before changing anything, a
  wallpaper with unapplied property edits (the single-display Apply commits them
  first; use the inspector's **Apply changes** or **Revert** before this one). Mirrors
  follow their source and disabled displays are left alone. See
  [Apply to every display](display-layouts.md#apply-to-every-display).
- **Reapply wallpaper** restarts the wallpaper on the target display: it takes the
  wallpaper off the display and loads it afresh, for one that froze, went blank or
  shows stale content. It is the only Library or inspector control that restarts a
  running wallpaper: double-clicking its tile, choosing it in **Recently used** or
  going back to it with **Previous wallpaper** leave it running. Settings has the
  other restart, **Retry** on the row of a scene that stopped drawing
  ([scene rendering](scene-rendering.md#retry)), and the banner's **Try again**
  opens a wallpaper held back after a crash
  ([crash recovery](crash-recovery.md#what-the-user-sees)). Reapply first checks
  that the wallpaper's files, the display and any unfinished setting edit are still in
  order, and refuses without touching the display when they are not, so a
  wallpaper whose files are gone does not leave the display empty. It waits its
  turn like any Apply and counts as your choice (an automatic rule leaves the
  display alone afterwards), but not as a new apply: the display's history and
  the [support offer](first-run.md#first-wallpaper-support-prompt) are unchanged. The log
  notes it as a `reapply:` line ([diagnostics](diagnostics.md#wallpaper-activations)).
- A wallpaper you apply is never replaced by an automatic change that arrives
  while it waits for its turn on that display: the display's playlist, an
  automatic rule or an update reloading files gives way. The playlist tries
  again one interval later, a rule's event counts as handled, and a reload
  loads the new files at the next update or launch. A newer Apply of yours
  still replaces an older one that is waiting. The log notes each time one gives
  way (`activation yielded to a waiting user choice`), and every activation and
  reload logs who asked and how it ended ([diagnostics](diagnostics.md#wallpaper-activations)).
- **Download and apply** (a Discover wallpaper's inspector) is the one place a
  download applies on its own: it applies the wallpaper to the display targeted
  at the click once it has arrived, unless you chose another wallpaper for that
  display meanwhile. If the physical display changes, the destination is replaced
  locally or a newer choice wins, the inspector explains why the item was skipped. See
  [Download and apply](workshop-downloads.md#download-and-apply).
- Double-clicking a tile on the Installed page activates it as well and does not
  close the window. On Discover, double-click downloads the tile (or applies it
  once it is in the library); see
  [Workshop downloads](workshop-downloads.md#one-decision-per-download).
  `Command`-`Return` on a focused tile does the same on both pages.
- Apply is unavailable when the target display is disabled, is mirroring another
  display, or when the wallpaper kind cannot be rendered (Application or Unknown).
- Background display refreshes and automatic presentation and audio-policy updates
  wait for an in-flight Apply, and Apply waits for an update already running, so
  switching wallpapers does not invalidate itself when its own windows trigger a
  policy update. Explicit Play/Pause can still interrupt an Apply.
- A successful apply leaves the window open until the user closes it (close button
  or Command-W). **Settings → General → Hide window after applying a wallpaper**
  (off by default) hides the app after each successful apply instead, so the new
  wallpaper is visible; the choice is stored in the app's defaults.

The inspector follows Wallpaper Engine's hierarchy: preview (16:10, rounded), title,
facts (kind and size; on Discover the creator and subscribers too), actions and tags.
For an installed wallpaper the filled accent button is **Apply wallpaper** (or
**Reapply wallpaper**) while no edit waits to be applied, beside the favorite button and **More actions**, a menu with
**Preview wallpaper**, **Show in Finder**, **Share…**, **Subscribe on Steam** (signed in
to Steam Community) and **More by this author** for a Workshop wallpaper (see
[Collections, authors and subscriptions](workshop-downloads.md#collections-authors-and-subscriptions)),
**Apply to all displays**, adding it to or
removing it from the target display's playlist, **Reinstall from Workshop…** for a
Workshop wallpaper (see
[Reinstall from Workshop](workshop-downloads.md#reinstall-from-workshop)), **Report this
problem on GitHub** and **Move wallpaper to Trash**. On Discover a wallpaper in the library
leads with the same **Apply wallpaper** (or **Reapply wallpaper**) button, always the accent
button there, enabled where a
double click on its tile would apply it, with **Preview wallpaper**, **Subscribe on Steam** (signed in),
**View on Steam Workshop** and **Share…** below it and **Move to Trash**, drawn in red, last.
Any other item's primary action is **Download** (with **Download and apply** where it can
apply), with **View on Steam Workshop** below and **More by this author** beside the creator's
name. The inspector scrolls on its own and its texts can be selected and copied. While an
edit of the installed wallpaper waits to be applied, a footer below the scrolling content
holds **Revert** and **Apply changes** (see [Properties](wallpaper-properties.md#properties))
under a line saying so and naming the settings that take effect immediately. **Apply changes**
is then the accent button and **Apply wallpaper**, which still applies, is drawn plain, so
the two are never the accent at once (a notice's call to action, such as **Update**, and the
submit button of an open form, such as **Save preset**, keep their own); with nothing waiting the footer is not
drawn. It fades in and out, at once with Reduce Motion, and VoiceOver says **You have unapplied
changes.** when it appears. Each setting that waits says **Not applied** beside its name, in
place of **Modified**, and a display card with one says so under the display's name (see
[Properties](wallpaper-properties.md#properties)). With two or more displays, each display's
card starts collapsed under a one-line summary of its settings, and opens while it holds a
value that waits. A preset's **Apply** is a plain button.

The inspector's card titles (**Compatibility check**, **Wallpaper properties**, **Displays**)
are group headings at the size of a Settings group's title, and an author's property group
heading matches them; a display's own card inside **Displays** keeps its label size, and a
page's own title and the menu bar panel's small capitals are other roles and keep their sizes.

The Installed, Steam Workshop and pixiv inspectors share one set of plain buttons and links. A
plain button (**Revert**, a preset's **Apply**, **Cancel**, **Choose…**, pixiv's **Pause
download**) sets the same type at the
same size as the accent button beside it, on a translucent fill that reads on a
card in either appearance; a link is in the accent colour and underlines under the pointer. An
action that removes something (**Move to Trash**, a preset's **Delete…** and **Delete**,
**Remove from display**) is drawn in red. Like the system's push buttons, buttons with words use
regular-weight type, stay still under the pointer, gain an outline with macOS **Increase
Contrast**, and have fully rounded ends at their largest size (28 points), as full-width segmented
controls and the inspector's favorite and **More actions** buttons do. Across the panel, a control that cannot be used is
faded by the same amount. A link on its own in an inspector card (**Center**, **Check again**,
**Delete…**) is set in the card's label type and answers clicks over at least 20 points of
height; the links under an inspector's notes (**Show in downloads**, **View on Steam Workshop**, **View on pixiv**, **Not
working? Report on GitHub**) are set in the notes' type with their symbols in one column, the
same in all three inspectors.

A link that opens Steam, pixiv, GitHub, Discord or Open Collective by name shows that website's
logo (`BrandMark`) in the colours its brand allows, never in the accent. An action such as
**Subscribe on Steam** or **Report this problem on GitHub** keeps a symbol for what it does.
**Steam Workshop** and **pixiv** in the sidebar and the compact toolbar show those logos too, also
while selected.

Below the compatibility note, an installed Workshop wallpaper links its Workshop page
with **View on Steam Workshop** (a saved pixiv illustration links its work with **View on
pixiv** instead), and an installed wallpaper that can run (not
Application) shows **Not working? Report on GitHub**. It opens the repository's
bug report form in the browser with the wallpaper's title, Workshop link or id,
type, app version, while it is on screen the backend drawing it (with the
renderer's fallback reason), **Playback: paused** while wallpapers are paused (a paused
wallpaper holds one frame, which reads like a stalled renderer) and, when its options are loaded in the inspector, the properties
changed from the author's defaults pre-filled: each with its value and default, marked not
applied only while the change still waits for **Apply changes** (a change that was applied is
what the wallpaper uses), at most 20 with the rest counted. Typed text and the paths of chosen
files are not included, only that they were changed. Wallpaper Engine's own options in effect
(color adjustments, image filter, flip, mouse parallax and playback rate) are listed the same
way under the names Wallpaper Engine's project files use (`wec_hue`, `wcc_v`…): each one whose
value changes the picture or is not its default, so a Workshop preset's colors are in the report
even when nothing was changed. An option its switch disables is left out, unless turning that
switch off still waits for **Apply changes**. When the inspector's
[Compatibility check](wallpaper-properties.md#compatibility-check) of the wallpaper found files
the scene refers to that are not installed, the report lists each one's path and the layer that
asked for it. The fields the form requires (what the
user did, what went wrong, what they expected and the diagnostics report) are
left for the user to fill in. When the panel saw this wallpaper fail
(its download, or the last attempt to apply it), an error notice takes the link's
place with **Report this problem on GitHub**, whose issue also carries the error;
an apply failure stays until an apply succeeds. An installed scene waiting for the
shared scene resources offers neither report: their notice, with **Get shared
resources**, is the way forward (see
[Shared scene resources](workshop-downloads.md#shared-scene-resources)). Nothing is
submitted by the app: the user edits and sends the issue on GitHub. The same report is in the inspector's
**More actions** menu.

### Sharing a wallpaper

A Workshop wallpaper (its id is all digits) has **Share…**: in the Installed
inspector's **More actions** menu, and beside **View on Steam Workshop** on Discover.
It opens the system share menu with the wallpaper's Steam Workshop page, and its title
and the website's home page (the Chinese page for either Chinese app language) as the
message. `PanelController+Sharing.swift` builds both links from fixed parts and the
Workshop id, so nothing a wallpaper or Steam says becomes a URL. Local wallpapers have
no Share: they have no page to share.

## Now Playing

The bar shows the target display's wallpaper, a still and the display name. The
equalizer moves only during active playback while the window is on screen. A paused
or stopped screen shows its own condition even when another display is playing.
A temporary override takes priority over a playlist, then a desktop choice, schedule
or appearance rule. The selected screen and the Library inspector can show different
wallpapers.

Click the summary for details. The panel separates **what the screen is doing**
from **what chose the wallpaper**. It explains holds, a disconnected drive, missing
source files, a covered desktop, load errors and other playback rules. A scene can
keep running after its files disappear. Its assignment and the fact it is still
loaded remain visible. A paused playlist or a playlist waiting for a wallpaper is
separate from a global playback pause.

Details include the next eligible change when known, any overridden schedule,
and relevant Settings or recovery actions. Opening details leaves playback, timers
and shuffle order unchanged. Retry checks the assignment or rule again. **Show in
library** selects the assigned wallpaper. Play and pause affect all displays.

- **Previous wallpaper**, play/pause, **Next wallpaper**, **Random wallpaper**, **Playlist** and
  **Recently used** (below). Play/pause acts on every wallpaper and is enabled whenever any display
  has an assignment, even if the target display is empty; with no assignments it is
  disabled and reports **No wallpaper playing**. The choice outlives a quit: it is
  saved as `paused` under `[general]` in `config.toml`, and an app that quit paused
  pauses again at its next launch once the first wallpaper has drawn its first frame,
  so no display starts without a picture. Pressing play or pause before then wins. The
  log records each press (`wallpaper playback paused by the user`, `… resumed by the user`)
  and each restored pause, so a diagnostics report shows when playback was stopped. A
  pause that a playback rule made (battery, Low Power Mode, another app's sound) is not
  saved, and a saved pause with no wallpaper assigned is dropped, so it never holds
  still a wallpaper applied later. Bridge tests: `Renderer/Bridge/src/tests/saved_pause.rs`.
- **Next wallpaper** changes the target display the way Change now does when a
  rotating playlist runs there: it moves along at once with a fresh interval
  ([playlists](playlists.md#where-it-lives)). Otherwise it takes the library's next supported
  wallpaper, the rule of the Next wallpaper keyboard shortcut ([automation](automation.md)).
  A playlist with nothing else to change to says so.
- **Random wallpaper** (a die, since the shuffle symbol is the playlist's Shuffle order) is the
  menu bar's **Random Wallpaper** for the target display ([Random
  Wallpaper](playlists.md#random-wallpaper)): a wallpaper from the whole library that can play,
  other than the one on show and never one held back after a crash, each coming round before one
  repeats; a rotating playlist gives way to it. It is unavailable for a mirror or a disabled
  display and when nothing else could be picked.
- **Playlist** is lit while the target display has an active playlist — with the order's
  symbol (repeat or shuffle) when rotating, or a sunrise for **Day and night** — and is
  unavailable for a mirror or a disabled display. It opens the target display's playlist
  above the bar (restoring the window's light or dark appearance over a dark seasonal
  bar): what it plays, inline **In order** / **Shuffle** and **Change wallpaper** rotation
  controls (for rotating playlists and when starting rotation), when it changes next (or
  **Playlist paused**), **Change now** and **Pause** (or
  **Resume playlist**), **Stop**, which turns
  the playlist off and leaves the wallpaper on screen, and **Settings…**, which opens
  Settings → Displays. When the target display's playlist is off, the popover lets you
  choose order and interval and press **Play** to start rotating right away without leaving
  the page. When multiple displays use a saved playlist, the popover explains that
  order and interval edits also reach those displays. Pause, Resume and Stop affect
  the current display.

## Previous, next and recently used

**Previous wallpaper** on the Now Playing bar returns the target display to its
last successfully applied wallpaper. Repeated presses continue backward instead of
alternating between two wallpapers. Both directions skip missing, unsupported and
crash-held wallpapers, including those whose warning has disappeared. A failed
application leaves history intact. The menu bar, global
keyboard shortcuts and [automation](automation.md) offer the same commands.

**Recently used** on the bar opens a popover above it that lists up to 50 distinct
wallpapers used on that display, newest use first, and applies one when chosen. The
menu bar shows the latest ten. **Clear history** clears only the target display's
recent list and back history, after asking in place (**Cancel** or **Clear history**): it
cannot be undone, and it also forgets when each wallpaper was last used on that display,
which Installed's **Last used** order sorts by. Neither action deletes wallpaper files.
**Next wallpaper** says so when there is no other wallpaper to change to, whether or not
the display rotates a playlist. Successful
automatic playlist changes are included; reapplying an unchanged assignment adds
nothing.

### Menu bar, one display at a time

The menu bar menu opens on a right click or a Control-click on the icon (a left click opens the
[menu bar panel](#menu-bar-panel) unless Settings says the menu). With one display that can show
its own wallpaper it keeps a flat list:
Previous Wallpaper, Next Wallpaper, Random Wallpaper, Wallpaper Carousel and Recently used act on that display. Above
them, after Play/Pause, **Mute Wallpapers** silences every wallpaper at once and is ticked while it
is on ([Mute all wallpapers](performance.md#playback)); it is one item for the whole Mac, shown
the same way with two or more displays, and shown while it is on even with nothing playing so it can
be turned off. On a Mac with an internal battery, an **On Battery** submenu follows it, in both
layouts and whatever is playing: **Keep Running**, **Reduced Quality** and **Pause** set
Settings → Playback & Power → **On battery** through the same engine setter as the row (with
Settings open, the [Energy use](performance.md#energy-use) comparison restarts for it as it does
for the row), with the current one ticked; after a separator, **Pause While Using Other Apps** switches **When another
app is in front** between **Pause on battery** (ticked) and **Keep running**. A **Mute** or
**Pause** chosen for that row in Settings, which acts on every power source, reads as unticked
there, and choosing the item replaces it with **Pause on battery**
([Pause on battery](performance.md#playback)). A Mac without a battery shows the submenu only
while one of the two choices is not its default, so a choice a restored backup brought can be
undone. A choice made there counts as having answered the
[battery question](first-run.md#the-battery-question). With two or more displays
(enabled, independent and connected; a mirror or a disabled display is not
listed) the menu has one submenu per display, named as the panel names it and ordered
the main display first, then left to right as the screens sit; screens with the same
name get (2), (3). Each submenu holds that display's own Previous, Next, **Random Wallpaper**
(a random wallpaper other than the one it shows, from the whole library; left out when no
other wallpaper can play), **Wallpaper Carousel** (opens the [wallpaper carousel](wallpaper-carousel.md)
over that display; left out when no wallpaper can play) and Recently used (the wallpaper on the display is ticked), then **Remove from Display** while it
shows a wallpaper or **Start Again** once it is empty (it applies the wallpaper that
was removed, the newest in the display's history, and is left out when the display has
none), then **Open in Control Panel**, which makes that display the panel's target.
Removing is the same choice as Eject in Settings → Displays, so a playlist leaves the
display empty ([a display you cleared](playlists.md#a-display-you-cleared)); it is a
menu-only command and has no `wallpapermachine://` link. Choosing an item acts on the
display named by its submenu, never on the panel's target display. Whichever layout, while
Workshop downloads run a line under **Control Panel** counts them and opens Discover
([the download queue](workshop-downloads.md#the-download-queue)). Whichever layout, **Hide
Desktop Icons** comes just before Lock Screen: it hides Finder's desktop icons, or shows them
again, after asking, since Finder restarts to apply it, and it is ticked while they are hidden,
as Finder reports each time the menu opens
([desktop icons and the notch](desktop-picture.md#desktop-icons-and-the-notch)).

`WallpaperHistoryStore` saves per-display history in the
`WallpaperMachine.wallpaperHistory` preference. It survives relaunch, is pruned
when wallpapers are deleted in the app, and remains local to this Mac (it is not
included in [backup packages](backup-restore.md)). Beside the two lists, each display
keeps when each of its last 1,000 distinct wallpapers was put on it, which Installed's
**Last used** sort reads ([Filtering](#filtering)); **Clear history** clears those
dates for the display too. History saved before dates were kept is dated once, when it
first loads: each display's recent list keeps its order, its newest dated at that moment
and each older one a second before, so the wallpaper on screen and those used before it
sort ahead of the never-used ones and behind anything put on a display afterwards.
History records successful assignment and saving; it does not certify every frame a
wallpaper subsequently displays.

### Menu bar panel

**Settings → General → Show menu bar icon** (on by default, saved as
`WallpaperMachine.showMenuBarIcon`, kept by a [backup](backup-restore.md) and turned back on by
**Reset all settings**) controls whether WallpaperMachine keeps an icon in the menu bar. Turning
it off removes the status item at once, closes the menu bar panel, disables the menu bar icon
controls below it (**Clicking the menu bar icon** and **Show energy use in the menu bar**) while
preserving their saved choices, and stops menu bar energy polling so nothing runs in the
background; WallpaperMachine keeps running and reopening it from Applications, Finder or
Spotlight opens the Control Panel. `MenuBarIconVisibility` (`App/Services/Automation/`) holds the
preference and notifies `AppDelegate+Menus` and `AppDelegate+MenuBarEnergy` immediately.

A click on the menu bar icon opens a panel under it, which closes when you click anywhere
else; a right click or a Control-click opens the [menu](#menu-bar-one-display-at-a-time)
instead, and so does VoiceOver's **Show Menu** action on the icon. **Settings → General →
Clicking the menu bar icon** chooses **Shows the panel** (the default) or **Shows the menu**,
which makes a left click open the menu on the press, as before the panel existed. The choice is
saved as `WallpaperMachine.statusItemClick`, kept by a [backup](backup-restore.md), and **Reset
all settings** returns it to the panel.
Opening the panel does not bring the app forward. Its contents settle in from the menu bar
with a short spring while the system opens the popover. Reduce Motion turns both animations
off. If the menu bar hides itself, the panel stays where the icon was clicked instead
of following the icon off screen. The buttons that open a window or quit close the panel first.

The panel is about one display at a time. With two displays that can show their own wallpaper
(the menu's displays, in its order) it starts with a segmented picker of their names, the
renderer's `(id - Role)` left off unless two share a name, with full-title hover tooltips; with
three or more displays it switches to a compact display picker menu with checkmarks so names
stay readable. On shorter screens the body scrolls above the pinned footer within a maximum
height computed from the anchor screen's `visibleFrame`, while taller screens size the popover
naturally to its content. It opens on the display it showed last, else the control panel's
target display, else the main one. A failed wallpaper and a failed automatic change
have separate recovery actions. A button can retry only the display, assignment and
event it described when it appeared. The panel also shows a warning if a video
continues without sound. The controls below follow the selected display.

- The display's wallpaper has a 16∶9 preview, title, kind and state line. Hover
  over the state line or use VoiceOver for the playback explanation, active rule,
  playlist hold and next change when available. Clicking the
  16:9 artwork or title closes the popover, opens the Control Panel with that display targeted,
  opens the inspector, and selects the wallpaper. When the display runs a rotating playlist or
  **Day and night**, a compact badge below the state line names it (`repeat` / `shuffle` /
  `sunrise`, plus **Playlist paused** when held). Click the badge to pause, resume or stop that
  display's playlist, or choose any saved playlist, including smart playlists and schedules.
  When the display has no active playlist, **Saved playlists** opens the same picker if any
  plans are saved. The state line follows the selected screen. It distinguishes a
  wallpaper still loading from a playing wallpaper, a displayed still, a suspended
  display and a failed load. While a switch runs, **Changing wallpaper…** takes
  priority. A [disconnected library drive](library-location.md#a-drive-that-is-not-connected)
  or an active playback rule explains why a screen is unavailable. An
  empty display says **Nothing on this display**, and its line says to choose a wallpaper from
  the switcher below or, with nothing in the switcher, to open the Control Panel to find one and
  apply it. The heart adds the wallpaper to the favorites
  or takes it out: the same favorites as Installed's, and an open control panel shows the change
  at once.
- **Previous wallpaper**, play/pause, **Next wallpaper** and **Random wallpaper**: the commands
  of that display's items in the menu, run the same way, so they take the display's turn in the
  command queue, and a failure shows under the panel and at the foot of the menu. Play/pause acts
  on every display, as the menu's does.
- The wallpaper's own sound: a mute button and a **Volume** slider, the inspector's **Mute this
  wallpaper** and **Volume** defaults, saved when the slider is let go or moved by a key.
  Displays with their own sound choices keep them; the controls' help points to
  **Settings → Displays** to adjust those. A **Mute All** switch below the slider turns global
  mute on or off directly from the popover; while **Mute All** is on, the wallpaper's own mute
  button and slider lock and the note says why. An open control panel's inspector showing
  another wallpaper keeps its options, and a drag on them goes on.
- For a scene or a video, how it is drawn on that display, in a row shaped like the sound's: a
  glyph button opens the **Scaling mode** menu with the inspector's modes (**Original size**,
  **Stretch**, **Fit**, **Fit with blurred backdrop**, **Fill**, **Fill with blurred
  backdrop**), saved at once, and beside it the **Scale percentage** slider from 10% to 100%
  ([scale factor](wallpaper-properties.md#properties)) under the mode's name, applied when the
  thumb is let go or moved by a key. Like Settings → Displays, the slider saves only
  the requested field. Other edits in the inspector stay pending. A conflicting scale
  draft asks you to Apply or Revert first. A factor above 1 holds the thumb at 100%
  and its readout says the factor's own percentage; letting the thumb go there changes nothing.
  Both controls show the value last chosen until it is saved, so a quick second choice is never
  dropped, and the change goes to that display only, even when another display shows the same
  wallpaper. If the display shows another wallpaper by the time the change runs, it is refused
  under the panel. A web page always fills its window, so a web wallpaper has neither control.
  As with the sound, an open inspector showing another wallpaper keeps its options.
- A quick switcher of eight wallpapers that can play (supported and not held back after a
  crash), under **Favorites**, or **All wallpapers** when no favorite other than the shown one
  can play. The shown wallpaper is always first and ringed; the others are shuffled. **Show
  other wallpapers** draws eight others, and each opening of the panel draws ones the last did
  not show while there are enough. A click applies the wallpaper to the display; the tiles and
  their caption stay until the next draw, even when the click changes the pool a draw takes, and
  **Show other wallpapers** then draws from that pool.
- **Recently used**: the four wallpapers used on the display most recently, other than the one
  it shows; a click applies one again.
- **Energy use**: what the app draws now, as Settings → Performance measures it
  ([Energy use](performance.md#energy-use)): the total, its grade or, for a figure a plain video
  or a busy GPU qualifies, the caveat's title, and the battery share on a Mac with a battery. CPU,
  GPU and the caveat's note are in its tooltip and what VoiceOver reads; there is no before-and-after
  comparison. It reads **Measuring…** for the first few seconds unless the menu bar figure was
  already measuring, and **Unavailable on this Mac** where the kernel's counters cannot be read.
  **Wallpaper frame rate** below it updates every two seconds for the selected display’s playing
  wallpaper. For scenes it counts frames the renderer presents to the surface, not the configured
  limit or the display’s refresh rate. A still scene can read **0 fps**. For WebM and Matroska
  it uses the video renderer’s total frames minus drops. The rate starts measuring again when
  you switch displays or wallpapers. Other videos, web wallpapers and sources without a
  readable counter show **Unavailable** instead of an estimate.
- An **update row** when a newer app version is waiting. It dismisses the popover and
  opens Sparkle’s offer. It uses the same discovery state as About, without extra polling.
- **Control Panel**, which opens the window with this display as its target, **Settings** and
  **Quit WallpaperMachine**.

An active control panel can offer a once-a-day reminder. Postponing it keeps the menu
entry available without following you across panel pages.

The 16:9 artwork, quick switcher and **Recently used** show the Installed cover first. If the
wallpaper has a budget-fitting GIF, WebP or APNG preview, it plays over the still while that
cover is in view. The menu bar player schedules both its frame deadline and delivery of the
next decoded frame in the main run loop's common modes: a nested tracking loop need not drain
the main queue. Dragging a slider, holding a button or opening the scaling menu therefore does
not pause a playing cover. Library and Discover grid timers stay in the default mode to yield
during tracking.
**Play Library previews only on hover** plays one cover after a short dwell:
the one under the pointer, or the one with keyboard focus when the pointer leaves. Reduce Motion
always keeps the still. Copies of the same preview share one load. Scrolling back to a
single-frame or over-budget file can reuse its rejection until the file changes or the popover
closes. Closing releases the animations; none is a live render.

Nothing of it runs while it is closed: it follows the stores and reads the stamps of the covers on
show. It reads the selected display's wallpaper options (its volume, and its scaling on each display) first,
then prefetches the cover thumbnail and options of the wallpapers assigned to any other displays
while the panel stays open (sharing one read when displays show the same wallpaper, reusing an
in-flight read if you switch early, and keeping the **Volume** and scaling rows steady until the
values land). Each opening builds it again.
`StatusPanelModel` (`App/Services/Automation/`) decides what it shows and the switcher's draw
without AppKit; `StatusPanelController` and `StatusPanelView` (`App/Views/ControlPanel/MenuBar/`)
hold and draw it; `AppDelegate+StatusPanel` routes the click and carries out its commands.
The artwork button keeps its inner cover non-hit-testing and clips its hit area strictly to the
16:9 frame so aspect-filled covers never intercept clicks on the display picker above it.
Tests: `StatusPanelModelTests`, `StatusPanelControllerTests`, `StatusPanelPreviewTests` and `StatusPanelRenderTests`.

#### Energy use in the menu bar

**Settings → General → Show energy use in the menu bar** (off by default, saved as
`WallpaperMachine.menuBarEnergy`, kept by a [backup](backup-restore.md) and turned off by **Reset all
settings**) puts the app's power beside the menu bar icon, `840 mW` or `1.2 W` in the menu bar's
font with steady digits, `…` until the first reading. A figure a plain video or a busy GPU
qualifies is drawn dimmed; the tooltip gives the grade or caveat, CPU, GPU and the battery share.
On a Mac that cannot measure the icon stays alone. The figure follows the switch at once.

One `MenuBarEnergyMeter` (`App/Services/Diagnostics/MenuBarEnergy.swift`) owns an
`EnergyUsageMonitor` for both the figure and the panel's row, separate from Settings' readout. It
samples every 5 s for the figure and every 2 s while the panel is open; a change of pace keeps the
samples it holds, so opening the panel with the figure on shows a reading at once. With the figure
off and the panel closed no timer exists. While nobody is at the Mac (displays asleep, session
locked; `WallpaperPresentationPolicy.onAttendanceChanged`) the figure is dropped and nothing samples.
Only the open panel reads the existing `SurfaceHealth.frames_presented` or sample-buffer
video counters. It compares successive counts from the same load over the actual elapsed
time; it never enables renderer diagnostics or asks for work on each frame.
`AppDelegate+MenuBarEnergy` draws it. Tests: `MenuBarEnergyMeterTests`, `EnergyReadoutTests` and
the status panel's tests.

## Deleting wallpapers

By default the confirmation sheet moves the managed library copy to the Mac's Trash.
**Settings → Library → Permanently delete wallpapers** lets manual deletions skip the
Trash. The confirmation names the wallpaper or batch size and warns that deletion
cannot be undone. Linked folder removals and storage cleanup still use the Trash.
Imported source folders are never touched, and a wallpaper
playing on a display is ejected first. After successful deletion, each affected
independent display returns to its most recently used wallpaper that is still
installed and supported, skipping crash-held wallpapers and every item requested
in the same deletion batch. Mirrors follow their source. An active playlist
chooses the replacement from its own source instead, preserving its order or
shuffle round; an empty source leaves the system wallpaper visible. With no
usable history, the display likewise stays on the system wallpaper. **Remove
from display** still deliberately clears it without choosing a replacement.

A failed move to the Trash restores that display's original wallpaper. A
replacement that cannot load leaves the display empty and reports playback
recovery separately from which files were deleted, so deleted items still lose
their library metadata. No succession of older wallpapers is loaded to hide
the failure. Deletion and replacement share one command; a later user choice
runs afterwards and takes precedence.

A disconnected display, or a wallpaper
folder removed outside the app, can keep its assignment: once the library has been
scanned, an already loaded scene and its mirrors can continue running. An empty
display cannot start a missing source. Reinstalling the wallpaper lets the display
load that assignment again.

- Single: **Move wallpaper to Trash** in the inspector's **More actions** menu or the
  tile's right-click menu, or `Delete` (either key, with or without `Command`, as in the
  Finder) on a focused tile.
- Batch: **Select** in Installed's header row switches the grid into selection
  mode, where every tile shows a check and clicking a tile toggles it;
  `Shift`-click extends across the shown order and **Select all** in the footer
  ticks every tile the current search and filters show. Outside selection mode the
  check appears on hover and `Command`-click (or `Control`-click) toggles it. The
  footer shows the count with **Select all**, **Clear**, **Add to playlist**, the
  favorite tool, **Move N to Trash** and **Add to collection…**. **Add to playlist** is
  a menu of [playlists](playlists.md#the-playlists-tab). The favorite tool reads **Add to
  favorites** and makes every ticked wallpaper a favorite, or **Remove from favorites**
  when they all are. A batch takes at most 4,096 wallpapers and says so when more are
  ticked. `Delete` acts on the selection from
  the grid, **Select** switches to **Done** whenever selection mode is on or any tile is
  ticked (including via `Command`-`A` or `Command`-click), and `Escape` or a single click
  on **Done** leaves selection mode and clears the selection.
  The selection survives a change of view, search or filter. The footer reports
  hidden checks and offers **Keep only visible**. Both Delete keys and Command-Delete
  act on the checked set. Review the hidden count in the confirmation. One confirmation sheet
  covers the whole batch, every wallpaper is trashed independently, the library
  refreshes once, and any wallpaper that could not be removed is reported in the
  error banner while the rest are gone.
- Drag-select: holding a tile still for 350ms checks it and sweeping on checks
  every tile from the pressed one to the one under the pointer, in grid order;
  sweeping back unchecks the overshoot, and resting near the grid's top or bottom
  edge scrolls it. Starting on a checked tile clears instead. Once a selection is
  under way, in selection mode, or when the press starts on a check box, moving
  onto another tile starts the sweep without the hold; otherwise a drag that moves
  before the hold completes does nothing. The click ending a sweep is ignored, so
  it never toggles the last tile or changes the inspector.
- Teaching it: while a selection or selection mode is active, the footer shows a
  tip about the gesture with **Got it**, until the user sweeps across two or more
  tiles or presses **Got it**. That is stored in the app's defaults
  (`WallpaperMachine.dragSelectLearned`, like `welcomeSeen` in the
  [first-run guide](first-run.md#first-run)). Afterwards selection mode keeps a
  one-line reminder, and the **Select** tooltip mentions the gesture too.

## Target display

The toolbar's target-display menu chooses which display Apply acts on, and which display
Now Playing shows. In a wide window the button names the chosen display next to its icon; a
narrow window shows the icon alone and the help names the display. Inside the menu, each
enabled display also shows its currently applied wallpaper title beside the display name.
With two or more displays
that can show their own wallpaper, the inspectors' **Apply wallpaper** and **Reapply
wallpaper** help names it too. Disabled and mirrored displays are listed but not selectable, annotated
`(disabled)` or `(mirrored)`; the menu waits while a wallpaper command runs. A target that
can no longer be chosen stays stored (the menu bar and automation read it) and the menu reads
**Target display** until another is picked.
Per-display enablement, independent/mirror mode, mirror source, scaling (No scaling,
Stretch, Match, Match with blurred backdrop, Fill, Fill with blurred backdrop), **Scale** (combining the 10%–100%
percentage slider with the numeric scale-factor field, preserving `> 1.0` zoom-in
cropping values, see
[wallpaper properties](wallpaper-properties.md)), frame rate, mute and
volume live in **Settings → Displays**, beside each
independent display's **Playlist** (see [playlists](playlists.md)). Day/night
playlist pickers, automatic selection pickers, desktop Space tiles and native
lock-screen / screen-saver source pickers share one searchable cover-thumbnail
chooser (`WallpaperThumbnailChooser`) that keeps unavailable saved choices visible
without overwriting them. When the frame-rate
ceiling in force is below the saved frame rate, the field notes it and names what set
it: `Limited to N fps by Performance settings` with a button to Settings → Performance
while the Performance cap holds it, or `Limited to N fps while the battery is low` (on
battery, in Low Power Mode, while the Mac is hot) with a button to Settings → Playback &
Power while a Reduced quality choice does. The ceiling is the one the engine reports
(`effectiveFrameRateCap`): the Performance cap lowered by the reduced-quality frame rate
while that is in force. The inspector's per-display frame-rate field shows the same
note. Saved frame rates are never rewritten.

The inspector's per-display sections also hold **Horizontal position**, **Vertical
position** and **Center** for scene and video wallpapers: where the wallpaper sits on
that display, followed live while a slider is dragged and saved when it is released, per
wallpaper and per display (see
[display position](wallpaper-properties.md#display-position)). They are not on the
Settings → Displays page, and a mirror display is always centred.

**Copy or swap wallpapers** under an independent display transfers its current
wallpaper to another eligible screen or exchanges their assignments, and
**Apply to all displays** in the inspector puts one wallpaper on every eligible
screen at once. **Display
layouts** below the display sections saves and reapplies named arrangements.
Unavailable layouts stay visible with their missing resource, and all targets are
validated before changes. These operations preserve existing playback rules and
use the normal command queue. See [Multi-display wallpaper layouts](display-layouts.md)
for recovery, history, saved settings and the per-Space boundary.

**Different wallpaper for each desktop**, under **Wallpaper** on each display's card
and in the Library's target-display menu, gives each regular desktop of the display
its own wallpaper or saved playlist. While it is on, the card shows a tile per desktop
with its cover, the current one outlined; a tile opens a chooser with a search field
and the installed wallpapers as covers, and Apply sets the current desktop's wallpaper,
which the toolbar button names. Reordered desktops keep their UUID-based choice,
unavailable desktops can be forgotten, and **Automatic wallpaper selection** shows the
same mode by name. See [a wallpaper for each desktop](spaces.md) for transitions, pause
and lock-screen ownership limits; this mode does not create or switch Spaces.

A display the app has never configured starts enabled with the primary display's
wallpaper, so a newly connected monitor shows a wallpaper without a trip to
Settings. Turning **Enable wallpaper** off saves that choice under the display's
identity, and it stays off when the display reconnects. A display switched to
mirroring shows its source even if it kept an earlier wallpaper; applying that
wallpaper again does not make it independent.

The **Primary display** row belongs to whichever display macOS makes the main one,
but a wallpaper belongs to its display. When another display becomes the main one
(a wake, a lid, a new arrangement), the previous main display keeps the wallpaper
it showed, also while it is disconnected, and the new main display shows what was
saved for it: nothing if its wallpaper was switched off or the display is set to
mirror. A main display the app has never configured shows the wallpaper the previous
main display had. `config.toml` records the display the row last described as
`primary_display`; an older file without it hands nothing over until that record
exists. Neither wallpaper reloads: the scenes stay on their displays.

If a mirror temporarily becomes the main display and no independent wallpaper is
chosen for it, its saved mirror source and any earlier wallpaper survive the handover
back. It resumes following that source, including subsequent wallpaper changes.
A playlist, rule or schedule changing the main display's wallpaper in that window
counts as no choice: only the user's own apply replaces the mirror. Automatic
applies preserve the mirror's physical-display alias as well as its saved source
and earlier wallpaper, even when that earlier wallpaper is being applied.

The renderer titles displays by CoreGraphics vendor and model numbers
(`Vendor 1552 - Model 41055 (1 - Primary)`). `DisplayTitleResolver`
(`App/Services/Desktop/`) replaces that label with `NSScreen.localizedName` — the
name System Settings shows, such as **Built-in Retina Display** — keeping the
renderer's `(id)` or `(id - Primary)` suffix. Renderer display ids are `primary`, a live
CoreGraphics id or `identity:{json}`, so the resolver matches the live id inside
the title suffix and the identity UUID against `NSScreenNumber` /
`CGDisplayCreateUUIDFromDisplayID`. It applies to the target picker, Settings →
Displays, mirror-source menus and the inspector's per-display sections; a display
without a matching screen keeps the renderer label. The renderer's own titles and
ids are unchanged, so nothing persisted or sent over the bridge moves.

## Filtering

Installed, Discover and pixiv share one **Filters sidebar**. The page's **Filter**
button opens and closes it: a funnel symbol, the label "Filter" and, when filters are
active, their count in a badge; on Installed the button's badge and tint count only
narrowing filters beyond the active view scope (excluding the Favorites and collection
view scopes themselves), while the sidebar header's count and **Clear** button still
include them. The accent indicates that a filter applies. Opening the sidebar alone
leaves the button untinted. Disabled links use a neutral color.
The sidebar is a 260-point column at the page's leading edge, a floating panel (glass
from macOS 26), with the search bar and grid narrowing beside it. The page resizes once.
The new column fades in within its own bounds unless Reduce Motion is on. Its header holds **Filters**, the count, **Clear** and,
at its top-right corner, the sidebar button that closes it. One sidebar serves the
window: it stays open from one library page to the next, showing that page's
filters, and waits out Settings, which has none. Below 1,060 points, opening
Filters or the inspector gives that panel priority. Widening the window restores
room for both. It is not a popover: it holds neither the support prompt nor other popovers
back. It starts closed and nothing is stored; closing never changes the search or
the filters. While the sidebar is collapsed and active filters narrow the current view
(narrowing filters on Installed, excluding the Favorites and collection view scopes; any
non-default filter on Discover or pixiv), a single-line horizontally scrollable active
filter chips strip (`ActiveFilterChipsBar`) appears under the page header so each active
filter can be removed individually or cleared together with **Clear** without reopening
the sidebar. Each page's groups are listed below. Tags in the sidebar and in the
Installed, Discover and pixiv inspectors render as clickable chips (`TagChip`): on
Installed and Discover a click selects a tag (accent fill and a check) so only wallpapers
carrying it are shown, several selected must all be carried, and a second click lets it go;
Option-click, or **Hide this tag** in the chip's context menu, hides every wallpaper
carrying it instead (struck through in red) and a click lets that go too; on pixiv a
click searches pixiv for that tag immediately. The Tags group's **Reset** puts its chips
back.
Groups fold open and shut with a short animation (none under Reduce Motion).
Collapsed groups retain their state and show their own active count:
Show only counts selected tags, and exclude groups count visible boxes that differ
from that page's defaults. **Clear** restores those defaults; hidden or unknown
tags are not claimed to be represented by the sum of visible group counts.

- **Installed:** the sidebar opens with the **Collections** group
  ([Local collections](#local-collections)), then carries Discover's boxes and rules
  (see below), applied in the page to each wallpaper. **Show only** starts with Favorites,
  Assigned to target display and Update available, then Approved, Audio responsive
  and Customizable; **Type** (Scene, Video, Web) reads the wallpaper's kind; **Age
  rating** and **Tags** read cached Workshop details when known, joined with its
  `project.json`, which `LibraryMetricsService` turns into Steam's tags
  (the row's `tags`: the manifest's genre tags,
  `contentrating`, `Approved`, `Audio responsive` for
  `general.supportsaudioprocessing` and `Customizable` for user properties beyond
  `schemecolor`); a wallpaper without a genre counts as Unspecified. A manifest
  carries no Workshop resolution or category, so those filter boxes remain Discover-only.
  The Show only boxes start unticked and a ticked one requires its tag; Type and Age
  rating are boxes that start ticked (a library hides nothing by default) and an unticked box hides
  every wallpaper carrying that tag, case-insensitively. The [personal filters](library-views.md#find-a-wallpaper-and-make-a-playlist)
  require every selected personal tag and a minimum rating when set. Search matches
  personal notes and tags, the title, project tags, the author the manifest names (its
  `author`, or the one a [pixiv](pixiv.md) save records; a Workshop manifest names
  none) and the first 8,000 characters of its `description`, ignoring case, accents
  and character width (`cafe` finds *Café*, half-width katakana finds full-width;
  kana keep their voicing marks). The manifest's words are read and folded off the
  main thread by `LibraryMetricsService` (`LibrarySearchText`) and are only
  searched, never shown. A Workshop link (a `steamcommunity.com` page or a
  `steam://` link) finds that wallpaper by its id alone, never by a description
  that mentions it, and so does a bare id of six digits or more that an installed
  wallpaper has; a number no installed wallpaper has for its id is searched as
  words (without the spaces around it), so a saved [pixiv](pixiv.md) work's artwork
  id finds it through its description. A search that is a local collection's whole
  name (case, accents and surrounding spaces aside) also shows that collection's
  wallpapers. Filtering never activates a wallpaper. The header's
  sort menu offers Name, Type, Favorites, File size, Date added, Last used, Most used and Energy use, with
  a direction button beside it; choosing a key starts in the direction people ask
  for it (names A→Z; favorites, largest, newest, most recently used, most used and heaviest first), and
  names break ties. File size is the wallpaper folder's total and Date added is when
  the folder entered the library (download or import), both measured off the main
  thread by `LibraryMetricsService` and re-checked only after a library reload;
  wallpapers not yet measured sort last. Last used is when the wallpaper was last
  put on a display, the newest across displays ([history](#previous-next-and-recently-used));
  a wallpaper never used since that was recorded sorts last either way, and the
  list sorts again when a wallpaper is applied. Most used sorts by total active
  usage duration from `WallpaperUsageStore` (with activation count breaking ties);
  wallpapers never used sort last in either direction, and returning to the window
  commits elapsed active time and re-sorts. Energy use sorts by the wallpaper's
  measured power ([Per-wallpaper energy rating](performance.md#per-wallpaper-energy-rating));
  wallpapers without a shown rating sort last in either direction, and returning to
  the window refreshes ratings recorded in the background while it was away.
- **Discover:** the sidebar is Wallpaper Engine's own filter list — Show only
  (required tags), then Type, Age rating and Resolution as tick boxes whose
  unticked entries are excluded, and the Tags chips (see [workshop-downloads](workshop-downloads.md)).
  Sort starts on Most popular this year. A keyword search on Wallpapers or
  Collections starts on Relevance. Clearing the search restores the previous
  browsing order. The app saves that order and the filters across relaunches
  and updates (`WorkshopStore.browseFiltersKey`). Search text and the order
  chosen during a search last only for that search.
- **pixiv:** the sidebar starts with the pixiv account (sign in, or who is signed
  in and **Log out**). Signed-out Bookmarks and Following show the sign-in action only in the
  page message. The filters include Orientation, Minimum size, Age rating and
  AI-generated; its Mature (R-18) box waits for a sign-in. The page's menu lists
  rankings while the search field is empty and search orders once it is not. See
  [pixiv](pixiv.md#browsing).

An empty result offers recovery for the actual restriction: **Clear search**,
**Clear filters** (plus **Show filters** while the sidebar is closed), or **Clear search and
filters**; on Installed a search alone says no wallpaper matches it. An empty **Favorites**
view (when no installed wallpaper is a favorite) says **No favorite wallpapers yet**,
explains how to favorite one, and offers **Show all wallpapers**, whatever the search and
filters. An empty local
collection says **This collection is empty**, names it and how to add wallpapers, and
offers **Show all wallpapers**, whatever the search and filters; a collection whose
wallpapers are all gone counts as the filter that hides them. On Steam Workshop a search
alone suggests a different search; only a search with filters set also suggests removing
some and says that every selected tag must match. A Workshop link
whose item is not installed says so whatever the filters, and so does a bare id while no
filter applies (under filters it may be words they hide) once it arrived whole: pasted,
dropped, confirmed with Return or restored with the window. An id being typed stays an
ordinary search, so its prefixes from six digits on never claim to be items. Either way it
offers **Show in Steam Workshop** beside **Clear search**: Discover's wallpapers list with
that item and its id in the search field, as pasting it there does
([opening an item from a link or id](workshop-downloads.md#opening-an-item-from-a-link-or-id)).
A link to an id shorter than six digits is an ordinary search, since Discover's field
looks up no bare id that short.
A Workshop response with no restrictions offers Refresh instead of an
ineffective Clear. First loading, Workshop failure/Retry and an empty local library
keep their own states; a refresh can leave existing results visible. Installed, Steam
Workshop and pixiv show their first loading with the same small progress ring, which
stops while the window is hidden and with Reduce Motion.

### Local collections

The **Collections** group at the top of Installed's Filters sidebar lists named local
collections with their sizes, separate from Steam's Workshop collections and the
author's tags; the **Collections** dropdown capsule in Installed's scope bar offers the
same quick switch (plus **All wallpapers** and **New collection…**) even while the Filters
sidebar is closed. Choosing a collection shows it on Installed (the dropdown capsule takes
its name and accent; the
Filters sidebar count includes it, while the header's Filter badge counts only narrowing
filters beyond the view scope), choosing it again or switching back to **All wallpapers**
shows every wallpaper again, and a collection deleted while it is shown returns the page
to All wallpapers. **New collection…** under the list (or from the scope bar's Collections
menu or a wallpaper's **Collections** submenu, which opens the sidebar and expands
Collections) creates one with an inline name field
(a refused name says why under the field), and a collection's context menu
(and its VoiceOver actions) offers **Play** and **Shuffle**
([playlists](playlists.md#playing-from-installed)), **Rename…**, inline, and **Delete…**, which asks
in a confirmation sheet. Add selected wallpapers through **Add to collection…** in
Installed's footer (or **New collection…** there, named from the selection), remove
selected members of the shown collection, toggle membership from a tile's right-click
**Collections** submenu (or the inspector's **More actions** menu), or toggle membership
in the inspector's Collections card, whose **New collection…** creates one holding the
wallpaper. A collection filter composes with search and the existing filters. Deleting a
collection leaves its wallpapers installed. Collections can feed
[playlists](playlists.md#collections-and-saved-playlists).

## Downloads and import

Discover tiles show their own download ring (progress, cancel, sign-in needed,
retry; see [Download state on the tile](workshop-downloads.md#download-state-on-the-tile)).
Several tiles download at once and the toolbar's downloads button sums them (its
ring and label carry the batch's progress and summary). The Downloads popover opens
from that button, which appears while downloads exist, and from **Show in
downloads** in the inspector; it always hangs from the toolbar button. The Import
popover opens from **Import** in Installed's header row, and **File › Import…**
(`Command`-`O`) opens its file picker while the panel is open; imports copy source files
into the library and leave the originals untouched, with a duplicate policy of
**Skip duplicates**, **Keep both copies** or **Replace if changed**. Closing a
popover, or the window,
never cancels work: `LibraryImportStore` runs the import for the app, not for the
page. Quitting cancels and awaits an active local import. A folder linked in Settings →
Library & Steam is imported from the same way whenever it gains a file
([linked folders](linked-folders.md)).

The import report records each source and whether it was added, replaced, identical,
skipped, canceled or failed. A completed import stays visible in the toolbar until
you review it. **Show in Gallery** reveals the actual library copies, including a
renamed duplicate, without selecting or applying a wallpaper. **Return to results**
restores your search, filters and view. If copying succeeded but the library could
not refresh, **Retry library refresh** scans again without copying the files twice.

When you choose a folder, WallpaperMachine checks its top level for loose videos,
pictures and HTML files alongside project folders. It treats a folder containing
`project.json` as a single project, so its internal assets are not imported twice.
The report distinguishes an unreadable folder from one with no supported files.

The library keeps a numeric folder name as the local ID even for projects created
on this Mac. Workshop features require a matching `workshopid` or `workshopurl` in
the project manifest, or a receipt attached by the downloader to the installed
directory and its manifest. A copied receipt does not identify a new folder.
Without this evidence, the project keeps its local favorites, presets and other
references. Steam details, update notices, Workshop share links and optional
reporting treat it as local. Volumes without extended attributes can still install
downloads and use the evidence in their manifests.

An import takes Wallpaper Engine project folders, a Steam library, a Wallpaper
Engine folder, a project's own files, videos (`mp4`, `m4v`, `mov`, `webm`, `mkv`,
`avi`; importing never checks the format, so a file macOS cannot play is imported and
refused when applied, [with its format named](performance.md#video-playback)), HTML
files and pictures. A video becomes a `video` wallpaper with the id `local-<file name>`
and a 512 px `preview.jpg` (`VideoPoster`: the frame a tenth of the way in, at most
3 s, past a fade-in), so its tile has a picture; a clip AVFoundation cannot decode is
imported without one. At launch, a `local-` video project imported before posters
existed, with no `preview` in its manifest, gets one and the library is rescanned.
Pictures may be `jpg`, `jpeg`, `png`, `gif`, `webp`, `heic`,
`heif`, `tif`, `tiff`, `bmp` or `avif`, at most 512 MB. A picture becomes a still
`web` wallpaper with the id `image-<file name>`, packaged the way pixiv pages are
(`StillImageWallpaper`; see [pixiv](pixiv.md#saving-a-page)): the original kept as
`image.<ext>`, a 512 px `preview.jpg`, and a `display.jpg` shown instead when the
format is not one a web view shows as it is (`jpg`, `png`, `gif`, `webp`) or the
long side exceeds 8,192 px. Its **Image fit** and **Background color** labels are
translated like pixiv's. A picture ImageIO cannot measure or scale is reported and
not imported. A project is refused when its manifest's `file` names something its
folder does not hold, with one exception: a scene may keep its entry inside a
package, so it must bring that entry with `.pkg` in place of its extension, or the
same name as `.json` beside it. A Workshop item that ships a Windows program in
their place is reported and never installed. One already in the library is refused
when it is applied, before any display changes, and when it is previewed, and its
[Compatibility check](wallpaper-properties.md#compatibility-check) reads the entry
as missing. The project's own `project.json` is never that `.json`, because it holds
no scene: an entry called `project.exe` has to bring `project.pkg`.
A Workshop preset folder is imported as one self-contained wallpaper
built on its base, found next to it (a Steam library) or already in the library; see
[Workshop presets](workshop-downloads.md#workshop-presets). Files and folders dropped on
the Installed page are imported with the popover's duplicate policy (the page shows an
outline while they are over it, and refuses the drop while an import runs). Files dropped on the
Dock icon, or opened with WallpaperMachine from Finder (`CFBundleDocumentTypes` in
`Info.plist`, rank Alternate, so the app never becomes a default), are imported the
same way with **Skip duplicates**, and the window opens on Installed with the
import shown as an activity pill in the toolbar.

A chosen folder is searched for projects where Steam and Wallpaper Engine keep
them, so the right subfolder need not be found first. It may itself be a project
(it holds a `project.json`) or hold project folders; otherwise these folders
inside it are read: `steamapps/workshop/content/431960`, and the
`projects/myprojects` and `projects/defaultprojects` of a Wallpaper Engine
install. The pick can be the Steam library, `steamapps`, `steamapps/common`, the
install (`wallpaper_engine`), a copy of it from another computer (`Wallpaper
Engine`, or the folder holding that copy), its `projects` folder, or either half.
Each project keeps its folder name as its library id, except a Workshop project
copied under another name: when the folder name is not a Workshop id, the id in
the project's `project.json` (`workshopid`, else the item its `workshopurl` link
names) becomes the library id, so update checks, the Steam link and duplicate
detection work for it. Only a whole positive number counts, and digits in a
folder name are never taken for an id; anything else keeps the folder name. When
that id is already installed the duplicate policy decides, so nothing is renamed
or overwritten, and the log records each recognition. Choosing a project's own
`project.json`, `scene.json` or `.pkg` file imports the folder that holds it when
that folder has a `project.json`; any other file is handled as before. Links are
never followed: not a chosen file, not its folder, not the manifest beside it,
and a searched folder that resolves outside the chosen one is ignored. A large
`defaultprojects` folder imports every project in it, each failure listed
separately in the report.

**Keep both copies** never copies what the library already holds. Before it files a
candidate under a new id, it compares it with the installed item of the same id:
the same folders and files, of the same sizes, with the same bytes (a project's
`project.json` is read first, and reading stops at the first difference). Finder's
`.DS_Store` files do not count, nor does the `.mwe-user-assets` folder the app
writes into an installed web wallpaper once you pick a file or folder for one of its
properties. A match is reported as skipped and nothing is
copied, so importing a multi-gigabyte project twice costs one read of it and no
second copy; any difference makes the second copy as before. A video or HTML file
is compared with the copy the library kept, and a picture with its kept original
(`image.<ext>`). Anything that cannot be shown identical counts as different: a
link or special file, a very large tree, a file that cannot be read or that changes
while it is read. A preset is assembled on its base, so it never matches the folder
it came from. The comparison can be cancelled with the import and leaves nothing
behind.

**Replace if changed** brings in a newer copy of a project that is already installed
without deleting anything first. It compares the same way, so identical content is
skipped and reported as before, and a project the library lacks is added. A changed
one is copied to the import's temporary directory and checked as every import is,
then swapped with the installed folder in one step (`RENAME_SWAP`): the library never
lacks the id, the old tree ends up in the temporary directory, which is removed, and
a failure or a cancel before the swap leaves the installed project exactly as it was.
The installed item must be a real folder holding a regular `project.json`; a link, a
file, or a folder without a manifest is reported (`Could not replace <id> …`) and
left alone, since it is not a wallpaper's to discard. It need not be able to play, so
a damaged install can be repaired from its source. The wallpaper's saved options,
user files and collections are keyed by its id and stay with the new files. A
replaced project counts as imported and is also listed in `Report.replacedIDs`: once
the library has been rescanned, `LibraryImportStore.reloadReplaced` reloads each one
on every display showing it (the same reload a Workshop update uses), so the display
shows the new files rather than what it had loaded. A quit waits for the import's own
file work to be cancelled and cleaned up, but not for the rescan or a reload, which
can last as long as a scene takes to load: it starts none that has not begun, and the
next launch loads what the displays show afresh. The Dock icon and Finder's Open
With never replace; they stay on **Skip duplicates**.

A local import's temporary directory holds an ownership marker and a live file
lock. Startup reclaims abandoned marked directories; an unmarked legacy directory
must have a valid task name and an entire inspected tree older than 24 hours, and
active or uncertain directories are kept.

Busy imports show indeterminate progress. If an import finishes while its popover
is closed, a result pill stays in the toolbar until its popover has been opened and
closed; a report that arrives while the popover is open needs no pill. Counts and
each failure stay available inside Import. A popover opened from the pill keeps the
pill, its anchor, in the toolbar while it is open, and keeps showing its report when
the store forgets it. The pill's memory lasts as long as the window; a report that was
already there when the window opened is not announced as a new result.
Already-installed shared resources offer re-download as a secondary action rather
than another recommended primary.
