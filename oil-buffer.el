;;; oil-buffer.el --- Edit your filesystem like a buffer -*- lexical-binding: t; -*-

;; Copyright (C) 2026 navicore
;; SPDX-License-Identifier: GPL-3.0-or-later
;; Package-Requires: ((emacs "31.1"))
;; Keywords: files, convenience

;;; Commentary:

;; Edit directory entries as text, then confirm and apply the resulting plan
;; with `oil-buffer-save' or `save-buffer'.  Filesystem changes are never made
;; by ordinary buffer edits.  See README.md for scope and safety limitations.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'oil-buffer-model)
(require 'oil-buffer-fs)

(defgroup oil-buffer nil
  "Edit directories as writable buffers."
  :group 'files)

(defcustom oil-buffer-show-hidden nil
  "Whether newly opened oil buffers include dotfiles."
  :type 'boolean :group 'oil-buffer)

(defface oil-buffer-directory-face '((t :inherit font-lock-function-name-face))
  "Face for directory names." :group 'oil-buffer)
(defface oil-buffer-symlink-face '((t :inherit font-lock-keyword-face))
  "Face for symlink names." :group 'oil-buffer)

(defvar-local oil-buffer--state nil)
(defvar-local oil-buffer--show-hidden oil-buffer-show-hidden)
(defvar-local oil-buffer--rendering nil)
(defvar-local oil-buffer--changed nil
  "Markers (START . END) around text changed by the current command, or nil.")

(defun oil-buffer--dirty-p (&optional buffer)
  "Return non-nil when BUFFER has staged edits."
  (with-current-buffer (or buffer (current-buffer))
    (or (plist-get oil-buffer--state :dirty) (buffer-modified-p))))

(defun oil-buffer--token (id)
  "Return the hidden identity token for ID."
  (format "/%08d " id))

(defun oil-buffer--insert-token (id)
  "Insert the hidden identity token for ID."
  (insert (propertize (oil-buffer--token id)
                      'oil-buffer-id id 'invisible 'oil-buffer-id
                      'rear-nonsticky '(oil-buffer-id invisible))))

(defun oil-buffer--insert-entry (entry)
  "Insert one rendered ENTRY."
  (let* ((id (plist-get entry :id))
         (kind (plist-get entry :kind))
         (name (file-name-nondirectory (plist-get entry :path))))
    (oil-buffer--insert-token id)
    (insert (propertize (concat name (when (eq kind 'directory) "/"))
                        'oil-buffer-name-id id
                        'face (pcase kind
                                ('directory 'oil-buffer-directory-face)
                                ('symlink 'oil-buffer-symlink-face)
                                (_ nil)))
            "\n")))

(defun oil-buffer--render (root baseline)
  "Replace the buffer with ROOT's BASELINE and mark it clean."
  (let ((inhibit-read-only t)
        (inhibit-modification-hooks t)
        (oil-buffer--rendering t))
    (erase-buffer)
    (insert (propertize ".." 'oil-buffer-parent t
                        'face 'oil-buffer-directory-face
                        'rear-nonsticky '(oil-buffer-parent face))
            "\n")
    (dolist (entry baseline) (oil-buffer--insert-entry entry))
    (setq buffer-undo-list nil
          oil-buffer--changed nil)
    (setq oil-buffer--state (list :root root :baseline baseline :dirty nil))
    (set-buffer-modified-p nil)
    (goto-char (point-min))
    (when baseline (forward-line 1))))

(defun oil-buffer--reload ()
  "Reload the current oil buffer from disk."
  (let ((root (plist-get oil-buffer--state :root)))
    (unless (file-directory-p root)
      (user-error "Directory no longer exists: %s" root))
    (oil-buffer--render root (oil-buffer-model-snapshot
                              root oil-buffer--show-hidden))))

(defun oil-buffer--after-change (beg end _length)
  "Record that the text from BEG to END now contains staged edits."
  (unless oil-buffer--rendering
    (setq oil-buffer--state (plist-put oil-buffer--state :dirty t))
    (pcase oil-buffer--changed
      (`(,start . ,stop)
       (when (< beg start) (set-marker start beg))
       (when (> end stop) (set-marker stop end)))
      (_ (setq oil-buffer--changed
               (cons (copy-marker beg) (copy-marker end t)))))))

(defun oil-buffer--name-start (position)
  "Return the visible filename start for the line at POSITION."
  (save-excursion
    (goto-char position)
    (let ((bol (line-beginning-position)))
      (if (get-text-property bol 'oil-buffer-id)
          (or (next-single-property-change bol 'oil-buffer-id)
              (line-end-position))
        bol))))

(defun oil-buffer--constrain-cursor ()
  "Keep point out of a hidden identity token after interactive commands."
  (when (and (not (eobp)) (> (line-end-position) (line-beginning-position)))
    (let ((start (oil-buffer--name-start (point))))
      (when (< (point) start) (goto-char start)))))

;; A row is a hidden ID and then a name, and point rests between the two.  Line
;; edits can therefore leave an ID behind, or take the next row's.  So a name
;; also carries its ID, as the text property `oil-buffer-name-id'.  After each
;; command, changed rows get back the ID that their name carries.  Changes to
;; that property stay out of the undo history, or they would interrupt undo.

(defun oil-buffer--name-id (beg end)
  "Return the ID carried by the name between BEG and END, or nil."
  (when-let* ((position (text-property-not-all beg end 'oil-buffer-name-id nil)))
    (get-text-property position 'oil-buffer-name-id)))

(defun oil-buffer--rejoin-name (start end)
  "Rejoin a row that lines inserted from START to END cut in two.
Its ID is still above those lines, so remove it there; the name below gets it
back from `oil-buffer--repair-row'.  If the cut went through the name itself,
the part below becomes a new name instead."
  (let* ((above (progn (goto-char start) (line-beginning-position)))
         (above-end (line-end-position))
         (id (get-text-property above 'oil-buffer-id))
         (name (and id (+ above (length (oil-buffer--token id)))))
         (below (progn (goto-char end) (line-beginning-position)))
         (below-end (line-end-position)))
    (when (and id (<= name start) (< above below)
               (not (get-text-property below 'oil-buffer-id))
               (eql id (oil-buffer--name-id below below-end)))
      (if (eql id (oil-buffer--name-id name above-end))
          (with-silent-modifications
            (remove-text-properties below below-end '(oil-buffer-name-id nil)))
        (delete-region above name)))))

(defun oil-buffer--mark-name (beg end id)
  "Make the name from BEG to END carry ID.
Text typed in front of a name that already carries one stays unmarked, because
it may still become a row of its own."
  (let ((position (or (text-property-not-all beg end 'oil-buffer-name-id nil)
                      beg))
        ;; A second ID means that rows were joined.  Leave its name alone.
        (end (or (text-property-not-all beg end 'oil-buffer-id nil) end)))
    (with-silent-modifications
      (while (setq position
                   (text-property-any position end 'oil-buffer-name-id nil))
        (put-text-property position
                           (next-single-property-change
                            position 'oil-buffer-name-id nil end)
                           'oil-buffer-name-id id)))))

(defun oil-buffer--repair-row ()
  "Start the current row with exactly the ID that its name carries.
A name that carries none, being new or just pasted, takes the ID beside it."
  (let* ((bol (line-beginning-position))
         (eol (line-end-position))
         (name (or (text-property-any bol eol 'oil-buffer-id nil) eol))
         (id (or (oil-buffer--name-id name eol)
                 (get-text-property (max bol (1- name)) 'oil-buffer-id)
                 ;; Killing a name and then its line puts the ID last.
                 (get-text-property (max bol (1- eol)) 'oil-buffer-id))))
    (when id
      (unless (equal (buffer-substring-no-properties bol name)
                     (oil-buffer--token id))
        (when-let* ((stray (text-property-any name eol 'oil-buffer-id id)))
          (delete-region stray (next-single-property-change
                                stray 'oil-buffer-id nil eol)))
        (delete-region bol name)
        (goto-char bol)
        (oil-buffer--insert-token id))
      (oil-buffer--mark-name (oil-buffer--name-start bol) (line-end-position)
                             id))))

(defun oil-buffer--post-command ()
  "Repair the rows changed by the last command, then place the cursor."
  (pcase oil-buffer--changed
    (`(,start . ,end)
     (save-excursion
       (oil-buffer--rejoin-name start end)
       (goto-char start)
       (forward-line 0)
       (while (progn (oil-buffer--repair-row)
                     (and (zerop (forward-line 1)) (<= (point) end)))))
     (setq oil-buffer--changed nil)))
  (oil-buffer--constrain-cursor))

(defun oil-buffer--row-start (position)
  "Return the real start of the row if POSITION is at its visible start.
Otherwise return POSITION."
  (save-excursion
    (goto-char position)
    (if (<= position (oil-buffer--name-start position))
        (line-beginning-position)
      position)))

(defun oil-buffer--whole-rows (function beg end &optional delete)
  "Call FUNCTION on BEG, END, and DELETE, but cut and copy whole rows.
Text that spans rows includes the hidden ID of a row it starts on, and not
that of a row it stops in front of."
  (let ((from (min beg end))
        (to (max beg end)))
    (when (> to (save-excursion (goto-char from) (line-end-position)))
      (setq from (oil-buffer--row-start from)
            to (oil-buffer--row-start to)))
    (funcall function from to delete)))

(defun oil-buffer--extract-region (function method)
  "Call FUNCTION with METHOD, but delete the region as if cutting it."
  (if (and (eq method 'delete-only)
           (not (bound-and-true-p rectangle-mark-mode)))
      (filter-buffer-substring (region-beginning) (region-end) t)
    (funcall function method)))

(defun oil-buffer--existing-name-p (id name)
  "Return non-nil when the entry with ID is already called NAME on disk."
  (when-let* ((entry (and id (oil-buffer-model-entry id))))
    (equal name (file-name-nondirectory (plist-get entry :path)))))

(defun oil-buffer--line-entry (root line)
  "Parse the current line relative to ROOT; LINE is used in errors."
  (if (or (get-text-property (line-beginning-position) 'oil-buffer-parent)
          (let ((position (next-single-property-change
                           (line-beginning-position) 'oil-buffer-parent nil
                           (line-end-position))))
            (and position (get-text-property position 'oil-buffer-parent))))
      (let ((text (buffer-substring-no-properties
                   (line-beginning-position) (line-end-position))))
        (unless (equal text "..")
          (oil-buffer-error "The parent entry is not editable on line %d" line))
        nil)
    (let* ((bol (line-beginning-position))
           (eol (line-end-position))
         (id (and (< bol eol) (get-text-property bol 'oil-buffer-id)))
         (name-start (oil-buffer--name-start bol))
         (name (buffer-substring-no-properties name-start eol)))
    (when (and id
               (not (equal (buffer-substring-no-properties bol name-start)
                           (oil-buffer--token id))))
      (oil-buffer-error "Damaged identity token on line %d" line))
    (let ((position name-start))
      (while (< position eol)
        (when (or (get-text-property position 'oil-buffer-id)
                  (not (memql (get-text-property position 'oil-buffer-name-id)
                              (list nil id))))
          (oil-buffer-error "Multiple entries on line %d" line))
        (setq position (next-property-change position nil eol))))
    (unless (and (not id) (string-blank-p name))
      (when (string-blank-p name)
        (oil-buffer-error "Missing filename on line %d" line))
      (let* ((directory (string-suffix-p "/" name))
             (raw (if directory (substring name 0 -1) name)))
        ;; `file-name-absolute-p' also matches `~' and `~user'.  Refuse those
        ;; when typed, but accept an existing entry that really has that name.
        (when (or (string-empty-p raw)
                  (and (file-name-absolute-p raw)
                       (not (oil-buffer--existing-name-p id raw))))
          (oil-buffer-error "Invalid filename on line %d: %s" line name))
        (let ((parts (split-string raw "/" nil)))
          (when (or (null parts) (member "" parts) (member "." parts)
                    (member ".." parts))
            (oil-buffer-error "Unsafe filename on line %d: %s" line name)))
        (let ((path (file-name-concat root raw)))
          (condition-case err
              (oil-buffer-model-validate-destination path root)
            (oil-buffer-error
             (oil-buffer-error "%s on line %d" (error-message-string err) line)))
          (list :id id :path path :kind (if directory 'directory 'file)
                :line line)))))))

(defun oil-buffer--desired (root)
  "Parse all desired entries relative to ROOT."
  (let (entries (line 1))
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((entry (oil-buffer--line-entry root line)))
          (push entry entries))
        (setq line (1+ line))
        (forward-line 1)))
    (nreverse entries)))

(defun oil-buffer--dirty-buffers ()
  "Return all live oil buffers containing staged edits."
  (cl-loop for buffer in (buffer-list)
           when (and (buffer-live-p buffer)
                     (with-current-buffer buffer
                       (and (derived-mode-p 'oil-buffer-mode)
                            (oil-buffer--dirty-p))))
           collect buffer))

(defun oil-buffer--plan (buffers)
  "Build a combined plan for dirty BUFFERS."
  (oil-buffer-model-build
   (mapcar (lambda (buffer)
             (with-current-buffer buffer
               (let ((root (plist-get oil-buffer--state :root)))
                 (list :root root
                       :baseline (plist-get oil-buffer--state :baseline)
                       :desired (oil-buffer--desired root))))) buffers)))

(defun oil-buffer--format-plan (plan)
  "Return a user-readable representation of PLAN."
  (mapconcat
   (lambda (operation)
     (pcase (plist-get operation :op)
       ('create (format "CREATE  %s" (plist-get operation :target)))
       ('delete (format "DELETE  %s" (plist-get operation :source)))
       ('copy (format "COPY    %s\n   ->   %s"
                      (plist-get operation :source) (plist-get operation :target)))
       ('move (format "MOVE    %s\n   ->   %s"
                      (plist-get operation :source) (plist-get operation :target)))))
   (plist-get plan :operations) "\n"))

(defun oil-buffer--refresh-live-buffers ()
  "Reload every surviving oil buffer after a successful save."
  (dolist (buffer (buffer-list))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (when (derived-mode-p 'oil-buffer-mode)
          (if (file-directory-p (plist-get oil-buffer--state :root))
              (oil-buffer--reload)
            (setq oil-buffer--state (plist-put oil-buffer--state :dirty nil))
            (set-buffer-modified-p nil)
            (let ((kill-buffer-query-functions nil))
              (kill-buffer buffer))))))))

(defun oil-buffer-save ()
  "Validate, confirm, and apply edits staged in all dirty oil buffers."
  (interactive)
  (unless (derived-mode-p 'oil-buffer-mode)
    (user-error "Not an oil buffer"))
  (let* ((buffers (oil-buffer--dirty-buffers))
         (plan (oil-buffer--plan buffers))
         (operations (plist-get plan :operations)))
    (when operations
      (unless (yes-or-no-p
               (concat (oil-buffer--format-plan plan)
                       (format "\n\nApply %d filesystem operation(s)? "
                               (length operations))))
        (user-error "Save cancelled; staged edits preserved")))
    (condition-case err
        (oil-buffer-fs-execute plan)
      (oil-buffer-apply-error
       (let ((completed (nth 2 err)) (details (nth 3 err)) (temps (nth 4 err)))
         (oil-buffer-error
          "Apply failed: %s\nCompleted: %d\nRecoverable temporary paths: %S"
          details (length completed) temps))))
    (oil-buffer--refresh-live-buffers)
    (message "Oil buffer: applied %d operation(s)" (length operations))
    t))

(defun oil-buffer--write-contents ()
  "Handle `save-buffer' without writing the listing to a file."
  (oil-buffer-save))

(defvar evil-ex-commands)
(defvar oil-buffer-mode-map)
(declare-function evil-define-key* "evil-core")

(defun oil-buffer--setup-evil ()
  "Install buffer-local Evil bindings without requiring Evil."
  (when (derived-mode-p 'oil-buffer-mode)
    (when (boundp 'evil-ex-commands)
      (setq-local evil-ex-commands (copy-alist evil-ex-commands))
      (let ((write (assoc "write" evil-ex-commands))
            (abbrev (assoc "w" evil-ex-commands)))
        (if write
            (setcdr write #'oil-buffer-save)
          (push (cons "write" #'oil-buffer-save) evil-ex-commands))
        (if abbrev
            (setcdr abbrev "write")
          (push (cons "w" "write") evil-ex-commands))))
    (when (fboundp 'evil-define-key*)
      ;; Evil's global motion-state RET advances a line. Override it locally
      ;; for navigation, but keep RET as newline while inserting new entries.
      (evil-define-key* '(normal motion) oil-buffer-mode-map
                        (kbd "RET") #'oil-buffer-visit)
      (evil-define-key* '(insert replace) oil-buffer-mode-map
                        (kbd "RET") #'newline))))

(with-eval-after-load 'evil
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer (oil-buffer--setup-evil))))

;;;###autoload
(defun oil-buffer-open (&optional directory)
  "Open DIRECTORY, or the current file's directory, in an oil buffer.
Select the originating file when there is one.  With a prefix argument,
prompt for DIRECTORY."
  (interactive
   (list (when current-prefix-arg (read-directory-name "Oil buffer directory: "))))
  (let* ((origin (and buffer-file-name (expand-file-name buffer-file-name)))
         (root (oil-buffer-model-root
                (or directory (and origin (file-name-directory origin))
                    default-directory))))
    (when (file-remote-p root)
      (user-error "Remote directories are not supported"))
    (unless (file-directory-p root) (user-error "Not a directory: %s" root))
    (let ((buffer (generate-new-buffer
                   (format "*oil-buffer: %s*" (directory-file-name root)))))
      (switch-to-buffer buffer)
      (oil-buffer-mode)
      (setq default-directory root
            oil-buffer--show-hidden oil-buffer-show-hidden)
      (oil-buffer--render root (oil-buffer-model-snapshot
                                root oil-buffer--show-hidden))
      (when origin (oil-buffer--select-path origin))
      buffer)))

(defun oil-buffer--select-path (path)
  "Move point to PATH's visible name when present in the current buffer."
  (let ((root (plist-get oil-buffer--state :root)) found)
    (save-excursion
      (goto-char (point-min))
      (while (and (not found) (not (eobp)))
        (when-let* ((entry (ignore-errors (oil-buffer--line-entry root 1)))
                    ((equal path (plist-get entry :path))))
          (setq found (point)))
        (forward-line 1)))
    (when found
      (goto-char found)
      (goto-char (oil-buffer--name-start found)))))

(defun oil-buffer-up-directory ()
  "Open the current directory's parent in a new oil buffer."
  (interactive)
  (let* ((root (plist-get oil-buffer--state :root))
         (parent (file-name-directory (directory-file-name root))))
    (if (equal (oil-buffer-model-root parent) root)
        (message "Already at filesystem root")
      (oil-buffer-open parent))))

(defun oil-buffer-visit ()
  "Visit the committed entry on the current line, or `..' for its parent."
  (interactive)
  (if (get-text-property (line-beginning-position) 'oil-buffer-parent)
      (oil-buffer-up-directory)
    (let* ((root (plist-get oil-buffer--state :root))
         (desired (oil-buffer--line-entry root (line-number-at-pos)))
         (id (and desired (plist-get desired :id)))
         (source (and id (cl-find id (plist-get oil-buffer--state :baseline)
                                  :key (lambda (entry) (plist-get entry :id))))))
    (unless source (user-error "Save this new entry before visiting it"))
    (unless (equal (plist-get desired :path) (plist-get source :path))
      (user-error "Save this rename before visiting the entry"))
    (if (file-directory-p (plist-get source :path))
        (oil-buffer-open (plist-get source :path))
      (find-file (plist-get source :path))))))

(defun oil-buffer-refresh ()
  "Discard staged edits after confirmation and reload from disk."
  (interactive)
  (when (and (oil-buffer--dirty-p)
             (not (yes-or-no-p "Discard staged oil-buffer edits? ")))
    (user-error "Refresh cancelled"))
  (oil-buffer--reload))

(defun oil-buffer-toggle-hidden ()
  "Toggle dotfile visibility.  Requires a clean buffer."
  (interactive)
  (when (oil-buffer--dirty-p)
    (user-error "Save or discard edits before toggling hidden files"))
  (setq oil-buffer--show-hidden (not oil-buffer--show-hidden))
  (oil-buffer--reload))

(defun oil-buffer--kill-query ()
  "Confirm before killing a buffer with staged edits."
  (or (not (oil-buffer--dirty-p))
      (yes-or-no-p "Kill oil buffer and discard staged edits? ")))

(defun oil-buffer-quit ()
  "Kill this oil buffer, confirming if edits are staged."
  (interactive)
  (when (oil-buffer--kill-query)
    (setq oil-buffer--state (plist-put oil-buffer--state :dirty nil))
    (set-buffer-modified-p nil)
    (let ((kill-buffer-query-functions nil))
      (kill-buffer (current-buffer)))))

(defvar oil-buffer-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'oil-buffer-visit)
    (define-key map (kbd "C-c ^") #'oil-buffer-up-directory)
    (define-key map (kbd "C-c C-s") #'oil-buffer-save)
    (define-key map (kbd "C-c C-c") #'oil-buffer-save)
    (define-key map (kbd "C-c C-r") #'oil-buffer-refresh)
    (define-key map (kbd "C-c .") #'oil-buffer-toggle-hidden)
    (define-key map (kbd "C-c C-q") #'oil-buffer-quit)
    map))

;;;###autoload
(define-derived-mode oil-buffer-mode fundamental-mode "Oil"
  "Edit a directory listing and apply changes as a confirmed plan."
  (setq-local buffer-offer-save t
              write-contents-functions '(oil-buffer--write-contents)
              ;; Yank normally strips `invisible', exposing pasted ID tokens.
              ;; Pasted names belong to the row they land in.
              yank-excluded-properties
              (cons 'oil-buffer-name-id
                    (remove 'invisible yank-excluded-properties))
              text-property-default-nonsticky
              (cons '(oil-buffer-name-id . t) text-property-default-nonsticky)
              truncate-lines t)
  (add-function :around (local 'filter-buffer-substring-function)
                #'oil-buffer--whole-rows)
  (add-function :around (local 'region-extract-function)
                #'oil-buffer--extract-region)
  (add-to-invisibility-spec 'oil-buffer-id)
  (add-hook 'after-change-functions #'oil-buffer--after-change nil t)
  (add-hook 'post-command-hook #'oil-buffer--post-command nil t)
  (add-hook 'kill-buffer-query-functions #'oil-buffer--kill-query nil t)
  (oil-buffer--setup-evil))

(provide 'oil-buffer)
;;; oil-buffer.el ends here
