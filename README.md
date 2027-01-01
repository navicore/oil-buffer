# oil-buffer

Edit a directory as an ordinary Emacs buffer, then apply the staged filesystem
changes with `save-buffer`. Both [oil.nvim](https://github.com/stevearc/oil.nvim)
and [grease.el](https://github.com/mwac-dev/grease.el) inspire the project and
inform its direction. Implemented independently in Emacs Lisp.

**This package makes real, permanent filesystem changes.** Every save currently
requires confirmation. Test it in a scratch directory before daily use.

## Requirements and installation

Emacs 31.1 or later. There are no runtime package dependencies and no Evil
dependency.

```elisp
(add-to-list 'load-path "/path/to/oil-buffer")
(require 'oil-buffer)
```

Use `M-x oil-buffer-open` to open the current file's directory (or
`default-directory`). With `C-u`, it prompts for a directory. The originating
file is selected when possible.

## Editing

| Desired change | Buffer edit |
| --- | --- |
| Rename | Edit the visible filename |
| Delete | Delete its whole line |
| Create a file | Add a line containing its name |
| Create a directory | Add a trailing `/` |
| Create nested entries | Use a relative path such as `dir/child.txt` |
| Copy | Yank a line and paste it at another destination |
| Move | Cut a line and paste it at another destination |

Copying or moving between directories uses separate oil buffers. Save from any
dirty oil buffer to validate and apply all dirty oil buffers together. When
duplicating within one directory, rename the pasted line before saving.

The top `..` row opens the parent directory. It is a navigation row only and
is never included in a save plan. Opening a directory that already has an oil
buffer switches to that buffer, including through a symlink alias, without
discarding staged edits.

New entries must be saved before they can be visited. Likewise, save a rename
before visiting that entry. File-visiting buffers follow successful renames,
including files inside renamed directories, without changing their contents or
modified state. Hidden identity tokens are intentionally concealed; use normal
text editing without making them visible or editing them.

## Default commands

| Key | Command |
| --- | --- |
| `RET` | Visit the committed entry, or the parent when on `..` |
| `C-j` | Insert a new editable line |
| `C-c ^` | Open the parent directory |
| `C-c C-s`, `C-c C-c`, `:w` | Confirm and save staged changes |
| `C-c C-r` | Refresh, confirming before discarding edits |
| `C-c .` | Toggle dotfiles in a clean buffer |
| `C-c C-q` | Quit, confirming before discarding edits |

For Evil, printable editing keys remain unbound by the package. Personal normal
state bindings can provide the oil-style workflow:

```elisp
(with-eval-after-load 'evil
  (evil-define-key 'normal oil-buffer-mode-map
    "-" #'oil-buffer-up-directory
    "q" #'oil-buffer-quit
    "gr" #'oil-buffer-refresh
    "g." #'oil-buffer-toggle-hidden))
```

## Safety and current limits

- Every create, copy, move, and delete appears with absolute paths in a
  scrollable plan buffer before a short yes/no confirmation. Cancelling
  preserves staged edits and does not touch disk.
- Copy, move, and delete sources are checked by device/inode; unchanged rows
  do not block saves. Unexpected destinations are rejected, and typed paths
  may not escape through `..`, absolute names, or existing parent symlinks.
- Case-only renames work on case-insensitive filesystems by comparing source
  and destination device/inode identity. Different existing files are still
  rejected.
- File creation is exclusive: a file produced by an earlier operation or
  another process is never overwritten.
- Deletion is permanent, including recursive directory deletion. The package
  does not use a trash folder or VCS commands.
- Application is **not atomic**. Execution stops at the first error and leaves
  completed operations in place. Unfinished renames are restored when possible;
  any temporary paths that cannot be restored are reported along with the
  failed and completed operations. Buffers remain dirty.
- Edits beneath a directory being copied, moved, or deleted must be saved
  separately.
- Symlinks are copied, moved, and deleted without following their targets.
  Copies preserve raw link text; relative targets are **not** rebased.
- Only local filesystems are supported. TRAMP, previews, icons, symlink
  creation/retargeting, and startup directory takeover are out of scope.
- Entries whose filenames contain newlines are omitted with a message and
  excluded from save plans.
- Hidden-file visibility can only be toggled in a clean buffer.
- Buffer undo is cleared after a successful save; filesystem changes have no
  automatic undo.

## Tests

The suite uses temporary directories only. If Evil is on `load-path`, it also
runs the Evil `:w` integration test; otherwise that test is skipped.

```sh
emacs --batch --quick -L . -L test \
  -l test/oil-buffer-test.el -f ert-run-tests-batch-and-exit
```

## License

GPL-3.0-or-later. See `LICENSE`.
