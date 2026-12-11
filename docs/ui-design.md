# URDMS Console: UI design brief

Applies to the Flutter console in `controller-app/` (web, Android phone, Windows desktop: one codebase).

## Subject and direction

The console is a working instrument for lab staff: scan a room of devices, spot the one that needs attention, act on it. It is looked at for hours, often on a dim monitor, so the design is **quiet, flat and exact**, in the manner of shadcn/ui, with a touch of beui, Aceternity and Magic UI: hairline borders, tight radii, ink-coloured primary actions, almost no colour except where colour carries meaning (online, warning, danger).

What replaces the previous "blue-to-purple gradient, glow and aurora" look:

- **No glows or blurred shadows on surfaces.** Depth comes from a 1px border and a tonal step between background and surface. The one allowed flourish is `cardGradient()` (`kit.dart`): a barely visible diagonal tint on cards. `BorderBeam` (a slow light that travels round the border) is used only on the update banner.
- **The ink is the primary colour.** Primary buttons are near-black in light mode and near-white in dark mode (shadcn convention). Colour is not decoration.
- **One memorable thing: the lab seat grid.** The logo is a 3x3 grid of seats with one selected node in teal. The same grid motif returns on the login panel (a seat map) and as the faint dot background on phone login. Everything else stays disciplined.

## Logo

`BrandMark` (`lib/ui/kit.dart`): near-black rounded tile (radius 24%), eight dim dots in a 3x3 grid, the top-right dot replaced by a teal node with a halo ring: "one device selected among many". Wordmark is lowercase `urdms` in Manrope Bold with -0.6 tracking. Assets: `assets/brand/mark.svg|png`, `web/favicon.svg|png`, `web/icons/*` (incl. maskable), Android launcher (legacy mipmaps + adaptive foreground, background `#111113`). Regenerate with the generator described at the bottom.

## Colour tokens (`lib/ui/theme.dart`)

| Role | Dark | Light |
|---|---|---|
| Background | `#09090B` | `#FAFAFA` |
| Surface (cards, sheets) | `#0F0F12` | `#FFFFFF` |
| Muted fill (chips, tabs track) | `#1B1B1F` | `#F4F4F5` |
| Hairline border | `#26262B` | `#E4E4E7` |
| Text | `#FAFAFA` | `#18181B` |
| Muted text | `#A1A1AA` | `#63636B` |
| Primary (ink) | `#FAFAFA` on `#18181B` | `#18181B` on `#FAFAFA` |
| Accent "signal" teal | `#2DD4BF` | `#0F766E` |
| Success / Warning / Danger / Info | `#4ADE80 #FBBF24 #F87171 #60A5FA` | `#15803D #B45309 #DC2626 #1D4ED8` |

Accent teal is reserved for: logo node, focus ring, live/selected markers. Status colours appear only as a 6px dot, a 10% tint behind a badge, or a text colour. All text pairs meet WCAG AA (muted text on background is 6.9:1 dark, 5.9:1 light).

## Typography

- **Inter** (body and controls; Regular, Medium, SemiBold, Bold) paired with **Manrope** (display, headings, big numbers; SemiBold, Bold, ExtraBold), both SIL OFL 1.1, cut as static Latin instances from the variable fonts. **Geist Mono** for IDs, IPs, addresses, pairing codes, commands and tabular numbers.
- **Noto Sans Bengali** (OFL) registered as fallback so Bengali text never falls back to a system tofu font.
- Fonts are bundled in `assets/fonts/` (licences in `OFL-Inter.txt`, `OFL-Manrope.txt`, `OFL-GeistMono.txt`); nothing is fetched at runtime.
- Scale (px / weight / tracking): display 32 / 600 / -1.0; headline 30, 26, 22 / 600 / -0.8 to -0.45; title 18, 15, 14 / 600; body 15, 14, 12.5 / 400; label 14, 12.5, 11.5 / 500. Tracking tightens with size, small text stays open. Sentence case everywhere: no all-caps labels, no letter-spaced eyebrows.

## Spacing, radius, elevation, motion

