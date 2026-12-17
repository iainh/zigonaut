# Changelog

All notable changes to Zigonaut will be documented in this file.

## [0.14.0] - 2026-12-17

### Added

- A Linux frontend drawn with wstk, the WayStep Toolkit, used instead of
  GTK when running under WayStep in builds with `-Dwaystep`. It has tabs, selection,
  clipboard, mouse reporting, Kitty images, font zoom, a context menu and a
  Preferences window; `ZIGONAUT_UI=gtk` keeps GTK.
- A terminal context menu on Linux with Copy, Paste, the window's tabs and the
  main menu, opened by right-click, the Menu key or Shift+F10.
- A **Use window manager title bar** setting on Linux for compositors that draw
  their own window frames.
- Windows-style selection on Linux: double, triple and quadruple clicks select
  words, quoted text and lines, drags scroll history, and releasing a selection
  copies it with a brief flash.
- Pasting shell-quoted paths for files dropped on a Linux terminal.
- Bell and desktop notifications, OSC 22 pointer shapes, program status on
  tabs, progress on the launcher icon and activity marks on background tabs on
  Linux.
- Keyboard link hints (Ctrl+Shift+U), an output command for Ctrl+Shift+G, and a
  confirmation before closing Linux terminals that are running a job.
- Duplicate Tab on Linux; splits and duplicated tabs start in the pane's
  reported directory.
- Linux appearance settings matching Windows and macOS: every bundled theme,
  75% line height, font weights, palette overrides, separate horizontal and
  vertical padding, centred content, padding colour extension, per-pane
  background tints and background opacity.
- Rearranging Linux panes by dragging them within a tab.
- Ctrl+Insert, Ctrl+Tab, Ctrl+Shift+Tab and Ctrl+1 to Ctrl+9 shortcuts on Linux.

### Changed

- Updated source builds to Zig 0.17.1.
- Linux windows can be dragged from anywhere on the header.
- Linux panes close when their shell exits successfully, and tabs are titled by
  the foreground process unless the program sets a title.

### Fixed

- Released synchronized-output frames that a program never ends on Linux,
  which left the pane frozen.
- Drew Kitty images sent as raw RGB (`f=24`), such as the inline images Amp
  shows, which every frontend left blank.
- Drew Box Drawing and Block Elements on Linux as exact cell fractions instead
  of font glyphs, which left seams between rows and stepped scrollbars such as
  Amp's.

## [0.13.0] - 2026-11-22

### Added

- WSL directory inheritance on Windows: splits and duplicated tabs start in the
  source pane's OSC 7 reported Linux directory, while new tabs stay independent.
- An opt-in **Start WSL in Linux home** profile setting
  (`profiles.wslHomeFallback`) for profiles without a working directory.

### Changed

- Updated libghostty to the stable libghostty-vt 1.0.1 release (Ghostty 1.4)
  and source builds to Zig 0.17.0.
- Built macOS releases with the macOS 27 SDK so windows adopt the macOS 27
  window controls, keeping macOS 15 as the minimum version.

### Fixed

- Stopped the Windows settings window crashing when closed while a field had
  focus, after settings that rebuild panes, or while it was inactive.
- Returned keyboard focus to the terminal after closing Windows settings.

## [0.12.1] - 2026-10-22

### Changed

- Reused unchanged Kitty image pixels across snapshot updates on all platforms.
- Reduced Linux text-layout allocations and reused retained pixels when
  scrolling, repainting only exposed or changed rows.
- Cached macOS theme palettes and retained text placements and decorations by
  row. Reused rendering scratch buffers and uploaded shaped text directly to Metal.
- Reused Windows box-drawing mask storage and cached link-hint and IME preedit
  text layouts.
- Animated the Windows working-status indicator using a native progress ring.

## [0.12.0] - 2026-10-20

### Added

