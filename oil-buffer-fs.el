;;; oil-buffer-fs.el --- Execute oil-buffer plans -*- lexical-binding: t; -*-

;; Copyright (C) 2026 navicore
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Revalidate and execute plans produced by oil-buffer-plan.el.  This is the
;; only module that mutates the filesystem.

;;; Code:

(require 'oil-buffer-model)

(define-error 'oil-buffer-apply-error "Oil buffer apply error" 'oil-buffer-error)

(defun oil-buffer-fs--copy-symlink (source target)
  "Copy the symlink at SOURCE to TARGET without following it."
  (let ((link (file-symlink-p source)))
    (unless link (oil-buffer-error "Not a symlink: %s" source))
    (make-directory (file-name-directory target) t)
    (make-symbolic-link link target)))

(defun oil-buffer-fs--copy (source target kind)
  "Copy SOURCE to TARGET according to KIND, preserving symlinks."
  (pcase kind
    ('symlink (oil-buffer-fs--copy-symlink source target))
    ('file
     (make-directory (file-name-directory target) t)
     (copy-file source target nil t))
    ('directory
     (make-directory target t)
     (dolist (name (directory-files source nil directory-files-no-dot-files-regexp t))
       ;; Not `expand-file-name': it would turn a child named `~' into $HOME.
       (let ((from (file-name-concat source name))
             (to (file-name-concat target name)))
         (oil-buffer-fs--copy from to (plist-get (oil-buffer-model--describe from nil)
                                                :kind))))
     ;; Match copy-directory's useful metadata behavior without following links.
     (let ((modes (file-modes source)))
       (when modes (set-file-modes target modes))))
    (_ (oil-buffer-error "Unsupported copy kind: %S" kind))))

(defun oil-buffer-fs--delete (path kind)
  "Delete PATH according to KIND without dereferencing symlinks."
  (pcase kind
    ('directory (delete-directory path t))
    ((or 'file 'symlink) (delete-file path))
    (_ (oil-buffer-error "Unsupported delete kind: %S" kind))))

(defun oil-buffer-fs--temporary-path (source)
  "Return an unused hidden sibling path for SOURCE."
  (let (candidate)
    (while (progn
             (setq candidate
                   (make-temp-name
                    (expand-file-name ".oil-buffer-tmp-"
                                      (file-name-directory source))))
             (oil-buffer-model-exists-p candidate)))
    candidate))

(defun oil-buffer-fs--restore-uncompleted (moved locations)
  "Restore unfinished moves in MOVED using current LOCATIONS.
Leave completed operations alone and return entries that remain unrecovered."
  (let (unrecovered)
    (dolist (entry moved)
      (let ((source (car entry))
            (temporary (cdr entry)))
        (when (and (equal (cdr (assoc source locations)) temporary)
                   (oil-buffer-model-exists-p temporary))
          (if (oil-buffer-model-exists-p source)
              (push entry unrecovered)
            (condition-case nil
                (rename-file temporary source nil)
              (error
               (when (oil-buffer-model-exists-p temporary)
                 (push entry unrecovered))))))))
    (nreverse unrecovered)))

(defun oil-buffer-fs--validate (plan)
  "Recheck PLAN's preconditions immediately before mutation."
  (dolist (condition (plist-get plan :preconditions))
    (let ((path (plist-get condition :path)))
      (unless (equal (plist-get condition :identity)
                     (oil-buffer-model-current-identity path))
        (oil-buffer-error "Source changed before apply: %s" path))))
  (dolist (operation (plist-get plan :operations))
    (let ((target (plist-get operation :target))
          (source (plist-get operation :source)))
      (when (and target (oil-buffer-model-exists-p target)
                 (not (member target (plist-get plan :vacated)))
                 (not (and (eq (plist-get operation :op) 'move)
                           (oil-buffer-model-same-file-p source target))))
        (oil-buffer-error "Destination appeared before apply: %s" target)))))

(defun oil-buffer-fs--create (operation)
  "Execute create OPERATION without overwriting an existing file."
  (let ((target (plist-get operation :target)))
    (make-directory (file-name-directory target) t)
    (pcase (plist-get operation :kind)
      ('directory (make-directory target t))
      ('file (write-region "" nil target nil 'silent nil 'excl))
      (kind (oil-buffer-error "Cannot create entry of kind %S" kind)))))

(defun oil-buffer-fs--apply-operation (operation locations)
  "Apply OPERATION, using LOCATIONS to find each relocated source."
  (let ((source (plist-get operation :source))
        (target (plist-get operation :target)))
    (pcase (plist-get operation :op)
      ('delete (oil-buffer-fs--delete source (plist-get operation :kind)))
      ('copy
       (let ((current-source (or (cdr (assoc source locations)) source)))
         (when (and (eq (plist-get operation :kind) 'directory)
                    (or (equal current-source target)
                        (oil-buffer-model-contained-p target current-source)))
           (oil-buffer-error "Cannot place a directory inside itself: %s" target))
         (oil-buffer-fs--copy current-source target (plist-get operation :kind))))
      ('create (oil-buffer-fs--create operation))
      ('move
       (make-directory (file-name-directory target) t)
       (let ((location (assoc source locations)))
         (rename-file (cdr location) target nil)
         (setcdr location target)))
      (op (oil-buffer-error "Unsupported operation: %S" op)))))

(defun oil-buffer-fs-execute (plan)
  "Validate and execute PLAN, returning completed user operations.
On failure, restore unfinished moves when possible and signal
`oil-buffer-apply-error' with the current operation, completed operations,
error details, and unrecovered temporary paths."
  (oil-buffer-fs--validate plan)
  (let ((operations (plist-get plan :operations))
        completed moved locations current)
    ;; Moving every source aside first handles cycles and destination reuse.
    (condition-case err
        (dolist (operation operations)
          (when (eq (plist-get operation :op) 'move)
            (setq current operation)
            (let ((source (plist-get operation :source))
                  (temporary (oil-buffer-fs--temporary-path
                              (plist-get operation :source))))
              (rename-file source temporary nil)
              (push (cons source temporary) moved)
              (push (cons source temporary) locations))))
      (error
       (setq moved (oil-buffer-fs--restore-uncompleted moved locations))
       (signal 'oil-buffer-apply-error
               (list current (reverse completed) (error-message-string err) moved))))
    (condition-case err
        (progn
          (dolist (operation operations)
            (when (eq (plist-get operation :op) 'delete)
              (setq current operation)
              (oil-buffer-fs--apply-operation operation locations)
              (push operation completed)))
          ;; The plan is sorted by target, so parents land before nested paths.
          (dolist (operation operations)
            (when (memq (plist-get operation :op) '(copy create move))
              (setq current operation)
              (oil-buffer-fs--apply-operation operation locations)
              (push operation completed))))
      (error
       (setq moved (oil-buffer-fs--restore-uncompleted moved locations))
       (signal 'oil-buffer-apply-error
               (list current (reverse completed) (error-message-string err) moved))))
    (reverse completed)))

(provide 'oil-buffer-fs)
;;; oil-buffer-fs.el ends here