- 4pt grid: 4, 8, 12, 16, 24, 32. Page padding 16 (phone) / 28 (desktop).
- Radii: 6 (badges), 8 (controls), 12 (cards), 16 (dialogs and sheets). Nothing rounder except pills such as the phone bottom bar.
- Elevation: cards are flat with a hairline. Only floating things (menus, dialogs, the bottom bar, the centre action button) get one soft two-layer shadow (`elevation()`).
- Motion: 140ms (hover, press), 220ms (state change), 420ms (bars/counters). Pages fade only; no staggered slide-ins, no hover scaling. Interactive cards darken their shadow on hover and sink 1px on press. The only looping motion is the pulse on live/online dots.
- Touch targets are at least 44px (buttons 44, compact 36 only on desktop toolbars; icon buttons 44; list rows 56).

## Component layer (`lib/ui/kit.dart`, `lib/ui/widgets.dart`)

`AppButton` (primary, secondary, outline, ghost, destructive; loading state), `AppCard` and `RowGroup`/`AppRow` (list-as-table), `AppField` (label above input, mono option), `AppBadge` and `StatusChip`, `AppTabs` (pill tabs on a muted track), `showAppDialog` (dialog on wide screens, bottom sheet on phones; `confirm` and `prompt` are built on it), `StatCard`, `EmptyState`, `Skeleton`, `toast` (ink pill with status icon), `IconTile`, `SectionTitle`, `PageHeader`, `MiniBar`. The Material theme (buttons, inputs, tabs, dialogs, switches, chips, menus) is mapped to the same tokens, so any stock widget used in a screen already matches.

## Roles and navigation

| Role | Sees | Can do | Navigation |
|---|---|---|---|
| Admin | every PC | everything, plus labs, users, updates, audit | Lab Monitor, Labs, Analytics, Requests, Device mode, Catalog, Blocklist, Users, Updates, Audit, Settings |
| Operator | every PC | control, files, apps, requests | as Admin without the admin group |
| Viewer | every PC | watch only (no control tabs) | Lab Monitor, Labs (read only), Analytics, Settings |
| Client | only PCs assigned to them | connect to and control their own PCs | My PCs, Settings |

The server enforces this (REST and WebSocket); the UI only hides what a role cannot use. Roles are re-read from the database on every request, so a change applies immediately.

## Charts (`lib/ui/analytics_page.dart`)

`fl_chart` with one categorical palette (`chartColors`): teal, blue, amber, violet, rose, slate. Line/area for online over time, bars for hours per day and sessions/alerts, donuts for labs, fleet, session modes and requests, horizontal bars for top apps and commands. Axes use integer intervals, tooltips show exact values, and hours below one are shown as minutes (`hoursText`). Ranges 24h / 7d / 30d; the Server tab is admin only.

## Labs

`lib/ui/labs_page.dart`: one tab per lab, a rows x seats grid, drag a PC onto a seat (long-press on touch) or tap a seat to pick a PC. Dropping on an occupied seat swaps. Admins create, rename, resize and delete labs; others see it read-only.

## Updates

The Windows app checks `downloads/manifest.json` (every 3 h and on the server's `app_update` WebSocket event). A newer build shows `UpdateBanner` and a dialog; "Update now" downloads the installer, verifies its sha256 and runs Inno Setup silently, which relaunches the app. Lab agents are updated by the server (`AgentAutoUpdater`) when idle. Release with `tools/release.sh` (bumps version via `tools/bump-version.py`, builds, optionally deploys).

## Layout

- Desktop (>= 900px): fixed sidebar (272px with wordmark at >= 1180px, 80px icon rail otherwise), grouped Monitor / Manage / Admin, selected item = muted fill + hairline + teal icon. Content scrolls independently.
- Phone: top bar with the mark and page title, floating notched bottom bar (unchanged behaviour: Lab Monitor, Requests, More + centre action), "More" opens a sheet.
- Content widths: forms 400px, dialogs 420-440px, seat tiles 232px.

## Regenerating the icon set

The PNGs are rendered from the same geometry as `BrandMark` (viewBox 100: tile r=24, dots r=6 at 28/50/72, node r=8.5 at 72,28 with ring r=16). The SVG source is `controller-app/assets/brand/mark.svg`.
