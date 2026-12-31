;;; oil-buffer-view.el --- Draw directory rows and read them back -*- lexical-binding: t; -*-

;; Copyright (C) 2026 navicore
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A row is a hidden ID followed by a name, with a slash after directories.
;; Drawing rows and reading them back share that format, so they live together.

;;; Code:

(require 'subr-x)
(require 'oil-buffer-model)

(defface oil-buffer-directory-face '((t :inherit font-lock-function-name-face))
  "Face for directory names." :group 'oil-buffer)
(defface oil-buffer-symlink-face '((t :inherit font-lock-keyword-face))
  "Face for symlink names." :group 'oil-buffer)

(defvar-local oil-buffer--state nil)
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

(defun oil-buffer--displayable-entries (entries)
  "Return ENTRIES whose names fit one row, reporting any omissions."
  (let (kept (omitted 0))
    (dolist (entry entries)
      (if (string-search "\n" (file-name-nondirectory
                                (plist-get entry :path)))
          (setq omitted (1+ omitted))
        (push entry kept)))
    (cond
     ((= omitted 1)
      (message "Oil buffer: omitted 1 entry whose filename contains a newline"))
     ((> omitted 1)
      (message "Oil buffer: omitted %d entries whose filenames contain newlines"
               omitted)))
    (nreverse kept)))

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
    (setq baseline (oil-buffer--displayable-entries baseline))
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

(defun oil-buffer--name-start (position)
  "Return the visible filename start for the line at POSITION."
  (save-excursion
    (goto-char position)
    (let ((bol (line-beginning-position)))
      (if (get-text-property bol 'oil-buffer-id)
          (or (next-single-property-change bol 'oil-buffer-id)
              (line-end-position))
        bol))))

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

(provide 'oil-buffer-view)
;;; oil-buffer-view.el ends here
