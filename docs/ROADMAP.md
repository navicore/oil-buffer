# Roadmap

## Current state

The standalone local-filesystem core is implemented: ordinary buffer edits,
create/delete/rename, cross-buffer copy/move, nested creation, cyclic renames,
symlink-safe operations, confirmation, validation, and failure recovery.
The suite currently has 35 ERT tests; the latest local run had 29 passes and 6
Evil-only skips, with no failures.

TRAMP, previews, icons, editable symlink creation/retargeting, and startup
directory takeover are not implemented. There are no source TODO markers.

## Known next steps

The open [grease.el discussion](https://github.com/navicore/oil-buffer/issues/1)
motivates the following agreed sequence. These features are planned, not present:

1. Add symlink metadata/display and preserve relative-link referents across
   directories without weakening existing race and failure checks.
2. Add Nerd Font icons, richer faces, clean-only sorting, selection restoration,
   and duplicate/copy/cut/paste conveniences while retaining current ID semantics.
   Icons are committed gap scope; missing `nerd-icons` or font support must fall
   back to plain text without affecting loading, rendering, or saving.
3. Add toggle/project-root navigation, return locations, independent split and
   window management, and portable external opening without global advice.
4. Add read-only previews, then writable previews backed by real file-visiting
   buffers and normal Emacs save behavior.
5. Add optional zoxide directory travel using `completing-read`.
6. Consider opt-in confirmation skipping only after transaction coverage grows;
   confirmation remains the default.

Each feature should have focused public scope and independently authored tests.
Behavioral inspiration may be acknowledged, but no unlicensed grease.el code or
tests are to be copied. No generic plugin loader is planned.
