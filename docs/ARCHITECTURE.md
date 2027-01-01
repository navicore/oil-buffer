# oil-buffer Architecture

This arc42 document describes the implemented system, not planned features.

## 1. Introduction and Goals

oil-buffer is a standalone Emacs package that presents a local directory as an
ordinarily editable buffer. Saving translates the edited listing into filesystem
create, copy, move, and delete operations.

Essential behavior:

- Create files and directories, including nested paths.
- Rename, delete, copy, and move entries through normal text editing and kill/yank.
- Coordinate edits across multiple directory buffers, including cyclic renames.
- Preserve symlinks as filesystem entries rather than operating on their targets.
- Visit entries, open parent directories, refresh, and toggle dotfiles.

The primary quality goal is **safe, inspectable mutation**: validate the complete
plan, show absolute paths, require confirmation, and preserve staged edits when
saving is cancelled or fails. Secondary goals are ordinary Emacs editing behavior,
a dependency-free core, and clear recovery information after partial failure.

## 2. Architecture Constraints

- Emacs 31.1 or later and lexical-binding Emacs Lisp are required. The core uses
  built-in facilities only; Evil is optional.
- Only local directories are supported. Remote roots are explicitly rejected.
- Filesystem changes use Emacs file primitives, never VCS commands. Deletion is
  permanent; there is no trash integration or automatic filesystem undo.
- Every save currently requires confirmation. Application is not atomic.
- Ordinary edits must not touch disk. Cancellation and failure leave buffers dirty.
- Editable symlink creation/retargeting, TRAMP, previews, icons, and startup
  directory takeover are not implemented.
- The package is GPL-3.0-or-later and independently implemented. It has no
  oil.nvim or grease.el runtime/code dependency.

## 3. Context and Scope

oil-buffer runs entirely inside one Emacs process.

```text
User / editing commands
          |
          v
  oil-buffer buffers ---- optional Evil integration
          |
          v
  snapshot -> validated plan -> executor
                                  |
                                  v
                         Local operating-system filesystem
```

Inside the boundary are directory rendering, hidden identity tokens, session
identity registration, desired-state parsing, plan construction and validation,
confirmation, execution, and buffer refresh. Outside are the local filesystem,
Emacs commands such as `find-file`, and optional Evil entry points.

There are no network services, background workers, persistent databases, or
TRAMP adapters. oil.nvim supplies behavioral inspiration only; personal
naviscripts configuration is downstream and is not required by the package.

## 4. Solution Strategy

The central choice is to treat buffer text as **desired state**, not as a sequence
of filesystem commands. A snapshot supplies committed identities; hidden session
IDs survive ordinary editing and yank operations. The model diffs desired rows
against baselines and validates one combined plan for all dirty oil buffers.

Architecture is deliberately split into three layers:

1. **UI/controller:** rendering, parsing, commands, confirmation, and buffer state.
2. **Model:** identity registration, snapshots, diffs, and plan validation without
   filesystem mutation.
3. **Executor:** the only layer permitted to mutate the filesystem.

Execution revalidates preconditions and moves relocation sources to temporary
siblings to break cycles. It deletes first, then applies copies, creates, and
moves in plan order while tracking each relocated source's current path.
Success rerenders committed state. Failure stops plan execution, restores
unfinished moves when possible, and retains staged text for correction or
recovery.

## 5. Building Block View

Files depend on each other in one direction only, from top to bottom:

```text
oil-buffer-evil.el     optional
        |
oil-buffer.el          mode, commands, saving
   |        |      |
  rows      |      |
   |        |      |
  view     plan    fs
   |        |      |
oil-buffer-model.el
```

`oil-buffer--` marks a name as private to the package, not to one file.

### `oil-buffer.el` — mode, commands, and saving

Owns `oil-buffer-mode`, its keymap, navigation, dirty-buffer discovery,
confirmation, save coordination, and post-save refresh. It integrates
`save-buffer` through buffer-local `write-contents-functions`.

### `oil-buffer-view.el` — the row format