- An initial native Linux frontend using GTK 4 and libadwaita, with tabs,
  split panes, independent PTYs, scrollback search, prompt navigation, and
  automatic Bash, Zsh, and fish shell integration.
- Persistent Linux settings and terminal profiles, live preference updates,
  native new-window and command-output copy actions, terminal mouse reporting,
  Ctrl-click links, and Kitty image rendering.
- Fractional scrolling on Windows, macOS, and Linux, reusing retained content
  while preserving native momentum and aligning input with the scrolled display.

### Changed

- Reduced rendering allocations and repeated work by sharing text-run,
  background, underline, search-highlight, link, and image preparation in Zig.
- Retained packed macOS render rows without per-cell Swift strings and shared
  pane layout, selection geometry, and accessibility layout work with Zig.
- Updated libghostty to the latest compatible revision.
- Established Debian 13 or equivalent libraries as the Linux build baseline.

### Fixed

- Kept scrolled viewports valid when increasing terminal height.
- Restored Windows tab close glyphs on hover and keyboard focus, and deferred
  status-glyph templates until native tab items are ready.

## [0.11.0] - 2026-10-16

### Added

- Opt-in notifications for commands lasting at least five seconds that finish in
  an unfocused pane, using OSC 133 shell integration.
- Native program-status indicators from OSC 7501 reports, shown as macOS pane
  badges and monochrome Windows tab glyphs. Windows glyphs share the close-button
  slot and switch to the close icon on hover or keyboard focus.
- Native mouse pointer shapes requested by terminal applications through OSC 22
  on Windows and macOS, including updates while the pointer is stationary.

### Changed

- Updated libghostty to the latest compatible revision.

### Fixed

- Captured complete synchronized-output frames so Windows and macOS retain a
  consistent display until output is released or the watchdog expires.
- Restored fallback terminal titles after a full terminal reset without clearing
  titles on a soft reset.
- Improved Windows screen and cursor alignment when growing the terminal by
  disabling ConPTY resize scrollback pulling while retaining local scrollback
  and ordinary column reflow.

## [0.10.0] - 2026-09-27

### Added

- A visual macOS theme picker with live palette previews.
- Nine light and dark terminal themes inspired by the macOS settings design.

### Changed

- Refined the macOS appearance settings and separated its toolbar items for a
  clearer native layout.
- Increased the vibrancy of the new terminal palettes while preserving their
  lightness and neutral colours.
- Updated libghostty to the latest compatible revision.

### Fixed

- Improved text decorations on Windows and macOS, including smoother, more
  visible curly underlines.
- Kept macOS settings labels visible inside their tabs.
- Adapted terminal clipboard-write replies to libghostty's asynchronous callback.

## [0.9.0] - 2026-09-08

### Added

- Keyboard scrollback navigation on Windows and macOS, including compact Mac
  keyboard equivalents.
- Adjustable terminal line height from 75% to 200% in the native settings.
- Liquid Glass app icons for macOS, with a distinct weathered variant for debug
  builds.

### Changed

- Compressed idle macOS scrollback history in bounded background passes to reduce
  memory use without interrupting active terminals.
- Added compatibility with the Xcode 27 SDK and refined macOS app icon rendering.

### Fixed

- Advertised true-colour support reliably to child shells on Windows and macOS.
- Rendered Kitty virtual image placements used by inline terminal images.
- Used native macOS settings tabs and restored debug icon compilation with Xcode
  26.

## [0.8.0] - 2026-08-24

### Added

- Automatic shell integration for PowerShell, zsh, Bash, and fish, including
  command-boundary reporting and terminal focus and visibility updates.
- Keyboard link hints, Windows terminal bell handling, and unread-output markers
  for inactive macOS tabs.
- Native macOS pane drag reorganization, command-link hover feedback, and a
  redesigned settings window.
- Configurable intense-text rendering and explicit cell opacity, plus Ottosson
  light and dark themes and symbol-font fallback.
- Windows keyboard shortcut documentation and dormant key-to-present latency
  tracing.

