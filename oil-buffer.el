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
(require 'oil-buffer-model)
(require 'oil-buffer-view)
(require 'oil-buffer-rows)
(require 'oil-buffer-plan)
(require 'oil-buffer-fs)

(defgroup oil-buffer nil
  "Edit directories as writable buffers."
  :group 'files)

(defcustom oil-buffer-show-hidden nil
  "Whether newly opened oil buffers include dotfiles."
  :type 'boolean :group 'oil-buffer)

(defvar-local oil-buffer--show-hidden oil-buffer-show-hidden)

(defun oil-buffer--reload ()
  "Reload the current oil buffer from disk."
  (let ((root (plist-get oil-buffer--state :root)))
    (unless (file-directory-p root)
      (user-error "Directory no longer exists: %s" root))
    (oil-buffer--render root (oil-buffer-model-snapshot
                              root oil-buffer--show-hidden))))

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
  (oil-buffer-plan-build
   (mapcar (lambda (buffer)
             (with-current-buffer buffer
               (let ((root (plist-get oil-buffer--state :root)))
                 (list :root root
                       :baseline (plist-get oil-buffer--state :baseline)
                       :desired (oil-buffer--desired root))))) buffers)))

(defun oil-buffer--format-operation (operation)
  "Return a user-readable representation of OPERATION."
  (pcase (plist-get operation :op)
    ('create (format "CREATE  %s" (plist-get operation :target)))
    ('delete (format "DELETE  %s" (plist-get operation :source)))
    ('copy (format "COPY    %s\n   ->   %s"
                   (plist-get operation :source) (plist-get operation :target)))
    ('move (format "MOVE    %s\n   ->   %s"
                   (plist-get operation :source) (plist-get operation :target)))))

(defun oil-buffer--format-plan (plan)
  "Return a user-readable representation of PLAN."
  (mapconcat #'oil-buffer--format-operation
             (plist-get plan :operations) "\n"))

(defun oil-buffer--confirm-plan (plan)
  "Display PLAN in a scrollable buffer and return non-nil if confirmed."
  (let ((buffer (generate-new-buffer "*oil-buffer plan*"))
        (count (length (plist-get plan :operations))))
    (unwind-protect
        (save-window-excursion
          (with-temp-buffer-window buffer nil nil
            (princ (oil-buffer--format-plan plan)))
          (with-current-buffer buffer (goto-char (point-min)))
          (when-let* ((window (get-buffer-window buffer))
                      (start (with-current-buffer buffer (point-min))))
            (set-window-point window start)
            (set-window-start window start))
          (yes-or-no-p (format "Apply %d filesystem operation(s)? " count)))
      (when (buffer-live-p buffer)
        (let ((kill-buffer-query-functions nil))
          (kill-buffer buffer))))))

(defun oil-buffer--path-after-moves (path operations)
  "Return the final path for original PATH after completed OPERATIONS."
  (let ((move
         (cl-find-if
          (lambda (operation)
            (when (eq (plist-get operation :op) 'move)
              (let ((source (plist-get operation :source)))
                (or (equal path source)
                    (and (eq (plist-get operation :kind) 'directory)
                         (oil-buffer-model-contained-p path source))))))
          operations)))
    (if (not move)
        path
      (let ((source (plist-get move :source))
            (target (plist-get move :target)))
        (if (equal path source)
            target
          (file-name-concat
           target (file-relative-name path (oil-buffer-model-root source))))))))

(defun oil-buffer--update-visited-buffers (operations)
  "Retarget file-visiting buffers after completed OPERATIONS."
  (let (visited)
    (dolist (buffer (buffer-list))
      (with-current-buffer buffer
        (when (and buffer-file-name (not (buffer-base-buffer)))
          (push (cons buffer (expand-file-name buffer-file-name)) visited))))
    (dolist (entry visited)
      (let ((buffer (car entry))
            (path (cdr entry)))
        (when (buffer-live-p buffer)
          (let ((target (oil-buffer--path-after-moves path operations)))
            (unless (equal path target)
              (with-current-buffer buffer
                (set-visited-file-name target t t)))))))))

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
         (operations (plist-get plan :operations))
         completed)
    (when operations
      (unless (oil-buffer--confirm-plan plan)
        (user-error "Save cancelled; staged edits preserved")))
    (condition-case err
        (setq completed (oil-buffer-fs-execute plan))
      (oil-buffer-apply-error
       (let ((current (nth 1 err)) (completed (nth 2 err))
             (details (nth 3 err)) (temps (nth 4 err)))
         (oil-buffer-error
          (concat "Apply failed: %s\nFailed operation:\n%s\n"
                  "Completed operations:\n%s\nUnrecovered temporary paths:\n%s")
          details
          (oil-buffer--format-operation current)
          (if completed
              (mapconcat #'oil-buffer--format-operation completed "\n")
            "None")
          (if temps
              (mapconcat (lambda (entry)
                           (format "%s -> %s" (car entry) (cdr entry)))
                         temps "\n")
            "None")))))
    (oil-buffer--update-visited-buffers completed)
    (oil-buffer--refresh-live-buffers)
    (message "Oil buffer: applied %d operation(s)" (length operations))
    t))

(defun oil-buffer--write-contents ()
  "Handle `save-buffer' without writing the listing to a file."
  (oil-buffer-save))

(defun oil-buffer--find-directory-buffer (root)
  "Return the existing oil buffer for ROOT, if one exists."
  (cl-find-if
   (lambda (buffer)
     (with-current-buffer buffer
       (when (derived-mode-p 'oil-buffer-mode)
         (when-let* ((buffer-root (plist-get oil-buffer--state :root)))
           (file-equal-p root buffer-root)))))
   (buffer-list)))

;;;###autoload
(defun oil-buffer-open (&optional directory)
  "Open DIRECTORY, or the current file's directory, in an oil buffer.
Reuse an existing buffer for the same directory without discarding its edits.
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
    (let ((buffer (oil-buffer--find-directory-buffer root)))
      (if buffer
          (switch-to-buffer buffer)
        (setq buffer (generate-new-buffer
                      (format "*oil-buffer: %s*" (directory-file-name root))))
        (switch-to-buffer buffer)
        (oil-buffer-mode)
        (setq default-directory root
              oil-buffer--show-hidden oil-buffer-show-hidden)
        (oil-buffer--render root (oil-buffer-model-snapshot
                                  root oil-buffer--show-hidden)))
      (when origin (oil-buffer--select-path origin))
      buffer)))

(defun oil-buffer-up-directory ()
  "Open the current directory's parent in an oil buffer."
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
  (add-hook 'kill-buffer-query-functions #'oil-buffer--kill-query nil t))

(provide 'oil-buffer)

;; This has to follow `provide', because oil-buffer-evil requires this file and
;; loads at once when Evil is already present.
(with-eval-after-load 'evil (require 'oil-buffer-evil))

;;; oil-buffer.el ends here