Owns buffer-local state, faces, rendering, and row parsing. Drawing rows and
reading them back share one format, so they change together. Entries whose
filenames contain newlines cannot fit that format; they are omitted with a
message and excluded from the buffer's committed baseline.

### `oil-buffer-rows.el` — rows during editing

Keeps hidden IDs with their names: cursor constraints, whole-row cut and copy, and
the repair of changed rows after each command.

### `oil-buffer-model.el` — identities and snapshots

Owns the session ID counter, ID/path registries, root and destination validation,
snapshots, and source identity checks. It reads filesystem metadata but never
mutates entries.

### `oil-buffer-plan.el` — plans

Diffs desired rows against baselines and builds and validates one combined plan.
It reads filesystem metadata but never mutates entries.

### `oil-buffer-fs.el` — filesystem executor

Revalidates the plan immediately before mutation and provides all create, copy,
move, recursive delete, symlink, and temporary-path behavior. Recursive directory
copy dispatches on physical entry kind so symlinks are not dereferenced.

### `oil-buffer-evil.el` — optional Evil support

Installs Evil bindings and Ex commands in oil buffers. `oil-buffer.el` loads it
once Evil is loaded; no other file knows about Evil.

### `test/` — ERT regression suite

`oil-buffer-test.el` holds the tests, `oil-buffer-test-helpers.el` what they share.
Uses temporary directory trees, isolated oil buffers, deterministic confirmation
mocks, and injected executor failures. Evil tests run only when Evil is on
`load-path`.

### Domain entities and consistency boundaries

```text
entry        := (:id ID :path ABSOLUTE-PATH
                 :kind file | directory | symlink
                 :identity DEVICE-AND-INODE)
buffer-state := (:root DIRECTORY :baseline SNAPSHOT :dirty BOOLEAN)
plan         := (:operations ORDERED-OPERATIONS
                 :preconditions SOURCE-CONDITIONS
                 :vacated SOURCE-PATHS)
```

- The **session registry** maps session-unique IDs to committed source entries.
  An ID is reused for a path only when its device/inode identity is unchanged.
- Each **oil buffer** owns one root, its committed baseline, and desired text.
  A hidden token ties each committed row to an ID, and the row's name carries the
  same ID as a text property. Rows where the two disagree, and damaged or
  embedded tokens, are rejected rather than guessed at.
- The transient **plan** is the transaction aggregate root. Its consistency
  boundary is all dirty oil buffers, not just the buffer receiving `save`.
  Copied IDs may resolve through the registry to clean or closed source buffers.
- A new row creates; a changed path relocates; a duplicated retained ID copies;
  an ID absent from every participating desired state deletes.
- Destinations must remain below their roots, may not traverse escaping parent
  symlinks, and must be unique and unexpectedly unoccupied. Operations beneath a
  copied, moved, or deleted directory are rejected and must be saved separately.

## 6. Runtime View

### Open and edit

`oil-buffer-open` canonicalizes a local root and reuses an existing oil buffer
for the same directory, comparing directory identity so symlink aliases share
a buffer. Reopening preserves staged edits rather than refreshing them. For a
new root, it snapshots immediate entries and renders hidden IDs plus visible
names, omitting newline-containing filenames with a message. It selects the
originating file when applicable. Editing changes only
text and the buffer's dirty state.

### Combined save

1. Collect every live dirty oil buffer and parse its desired rows.
2. Build and validate the combined plan, including current identities for
   sources used by copy, move, and delete operations. Unchanged rows do not
   contribute source preconditions.
3. Display all operations with absolute paths in a temporary scrollable
   buffer, then require yes/no confirmation with a short prompt.
4. Revalidate sources and destinations in the executor.
5. Move relocation sources aside, delete first, then execute copies, creates,
   and moves in plan order so parent destinations precede nested paths.
6. On success, retarget file-visiting buffers from their original paths for
   completed moves, including files beneath moved directories, then rerender
   every surviving oil buffer clean and close buffers whose roots no longer
   exist. On failure, stop, restore unfinished moves when
   possible, identify the failed operation, list completed operations, report
   any unrecovered temporary paths, and leave staged buffers dirty.