### Changed

- Moved macOS text and image compositing to Metal and retained scenes while
  scrolling to reduce rendering work.
- Improved search and selection semantics with incremental macOS scanning,
  incomplete-result counts, rounded highlights and selections, and copied-selection
  feedback.
- Improved pane navigation and layout controls, made new tabs visible immediately,
  and honoured Windows wheel scrolling preferences.
- Coalesced Windows cell background fills and updated libghostty.

### Fixed

- Closed panes when their shells exit and revealed new terminal input after
  scrolling.
- Preserved macOS search focus and native title bars, forwarded control-character
  keys, and reliably discovered bundled themes.
- Suppressed synchronized output correctly on macOS and shared its watchdog across
  hosts.
- Hardened terminal, rendering, and layout boundaries against invalid pointers,
  allocation sizes, child indexes, and link lookups.

## [0.7.2] - 2026-08-12

### Added

- Dormant Windows scroll-pipeline ETW instrumentation and WPR capture tooling for
  correlating input, rendering, frame waits, presentation, and GPU activity.

### Fixed

- Prevented burst/pause scrolling stalls on Windows by reshaping native fallback
  glyph runs instead of replaying cached runs that Direct2D could reject during
  sustained rendering.

## [0.7.1] - 2026-08-12

### Added

- A staged entrance animation for newly created Windows tabs.

### Changed

- Refined Windows tab and pane drag handles and replaced native drag-and-drop with
  pointer-driven interactions for more reliable behavior in the custom title bar.

### Fixed

- Preserved stable tab insertion targets during drag operations and safely canceled
  interrupted tab and pane drags.
- Corrected pane drag label encoding.

## [0.7.0] - 2026-08-11

### Added

- Drag-and-drop reordering for Windows tabs and panes, with Fluent visual feedback
  for available drop targets and the active destination.

### Changed

- Rendered box-drawing and block-element characters procedurally on Windows and
  macOS for consistent joins and cell coverage across fonts.
- Cached Windows pseudographic masks and reused row-ordering storage to reduce
  per-frame rendering work.

### Fixed

- Preserved macOS pseudographic masks across narrow and wide cell spans and
  corrected mask polarity so foreground strokes render instead of backgrounds.
- Encoded macOS arrow and function keys as terminal input instead of forwarding
  AppKit's private-use Unicode characters.

## [0.6.1] - 2026-08-10

### Fixed

- Suspended Windows rendering while panes, windows, displays, or desktop sessions
  are unavailable, preventing sustained CPU use after RDP disconnects and display
  sleep without reintroducing recurring compositor wakeups.
- Restored terminal keyboard focus and immediate rendering after tab switches, so
  returning to an older tab reliably displays and accepts input.

## [0.6.0] - 2026-08-10

### Added

- A native macOS terminal client with tabs, split panes, native settings, rich
  selection, Kitty graphics, OSC 133 workflows, directional pane focus, workspace
  restoration, notifications, Dock progress, and expanded accessibility.
- macOS validation and release packaging alongside the existing Windows builds.
- Production-paced DirectComposition benchmarks for comparing Windows glyph
  submission backends under real frame presentation.

### Changed

- Separated the shared terminal kernel from the Windows and macOS hosts and added
  platform-specific build and test boundaries.
- Added retained Metal rendering, changed-row updates, row-local render reuse, and
  cached Kitty image payloads to reduce macOS rendering work.
- Reused Windows glyph submission scratch storage, reducing paced D3D11 instancing
  below one millisecond in the benchmark workload.
- Updated libghostty and made the supported Zig version an explicit build
  requirement.
- Consolidated CI validation, pinned external actions, and cancelled superseded
  workflow runs.

### Fixed

- Prevented unattended Windows rendering hangs by bounding presentation retries,
  recovering dropped frame-wait completions, and backing off stalled teardown.
