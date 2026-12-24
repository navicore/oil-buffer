# oil-buffer — editable filesystem buffers

Status: standalone core implemented; naviscripts integration pending.

## Intent

Create a standalone GPL-3.0-or-later Emacs package that presents a directory as
an ordinarily editable buffer and applies edits as a validated filesystem plan.
Recreate oil.nvim's core workflow without personal-configuration dependencies.

## Constraints

- Use built-in Emacs 31.1 facilities for local filesystems. The package is
  Evil-agnostic; naviscripts supplies personal Evil bindings.
- Core scope includes create, delete, rename, cross-buffer copy/move, nested
  creation, and cyclic renames. TRAMP adapters, previews, icons, symlink
  creation/retargeting, and startup takeover are out of scope.
- Initially confirm every save. Cancellation or failure performs no further
  mutations and preserves dirty edits. Never claim filesystem application is
  atomic; stop at the first error and report completed operations.
- Manipulate symlinks themselves, never recursively modify their targets.
- Use Emacs file primitives, never VCS commands. Leave Neovim unchanged.
- Implement independently from oil.nvim's documented behavior; no Grease
  dependency, vendored code, or derived implementation.

## Approach

Render stable session IDs as hidden text properties so ordinary editing and
kill/yank preserve identity. Diff desired lines against committed snapshots,
validate the complete multi-buffer plan before confirmation, then isolate all
mutation in one executor. Successful application establishes a new clean
snapshot; failure leaves the affected buffers dirty.

## Structure

```text
oil-buffer/                     STANDALONE PACKAGE REPOSITORY
  oil-buffer.el                 Mode, rendering, commands, confirmation UI
  oil-buffer-model.el           Identities, snapshots, diffs, validated plans
  oil-buffer-fs.el              Isolated filesystem plan executor
  test/oil-buffer-test.el       ERT tests using temporary directories
  README.md                     Installation and user-facing documentation
  LICENSE                       GPL-3.0-or-later
```

```text
naviscripts/                    PERSONAL INTEGRATION ONLY
  emacs/init.el                 Require package; configure ,d, "-", and Evil keys
  oil-buffer-version            Pin a concrete package release
  bin/oil-buffer-install.sh     Install the pinned release user-locally
  install.sh                    Deploy configuration and invoke installer
```

Public package interface:

```elisp
(oil-buffer-open &optional directory)
(oil-buffer-save)
(oil-buffer-up-directory)
(oil-buffer-refresh)
(oil-buffer-toggle-hidden)
(oil-buffer-mode)
```

`oil-buffer-open` defaults to the current file's directory, falling back to
`default-directory`, and selects the originating file where applicable.

Data shapes:

```text
entry :=
  (:id INTEGER
   :path ABSOLUTE-PATH
   :kind file | directory | symlink
   :identity DEVICE-AND-INODE)

buffer-state :=
  (:root DIRECTORY
   :baseline SNAPSHOT
   :dirty BOOLEAN)

operation :=
  (:op create | copy | move | delete
   :source ABSOLUTE-PATH-OR-NIL
   :target ABSOLUTE-PATH-OR-NIL
   :kind file | directory | symlink)

plan :=
  (:operations ORDERED-LIST
   :preconditions LIST)
```

IDs are session-unique. New line without an ID means create; changed path means
rename/move; duplicated ID with the original retained means copy; an ID removed
from every participating buffer means delete. Sources must come from the
registry. Typed destinations must remain beneath the target root: reject
absolute paths, `..` escapes, malformed lines, collisions, and unexpected
existing destinations before mutation.

```text
clean → dirty → validating → confirming → applying → clean
                    ↑            │          │
                    └────────────┴── failure/cancel leaves dirty
```

## Domain Events

- **Open:** snapshot and render a directory; no filesystem changes.
- **Edit:** change desired buffer state only; disk remains untouched.
- **Save:** combine participating buffers, validate, confirm, apply, and rerender
  clean on success. Cancel or failure preserves all staged edits.
- **Refresh/quit:** reload committed state only after discarding dirty edits is
  explicitly confirmed.

## Checkpoints

- ERT covers identity semantics, plan ordering, nested creation, cross-buffer
  copy/move, cycles, collisions, malformed paths, and cancellation.
- Temporary-directory integration tests cover recursive directories, symlinks,
  external destination changes, execution failure, and temporary-name cleanup.
- Byte compilation and ERT pass on Emacs 31.1 on Linux and macOS.
- Manual naviscripts checks cover `,d`, `-`, `RET`, hidden-file toggling, Evil
  editing/yank/paste, and `:w`; failed saves remain dirty.
- The pinned installer is reproducible and later Emacs startups need no network.
