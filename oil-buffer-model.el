;;; oil-buffer-model.el --- File identities and directory snapshots -*- lexical-binding: t; -*-

;; Copyright (C) 2026 navicore
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Snapshot directory entries and preserve their identities across edits.
;; This reads file metadata but changes nothing.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(define-error 'oil-buffer-error "Oil buffer error" 'error)

(defun oil-buffer-error (format-string &rest arguments)
  "Signal `oil-buffer-error' with FORMAT-STRING and ARGUMENTS."
  (signal 'oil-buffer-error (list (apply #'format format-string arguments))))

(defvar oil-buffer-model--next-id 0)
(defvar oil-buffer-model--registry (make-hash-table :test 'eql))
(defvar oil-buffer-model--path-ids (make-hash-table :test 'equal))

(defun oil-buffer-model-reset ()
  "Reset session identity state.  Intended for tests and development."
  (setq oil-buffer-model--next-id 0)
  (clrhash oil-buffer-model--registry)
  (clrhash oil-buffer-model--path-ids))

(defun oil-buffer-model-root (directory)
  "Return DIRECTORY as a canonical absolute directory name."
  (file-name-as-directory (expand-file-name directory)))

(defun oil-buffer-model-exists-p (path)
  "Return non-nil when PATH exists, including as a broken symlink."
  (or (file-exists-p path) (file-symlink-p path)))

(defun oil-buffer-model-contained-p (path root)
  "Return non-nil when PATH is lexically below ROOT, not ROOT itself."
  (let ((path (expand-file-name path))
        (root (oil-buffer-model-root root)))
    (and (string-prefix-p root path)
         (not (equal path (directory-file-name root))))))

(defun oil-buffer-model-validate-destination (path root)
  "Ensure PATH is below ROOT and no existing parent symlink escapes it."
  (unless (oil-buffer-model-contained-p path root)
    (oil-buffer-error "Filename escapes directory: %s" path))
  (let ((parent (directory-file-name (file-name-directory path))))
    (while (and parent (not (oil-buffer-model-exists-p parent)))
      (setq parent (directory-file-name
                    (file-name-directory (directory-file-name parent)))))
    (unless (and parent (file-directory-p parent))
      (oil-buffer-error "Destination has a non-directory parent: %s" path))
    (let ((true-root (oil-buffer-model-root (file-truename root)))
          (true-parent (oil-buffer-model-root (file-truename parent))))
      (unless (string-prefix-p true-root true-parent)
        (oil-buffer-error "Destination parent escapes through a symlink: %s" path)))))

(defun oil-buffer-model--describe (path id)
  "Describe PATH with ID, or signal if it disappeared."
  (let ((attributes (file-attributes path 'integer)))
    (unless attributes
      (oil-buffer-error "Filesystem entry is missing: %s" path))
    (let ((type (file-attribute-type attributes)))
      (list :id id :path path
            :kind (cond ((stringp type) 'symlink)
                        ((eq type t) 'directory)
                        (t 'file))
            :identity (file-attribute-file-identifier attributes)))))

(defun oil-buffer-model-entry (id)
  "Return the registered source entry for ID."
  (gethash id oil-buffer-model--registry))

(defun oil-buffer-model-current-identity (path)
  "Return PATH's current device/inode identity, or nil if absent."
  (when (oil-buffer-model-exists-p path)
    (plist-get (oil-buffer-model--describe path nil) :identity)))

(defun oil-buffer-model-same-file-p (first second)
  "Return non-nil when FIRST and SECOND identify the same existing entry."
  (let ((first-identity (oil-buffer-model-current-identity first))
        (second-identity (oil-buffer-model-current-identity second)))
    (and first-identity second-identity
         (equal first-identity second-identity))))

(defun oil-buffer-model--register (path)
  "Return a stable entry for PATH, reusing identity when safe."
  (let* ((probe (oil-buffer-model--describe path nil))
         (identity (plist-get probe :identity))
         (old-id (gethash path oil-buffer-model--path-ids))
         (old (and old-id (oil-buffer-model-entry old-id)))
         (id (if (and old (equal identity (plist-get old :identity)))
                 old-id
               (setq oil-buffer-model--next-id
                     (1+ oil-buffer-model--next-id)))))
    (let ((entry (oil-buffer-model--describe path id)))
      (puthash id entry oil-buffer-model--registry)
      (puthash path id oil-buffer-model--path-ids)
      entry)))

(defun oil-buffer-model-snapshot (root &optional show-hidden)
  "Snapshot immediate entries in ROOT.
Include dotfiles when SHOW-HIDDEN is non-nil."
  (let ((root (oil-buffer-model-root root)) entries)
    (unless (file-directory-p root)
      (oil-buffer-error "Not a directory: %s" root))
    (dolist (name (directory-files root nil directory-files-no-dot-files-regexp t))
      (when (or show-hidden (not (string-prefix-p "." name)))
        ;; Not `expand-file-name': it would turn an entry named `~' into $HOME.
        (push (oil-buffer-model--register (file-name-concat root name)) entries)))
    (sort entries
          (lambda (a b)
            (let ((ad (eq (plist-get a :kind) 'directory))
                  (bd (eq (plist-get b :kind) 'directory)))
              (if (eq ad bd)
                  (string< (file-name-nondirectory (plist-get a :path))
                           (file-name-nondirectory (plist-get b :path)))
                ad))))))

(provide 'oil-buffer-model)
;;; oil-buffer-model.el ends here