- Made Windows session shutdown more robust after PTY failures and partial pane
  detach, while bounding clipboard, command-worker, scrollback, and search-cache
  resource use.
- Corrected macOS title-bar appearance, natural scrolling, resize anchoring,
  box-drawing joins, shell startup directories, and theme tint lightness.

## [0.5.0] - 2026-08-05

### Added

- Configurable horizontal and vertical terminal padding.
- End-to-end ConPTY throughput and native DirectWrite rendering benchmarks.

### Changed

- Moved glyph rendering to a GPU-instanced atlas and retained terminal scene,
  substantially reducing CPU submission work during drawing and scrolling.
- Pipelined terminal snapshot preparation with frame presentation to reduce UI-thread
  rendering work and improve responsiveness under sustained output.
- Made ConPTY reads and writes ordered, cancellable, and bounded during shutdown.
- Improved the terminal find experience and adopted Ghostty's semantic terminal
  effects.

### Fixed

- Synchronized rendering during terminal resize and retried transient layout failures.
- Prevented stale frames from starving newer renders.
- Corrected enhanced-keyboard punctuation and AltGr key-release handling.
- Prevented settings text mojibake and dark-theme startup flicker.
- Ensured closing the final window terminates the application completely.

## [0.4.1] - 2026-08-01

### Changed

- Improved terminal throughput and responsiveness by batching PTY output, pacing
  rendering with the compositor, and yielding parsing to waiting renders.
- Reduced rendering overhead with row-batched DirectWrite drawing, reused glyph-run
  buffers, and cached Kitty image bitmaps.
- Updated the libghostty dependency.

### Fixed

- Corrected initial tab rendering.

## [0.4.0] - 2026-08-01

### Added

- Native Fluent settings for appearance, terminal behavior, profiles, advanced
  options, and application information, with live previews and updates.
- Configurable initial terminal dimensions, scrollback length, per-profile working
  directories, and normal and intense font weights.
- Windows Terminal-compatible `new-tab` and `split-pane` startup actions, including
  profile, working-directory, split-direction, and chained-action options.
- Explorer integration for opening folders in Zigonaut and a shortcut to Windows'
  default-terminal settings.
- Bundled Fluent Dark and Fluent Light themes, plus theme and palette selectors.
- A native terminal context menu and WinUI find control.
- Windows UI Automation access to terminal text, selections, ranges, and scrolling.
- Inactive-tab activity indicators, tab reordering, middle-click close, tab
  duplication, bulk close commands, and numbered tab shortcuts.
- Safe restoration of window position, size, and maximized state.
- Per-user MSI installers for x64 and ARM64 releases, alongside portable archives.

### Changed

- Replaced the line-oriented `%APPDATA%\spiralpoint\zigonaut\zigonaut.conf` with a
  versioned JSON configuration at
  `%APPDATA%\spiralpoint\zigonaut\zigonaut.json`. The old file is not imported;
  existing users must recreate their settings in the new settings window or JSON
  file.
- Configuration validation now rejects invalid versions, ranges, profile names,
  profile commands, default-profile references, colors, and Windows strings.
- New configurations prefer PowerShell 7 when available. Failed profile launches
  now offer profile settings or fall back to a configured Command Prompt profile.
- Random tab colors now appear in tab headers, remain distinct across open tabs,
  and produce suitable tints for both light and dark themes.
- Closing a window now asks for confirmation only when it contains multiple tabs.
- Updated the title bar, tabs, menus, terminal controls, settings, and About
  experience to follow Fluent 2 conventions.
- Updated source builds to Zig 0.16.0, added Visual Studio 2026 toolset support,
  and use the installed Windows SDK instead of a pinned SDK version.
- Portable packages now include only the OpenConsole components matching their
  target architecture.

### Fixed

- Live theme changes now refresh existing terminal cells and changed theme files.
- Randomized session backgrounds remain stable across settings and theme reloads,
  and render correctly with light themes.