### Cross-buffer copy or move

Yanked text carries its hidden ID. A source line retained elsewhere produces a
copy; removing it from its authoritative dirty source produces a move. A copied
ID from a clean or closed buffer remains a copy through the session registry.

### Refresh, hidden toggle, quit, and visit

Refresh and quit explicitly confirm before discarding dirty edits. Dotfile
visibility can change only in a clean buffer. Visiting an unsaved create or
rename is rejected; directories open in oil buffers, reusing an existing buffer
for the same directory, and files use `find-file`. The synthetic `..` row is
navigation-only and never enters a plan.

## 7. Deployment View

The runtime unit is the `oil-buffer*.el` files on an Emacs `load-path`. Requiring
`oil-buffer` loads the others, and `oil-buffer-evil.el` once Evil is loaded. There
is no build service, installer, package manager metadata beyond
`Package-Requires`, or runtime dependency installation in this repository.

The target is local Emacs 31.1+ on Linux and macOS. Tests run in batch Emacs with
temporary directories; pull requests run them on both systems, with and without
Evil.

## 8. Crosscutting Concepts

- **Errors:** `oil-buffer-error` covers model/validation failures;
  `oil-buffer-apply-error` adds the failed operation, completed operations,
  details, and temporary paths. Interactive misuse and cancellation use
  `user-error`.
- **Concurrency:** all operations are synchronous in one Emacs process. There is
  no filesystem locking; immediate pre-execution revalidation narrows but cannot
  eliminate external-change races.
- **Mutation discipline:** UI and model code may inspect but never mutate the
  filesystem. Tests inject failures at the executor boundary.
- **Path joining:** child names are joined with `file-name-concat`, never
  `expand-file-name`, which would turn an entry named `~` into a home directory.
- **Editing conventions:** rendering suppresses modification hooks. Invisibility
  is retained across yank, cursor motion avoids hidden prefixes, and parsing
  rejects malformed identity text. Because point rests between a row's token and
  its name, cuts and copies that span rows take whole rows, and after each
  command every changed row gets back the token its name belongs to.
- **Observability:** the plan buffer, confirmation, and echo-area messages are
  the user-facing diagnostics. There is no telemetry or persistent log.
- **Undo:** successful rendering clears buffer undo. Filesystem operations have
  no automatic undo.

## 9. Architecture Decisions

### ADR-001 — Standalone, independent, local-first package

**Rationale:** a small built-in-Emacs core avoids personal-configuration and
package coupling and makes filesystem behavior auditable. Initial icon/preview
exclusion was scope deferral to finish that core, not a permanent rejection.

**Rejected alternatives:** depending on, vendoring, or deriving from grease.el;
requiring Evil or naviscripts; using VCS commands for filesystem operations.

**Consequences:** no runtime dependencies or remote support; independent tests
and GPL-3.0-or-later distribution are required.

### ADR-002 — Hidden session IDs instead of filename/line identity

**Rationale:** names and line positions cannot distinguish rename, copy, move,
and deletion reliably after arbitrary editing. Text properties let normal
kill/yank preserve identity without a package-specific clipboard.

**Rejected alternatives:** filename- or line-number-based diffing and mandatory
Evil-specific edit interception.

**Consequences:** tokens require concealment, cursor constraints, validation, and
a session registry; damaged tokens fail closed. Line edits can part a token from
its name, so names carry the ID too and rows are repaired after each command.

### ADR-003 — One combined plan and one mutation boundary

**Rationale:** cross-buffer moves and cycles cannot be validated correctly as
independent per-buffer saves. Central execution makes safety rules consistent.

**Rejected alternatives:** saving each buffer independently or mutating directly
from editing/navigation commands.

**Consequences:** saving any dirty oil buffer commits every dirty oil buffer;
hidden dirty buffers also participate. Success establishes new baselines for all
surviving oil buffers.

