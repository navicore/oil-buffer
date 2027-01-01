;;; oil-buffer-plan.el --- Turn edited rows into a validated plan -*- lexical-binding: t; -*-

;; Copyright (C) 2026 navicore
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Compare the rows wanted in each buffer with its snapshot, and validate the
;; filesystem operations that would get there.  This reads file metadata but
;; changes nothing; mutation belongs to oil-buffer-fs.el.

;;; Code:

(require 'oil-buffer-model)

(defun oil-buffer-plan--push-hash (key value table)
  "Push VALUE under KEY in hash TABLE."
  (puthash key (cons value (gethash key table)) table))

(defun oil-buffer-plan--operation (op source target kind)
  "Construct an operation OP from SOURCE to TARGET of KIND."
  (list :op op :source source :target target :kind kind))

(defun oil-buffer-plan--unique-paths (entries)
  "Return sorted, unique desired paths from ENTRIES."
  (sort (delete-dups (mapcar (lambda (entry) (plist-get entry :path)) entries))
        #'string<))

(defun oil-buffer-plan--source-operations (source desired)
  "Return operations needed to turn SOURCE into DESIRED occurrences."
  (let* ((path (plist-get source :path))
         (kind (plist-get source :kind))
         (paths (oil-buffer-plan--unique-paths desired))
         (others (remove path paths)))
    (cond
     ((null paths)
      (list (oil-buffer-plan--operation 'delete path nil kind)))
     ((member path paths)
      (mapcar (lambda (target)
                (oil-buffer-plan--operation 'copy path target kind)) others))
     ((null (cdr paths))
      (list (oil-buffer-plan--operation 'move path (car paths) kind)))
     (t
      (cons (oil-buffer-plan--operation 'move path (car paths) kind)
            (mapcar (lambda (target)
                      (oil-buffer-plan--operation 'copy path target kind))
                    (cdr paths)))))
    ))

(defun oil-buffer-plan--ancestor-p (ancestor path)
  "Return non-nil when ANCESTOR is a proper ancestor of PATH."
  (let ((ancestor (oil-buffer-model-root ancestor))
        (path (expand-file-name path)))
    (and (string-prefix-p ancestor path)
         (not (equal (directory-file-name ancestor) path)))))

(defun oil-buffer-plan--validate-targets (operations vacated)
  "Reject unsafe OPERATIONS, given source paths VACATED by the plan."
  (let ((seen (make-hash-table :test 'equal))
        (non-directories (make-hash-table :test 'equal)))
    (dolist (operation operations)
      (let ((target (plist-get operation :target))
            (source (plist-get operation :source))
            (kind (plist-get operation :kind)))
        (when target
          (when (gethash target seen)
            (oil-buffer-error "Multiple operations target %s" target))
          (puthash target t seen)
          (unless (eq kind 'directory)
            (puthash target t non-directories))
          (when (and (oil-buffer-model-exists-p target)
                     (not (member target vacated))
                     (not (and (eq (plist-get operation :op) 'move)
                               (oil-buffer-model-same-file-p source target))))
            (oil-buffer-error "Destination already exists: %s" target))
          (when (and source (memq (plist-get operation :op) '(copy move))
                     (eq kind 'directory)
                     (oil-buffer-plan--ancestor-p source target))
            (oil-buffer-error "Cannot place a directory inside itself: %s" target)))))
    ;; A non-directory destination may not also be another destination's parent.
    (dolist (operation operations)
      (when-let* ((target (plist-get operation :target))
                  (parent (file-name-parent-directory target)))
        (while parent
          (let ((path (directory-file-name parent)))
            (when (gethash path non-directories)
              (oil-buffer-error "Destination parent is not a directory: %s" path))
            (setq parent (file-name-parent-directory parent))))))))

(defun oil-buffer-plan--validate-nesting (operations)
  "Reject ambiguous OPERATIONS beneath copied, moved, or deleted directories."
  (dolist (anchor operations)
    (when (and (memq (plist-get anchor :op) '(copy move delete))
               (eq (plist-get anchor :kind) 'directory))
      (dolist (operation operations)
        (unless (eq anchor operation)
          (dolist (path (list (plist-get operation :source)
                              (plist-get operation :target)))
            (when (and path (oil-buffer-plan--ancestor-p
                             (plist-get anchor :source) path))
              (oil-buffer-error
               "Edit inside copied, moved, or deleted directory must be saved separately: %s"
               path))))))))

(defun oil-buffer-plan-build (buffer-specs)
  "Build and validate a plan from dirty BUFFER-SPECS.
Each spec has :root, :baseline (a snapshot entry list), and :desired
lists.  Desired entries contain :id (or nil), :path, and :kind.  Only sources
used by operations contribute identity preconditions."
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
            (oil-buffer-plan--push-hash (plist-get entry :id) entry desired)
          (push entry new-entries))))
    ;; A copied identity can originate in a clean or now-closed buffer.
    (maphash (lambda (id _entries)
               (unless (gethash id sources)
                 (let ((source (oil-buffer-model-entry id)))
                   (unless source (oil-buffer-error "Unknown entry identity: %s" id))
                   (puthash id source sources)
                   (puthash id t external)))) desired)
    (maphash
     (lambda (id source)
       (let ((source-operations
              (if (gethash id external)
                  (let ((path (plist-get source :path))
                        (kind (plist-get source :kind)))
                    (mapcar (lambda (target)
                              (oil-buffer-plan--operation 'copy path target kind))
                            (remove path (oil-buffer-plan--unique-paths
                                          (gethash id desired)))))
                (oil-buffer-plan--source-operations
                 source (gethash id desired)))))
         (when source-operations
           (let ((path (plist-get source :path)))
             (unless (equal (plist-get source :identity)
                            (oil-buffer-model-current-identity path))
               (oil-buffer-error "Source changed on disk: %s" path))
             (push (list :path path :identity (plist-get source :identity))
                   preconditions)))
         (dolist (operation source-operations)
           (push operation operations))))
     sources)
    (dolist (entry new-entries)
      (push (oil-buffer-plan--operation
             'create nil (plist-get entry :path) (plist-get entry :kind))
            operations))
    (dolist (operation operations)
      (when (memq (plist-get operation :op) '(move delete))
        (push (plist-get operation :source) vacated)))
    (oil-buffer-plan--validate-targets operations vacated)
    (oil-buffer-plan--validate-nesting operations)
    (list :operations
          (sort operations
                (lambda (a b)
                  (string< (or (plist-get a :target) (plist-get a :source))
                           (or (plist-get b :target) (plist-get b :source)))))
          :preconditions preconditions :vacated vacated)))

(provide 'oil-buffer-plan)
;;; oil-buffer-plan.el ends here