- Terminal resize notifications are processed more responsively.
- Resource discovery now supports long executable and installation paths.
- Profile editing handles WinUI line endings correctly.
- Corrected new-tab button sizing and kept tab interactions working while dragging
  the window or reordering tabs.
- Corrected application icon spacing across Windows icon sizes.

## [0.3.0] - 2026-07-28

### Added

- Direct Kitty graphics protocol rendering for inline PNG images.
- Native IME composition and forwarding of terminal-generated responses to ConPTY.
- Synchronized terminal output and guarded terminal clipboard writes.
- Live terminal working-directory tracking and configurable actions that receive
  command output.

### Changed

- Split panes now preserve model-owned ratios while snapping dividers and minimum
  sizes to terminal cells.
- New terminals open in the user's home directory, and the viewport returns to the
  current input when appropriate.
- Reduced rendering, layout, search, notification, launch-metadata, and snapshot
  overhead through reuse, coalescing, compact storage, and fewer intermediate copies.

### Fixed

- Bundled the matching side-by-side ConPTY components to prevent resize corruption.
- Corrected styled soft-wrap rendering and stale incremental snapshots during reflow.
- Fixed terminal rendering, WinUI bridge builds, and ARM64 C-import collisions.

## [0.1.0] - 2026-07-25

### Added

- Native WinUI 3 terminal shell for Windows on x64 and ARM64.
- Native split terminal panes with directional keyboard focus, pane close, and
  mouse-resizable dividers.
- Configuration-defined ConPTY profiles with user-selected names, commands, ordering,
  shell quoting behavior, and default profile.
- Tabbed terminal sessions with shell-provided titles, keyboard shortcuts, a
  new-tab profile menu, and automatic cleanup when shells exit.
- Direct2D and DirectWrite rendering with Unicode shaping, system font fallback,
  terminal text styles, color glyphs, and fixed-grid cursor geometry.
- Configurable fonts, themes, palettes, padding, opacity, backdrop, working
  directory, default shell, and per-tab background randomization.
- Selection and copy-on-select, bracketed paste, shell-aware file drops,
  clickable links, live scrollback search, and an overlay scrollbar.
- OSC 133 command navigation and output copying, OSC 9/777 desktop
  notifications, and OSC 9;4 taskbar progress reporting.
- Mouse reporting, physical key handling, mode-aware key encoding, font zoom,
  per-monitor DPI awareness, system text rendering settings, and high-contrast
  support.

### Performance and reliability

- Event-driven refreshes, rendering outside the terminal state lock, reused
  DirectWrite row work, bounded output lock latency, and accelerated scrollback
  search.
- Automated tests, a terminal performance benchmark, and Windows x64 and ARM64
  CI and release packaging.

[0.10.0]: https://github.com/iainh/zigonaut/releases/tag/v0.10.0
[0.9.0]: https://github.com/iainh/zigonaut/releases/tag/v0.9.0
[0.8.0]: https://github.com/iainh/zigonaut/releases/tag/v0.8.0
[0.7.2]: https://github.com/iainh/zigonaut/releases/tag/v0.7.2
[0.7.1]: https://github.com/iainh/zigonaut/releases/tag/v0.7.1
[0.7.0]: https://github.com/iainh/zigonaut/releases/tag/v0.7.0
[0.6.1]: https://github.com/iainh/zigonaut/releases/tag/v0.6.1
[0.6.0]: https://github.com/iainh/zigonaut/releases/tag/v0.6.0
[0.5.0]: https://github.com/iainh/zigonaut/releases/tag/v0.5.0
[0.4.1]: https://github.com/iainh/zigonaut/releases/tag/v0.4.1
[0.4.0]: https://github.com/iainh/zigonaut/releases/tag/v0.4.0
[0.3.0]: https://github.com/iainh/zigonaut/releases/tag/v0.3.0
[0.1.0]: https://github.com/iainh/zigonaut/releases/tag/v0.1.0
