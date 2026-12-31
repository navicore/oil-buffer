;;; oil-buffer-test-helpers.el --- Shared helpers for oil-buffer tests -*- lexical-binding: t; -*-

;; Copyright (C) 2026 navicore
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:

(require 'cl-lib)
(require 'oil-buffer)

(defvar oil-buffer-test--buffers nil)

(defmacro oil-buffer-test--with-directory (directory &rest body)
  "Run BODY with a temporary DIRECTORY and isolated oil buffers."
  (declare (indent 1) (debug t))
  `(let ((,directory (file-name-as-directory
                      (make-temp-file "oil-buffer-test-" t)))
         (oil-buffer-test--buffers nil))
     (oil-buffer-model-reset)
     (unwind-protect
         (save-window-excursion ,@body)
       (dolist (buffer oil-buffer-test--buffers)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (setq oil-buffer--state (plist-put oil-buffer--state :dirty nil))
             (set-buffer-modified-p nil))
           (let ((kill-buffer-query-functions nil))
             (kill-buffer buffer))))
       (delete-directory ,directory t))))

(defmacro oil-buffer-test--with-confirmation (&rest body)
  "Run BODY while accepting every confirmation."
  (declare (indent 0) (debug t))
  `(cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
     ,@body))

(defun oil-buffer-test--open (directory)
  "Open DIRECTORY and register its buffer for cleanup."
  (let ((buffer (oil-buffer-open directory)))
    (push buffer oil-buffer-test--buffers)
    buffer))

(defun oil-buffer-test--file (path &optional content)
  "Create PATH with CONTENT, creating parent directories."
  (make-directory (file-name-directory path) t)
  (write-region (or content "") nil path nil 'silent))

(defun oil-buffer-test--content (path)
  "Return PATH's contents."
  (with-temp-buffer (insert-file-contents path) (buffer-string)))

(defun oil-buffer-test--goto-first-entry ()
  "Move to the first filesystem entry, skipping the synthetic parent row."
  (goto-char (point-min))
  (when (get-text-property (point) 'oil-buffer-parent)
    (forward-line 1)))

(defun oil-buffer-test--rename-line (name &optional line)
  "Replace the visible filename on real entry LINE, defaulting to the first."
  (oil-buffer-test--goto-first-entry)
  (forward-line (or line 0))
  (let ((start (oil-buffer--name-start (point))))
    (delete-region start (line-end-position))
    (goto-char start)
    (insert name)))

(defun oil-buffer-test--delete-line ()
  "Delete the current entry line, including its identity token."
  (when (get-text-property (point) 'oil-buffer-parent)
    (forward-line 1))
  (delete-region (line-beginning-position)
                 (min (point-max) (1+ (line-end-position)))))

(defun oil-buffer-test--copy-line ()
  "Copy the current entry line with its identity properties."
  (when (get-text-property (point) 'oil-buffer-parent)
    (forward-line 1))
  (copy-region-as-kill (line-beginning-position)
                       (min (point-max) (1+ (line-end-position)))))

(defun oil-buffer-test--save (buffer)
  "Accept confirmation and save BUFFER."
  (with-current-buffer buffer
    (oil-buffer-test--with-confirmation (oil-buffer-save))))

(defun oil-buffer-test--type (buffer keys)
  "Type KEYS in BUFFER, starting on its first entry."
  (switch-to-buffer buffer)
  (oil-buffer-test--goto-first-entry)
  (goto-char (oil-buffer--name-start (point)))
  (let ((transient-mark-mode t)
        (interprogram-cut-function nil)
        (interprogram-paste-function nil)
        ;; Do not let a final kill make the next test's kill append to it.
        (last-command nil)
        (this-command nil))
    (execute-kbd-macro (kbd keys))))

(defun oil-buffer-test--changes (root &rest buffers)
  "Return the plan for BUFFERS as lists of operation and names below ROOT."
  (mapcar (lambda (operation)
            (cons (plist-get operation :op)
                  (mapcar (lambda (path) (file-relative-name path root))
                          (delq nil (list (plist-get operation :source)
                                          (plist-get operation :target))))))
          (plist-get (oil-buffer--plan buffers) :operations)))

(provide 'oil-buffer-test-helpers)
;;; oil-buffer-test-helpers.el ends here
