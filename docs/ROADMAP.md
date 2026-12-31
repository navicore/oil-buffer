# Roadmap

## Current state

The standalone local-filesystem core is implemented: ordinary buffer edits,
create/delete/rename, cross-buffer copy/move, nested creation, cyclic renames,
symlink-safe operations, confirmation, validation, and failure recovery.
Pull requests run the ERT suite on Linux and macOS, with and without Evil.

TRAMP, previews, icons, editable symlink creation/retargeting, and startup
directory takeover are not implemented. There are no source TODO markers.

## Known next steps

Ideas from the [grease.el discussion](https://github.com/navicore/oil-buffer/issues/1),
in the rough order we expect to build them. None of these exist yet.

1. Add symlink metadata/display and preserve relative-link referents across
   directories without weakening existing race and failure checks.
2. Add Nerd Font icons, richer faces, clean-only sorting, selection restoration,
   and duplicate/copy/cut/paste conveniences while retaining current ID semantics.
   Without `nerd-icons` or a Nerd Font, everything should still work in plain
   text.
3. Add toggle/project-root navigation, return locations, independent split and
   window management, and portable external opening without global advice.
4. Add read-only previews, then writable previews backed by real file-visiting
   buffers and normal Emacs save behavior.
5. Add optional zoxide directory travel using `completing-read`.
6. Consider opt-in confirmation skipping only after transaction coverage grows;
   confirmation remains the default.

Keep each feature small, with its own tests. grease.el has no license file, so
please write code and tests from scratch rather than copying them over, and
credit grease.el where it inspired a feature. There are no plans for a plugin
system.