### ADR-004 — Explicit partial failure rather than claimed atomicity

**Rationale:** recursive copies and deletes cannot be rolled back safely or
claimed atomic with portable Emacs file primitives.

**Rejected alternatives:** automatic rollback and continuing after an operation
fails.

**Consequences:** execution stops at the first error; partial application is
possible. Completed operations stay in place, while unfinished moves are
restored when possible. Buffers stay dirty, and the failed operation, completed
operations, and any unrecovered temporary paths are reported.

### ADR-005 — Temporary siblings for relocation cycles

**Rationale:** naive in-place rename order cannot handle swaps, rotations, or
destination reuse without overwriting or blocking on occupied names.

**Rejected alternatives:** recursive copy as the general cycle mechanism and
unvalidated in-place relocation.

**Consequences:** successful cycles leave no temporary names. Unfinished moves
are restored when possible; if an original name is unavailable, its temporary
sibling is preserved and reported for manual recovery.

### ADR-006 — Symlinks are physical entries, never recursive targets

**Rationale:** following a directory symlink during copy or delete could modify
an unrelated tree.

**Rejected alternatives:** dereferencing recursive operations and exposing
editable symlink creation/retarget syntax in the core workflow.

**Consequences:** raw link text is preserved, including for broken links.
Relative targets are currently not rebased across directories, so their resolved
referent can change.

## 10. Quality Requirements

- **Cancellation:** a rejected confirmation performs zero filesystem mutations
  and preserves every staged edit.
- **Validation:** unsafe paths, collisions, malformed identities, missing sources,
  and ambiguous nested edits fail before mutation.
- **Races:** a changed source identity or newly occupied destination detected at
  execution prevents further mutation. A move destination with the same
  device/inode as its source is not a collision, permitting case-only renames
  on case-insensitive filesystems without allowing different existing files.
- **Failure:** injected executor failure stops subsequent operations, preserves
  completed operations, restores unfinished moves when possible, and leaves the
  initiating buffer dirty. Unrecovered temporary paths are reported.
- **Data preservation:** cyclic renames retain contents, recursive copies retain
  trees, exclusive file creation never overwrites an existing file, and
  successful plans clean up temporary siblings.
- **Symlink safety:** copy, rename, and delete never recursively affect targets;
  raw and broken link text survives current copy/move behavior.
- **Editing fidelity:** a plan changes only the files whose rows visibly changed,
  whichever line-editing keys were used; yanked IDs remain concealed and valid;
  the parent row cannot become a filesystem operation.
- **Isolation:** tests use temporary trees and clean up their buffers. The core
  suite runs without Evil; Evil integration is additional, not required.

## 11. Risks and Technical Debt

- There is no locking or rollback. An external change after final validation or
  an executor error can leave a partially applied plan.
- Cross-directory relative symlinks retain raw text and may resolve elsewhere;
  this is an accepted current limitation, not referent-preserving behavior.
- The session-global identity and path registries have no eviction, so long Emacs
  sessions accumulate metadata. They are not persistent identity stores.
- A local run without Evil skips the Evil tests; pull requests run them.

## 12. Glossary

- **Oil buffer:** an editable `oil-buffer-mode` buffer representing one directory.
- **Root:** the canonical absolute directory displayed by an oil buffer.
- **Baseline:** the committed entry snapshot captured during rendering.
- **Desired state:** filesystem entries parsed from the current buffer text.
- **Session ID:** an Emacs-session-local identity carried by hidden text properties.
- **Registry:** the session-global ID/path index used to recover committed sources.
- **Plan:** the validated, ordered aggregate of operations from all dirty buffers.
- **Precondition:** a source path and device/inode identity rechecked before apply.
- **Vacated path:** a source scheduled for move or deletion, allowing planned
  destination reuse without permitting an unexpected overwrite.
- **Temporary sibling:** a hidden adjacent path used to break relocation cycles.
- **Clean/dirty:** whether a buffer has staged desired-state edits; ordinary disk
  contents do not change until a successful apply.
