;;; oil-buffer-evil.el --- Evil support for oil-buffer -*- lexical-binding: t; -*-

;; Copyright (C) 2026 navicore
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Loaded by oil-buffer.el once Evil is.  Everything else works without Evil.

;;; Code:

(require 'oil-buffer)

(defvar evil-ex-commands)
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

;; Run before the user's own hooks, so that those can override these bindings.
(add-hook 'oil-buffer-mode-hook #'oil-buffer--setup-evil -90)

(dolist (buffer (buffer-list))
  (with-current-buffer buffer (oil-buffer--setup-evil)))

(provide 'oil-buffer-evil)
;;; oil-buffer-evil.el ends here
