;;; oil-buffer-model.el --- Filesystem snapshots and edit plans -*- lexical-binding: t; -*-

;; Copyright (C) 2026 navicore
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Snapshot directory entries, preserve their identities across edits, and
;; build validated filesystem plans.  Mutation belongs to oil-buffer-fs.el.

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

(defun oil-buffer-model--push-hash (key value table)
  "Push VALUE under KEY in hash TABLE."
  (puthash key (cons value (gethash key table)) table))

(defun oil-buffer-model--operation (op source target kind)
  "Construct an operation OP from SOURCE to TARGET of KIND."
  (list :op op :source source :target target :kind kind))

(defun oil-buffer-model--unique-paths (entries)
  "Return sorted, unique desired paths from ENTRIES."
  (sort (delete-dups (mapcar (lambda (entry) (plist-get entry :path)) entries))
        #'string<))

(defun oil-buffer-model--source-operations (source desired)
  "Return operations needed to turn SOURCE into DESIRED occurrences."
  (let* ((path (plist-get source :path))
         (kind (plist-get source :kind))
         (paths (oil-buffer-model--unique-paths desired))
         (others (remove path paths)))
    (cond
     ((null paths)
      (list (oil-buffer-model--operation 'delete path nil kind)))
     ((member path paths)
      (mapcar (lambda (target)
                (oil-buffer-model--operation 'copy path target kind)) others))
     ((null (cdr paths))
      (list (oil-buffer-model--operation 'move path (car paths) kind)))
     (t
      (cons (oil-buffer-model--operation 'move path (car paths) kind)
            (mapcar (lambda (target)
                      (oil-buffer-model--operation 'copy path target kind))
                    (cdr paths)))))
    ))

(defun oil-buffer-model--ancestor-p (ancestor path)
  "Return non-nil when ANCESTOR is a proper ancestor of PATH."
  (let ((ancestor (oil-buffer-model-root ancestor))
        (path (expand-file-name path)))
    (and (string-prefix-p ancestor path)
         (not (equal (directory-file-name ancestor) path)))))

(defun oil-buffer-model--validate-targets (operations vacated)
  "Reject unsafe OPERATIONS, given source paths VACATED by the plan."
  (let ((seen (make-hash-table :test 'equal)))
    (dolist (operation operations)
      (let ((target (plist-get operation :target))
            (source (plist-get operation :source)))
        (when target
          (when (gethash target seen)
            (oil-buffer-error "Multiple operations target %s" target))
          (puthash target t seen)
          (when (and (oil-buffer-model-exists-p target)
                     (not (member target vacated)))
            (oil-buffer-error "Destination already exists: %s" target))
          (when (and source (memq (plist-get operation :op) '(copy move))
                     (eq (plist-get operation :kind) 'directory)
                     (oil-buffer-model--ancestor-p source target))
            (oil-buffer-error "Cannot place a directory inside itself: %s" target))))))
  ;; A non-directory destination may not also be another destination's parent.
  (dolist (parent operations)
    (when (and (plist-get parent :target)
               (not (eq (plist-get parent :kind) 'directory)))
      (dolist (child operations)
        (when (and (plist-get child :target)
                   (oil-buffer-model--ancestor-p
                    (plist-get parent :target) (plist-get child :target)))
          (oil-buffer-error "Destination parent is not a directory: %s"
                            (plist-get parent :target)))))))

(defun oil-buffer-model--validate-nesting (operations)
  "Reject ambiguous OPERATIONS beneath moved or deleted directories."
  (dolist (anchor operations)
    (when (and (memq (plist-get anchor :op) '(move delete))
               (eq (plist-get anchor :kind) 'directory))
      (dolist (operation operations)
        (unless (eq anchor operation)
          (dolist (path (list (plist-get operation :source)
                              (plist-get operation :target)))
            (when (and path (oil-buffer-model--ancestor-p
                             (plist-get anchor :source) path))
              (oil-buffer-error
               "Edit inside relocated/deleted directory must be saved separately: %s"
               path))))))))

(defun oil-buffer-model-build (buffer-specs)
  "Build and validate a plan from dirty BUFFER-SPECS.
Each spec has :root, :baseline (a snapshot entry list), and :desired
lists.  Desired entries contain :id (or nil), :path, and :kind."
  (let ((sources (make-hash-table :test 'eql))
        (desired (make-hash-table :test 'eql))
        (external (make-hash-table :test 'eql))
        new-entries operations preconditions vacated)
    (dolist (spec buffer-specs)
      (dolist (entry (plist-get spec :baseline))
        (let ((id (plist-get entry :id)))
          (unless (gethash id sources) (puthash id entry sources))))
      (dolist (entry (plist-get spec :desired))
        (if (plist-get entry :id)
            (oil-buffer-model--push-hash (plist-get entry :id) entry desired)
          (push entry new-entries))))
    ;; A copied identity can originate in a clean or now-closed buffer.
    (maphash (lambda (id _entries)
               (unless (gethash id sources)
                 (let ((source (oil-buffer-model-entry id)))
                   (unless source (oil-buffer-error "Unknown entry identity: %s" id))
                   (puthash id source sources)
                   (puthash id t external)))) desired)
    (maphash (lambda (id source)
               (dolist
                   (operation
                    (if (gethash id external)
                        (let ((path (plist-get source :path))
                              (kind (plist-get source :kind)))
                          (mapcar (lambda (target)
                                    (oil-buffer-model--operation 'copy path target kind))
                                  (remove path (oil-buffer-model--unique-paths
                                                (gethash id desired)))))
                      (oil-buffer-model--source-operations
                       source (gethash id desired))))
                 (push operation operations))) sources)
    (dolist (entry new-entries)
      (push (oil-buffer-model--operation
             'create nil (plist-get entry :path) (plist-get entry :kind))
            operations))
    (maphash (lambda (_id source)
               (let ((path (plist-get source :path)))
                 (unless (equal (plist-get source :identity)
                                (oil-buffer-model-current-identity path))
                   (oil-buffer-error "Source changed on disk: %s" path))
                 (push (list :path path :identity (plist-get source :identity))
                       preconditions))) sources)
    (dolist (operation operations)
      (when (memq (plist-get operation :op) '(move delete))
        (push (plist-get operation :source) vacated)))
    (oil-buffer-model--validate-targets operations vacated)
    (oil-buffer-model--validate-nesting operations)
    (list :operations
          (sort operations
                (lambda (a b)
                  (string< (or (plist-get a :target) (plist-get a :source))
                           (or (plist-get b :target) (plist-get b :source)))))
          :preconditions preconditions :vacated vacated)))

(provide 'oil-buffer-model)
;;; oil-buffer-model.el ends here
