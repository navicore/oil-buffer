;;; oil-buffer-test.el --- Tests for oil-buffer -*- lexical-binding: t; -*-

;; Copyright (C) 2026 navicore
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'oil-buffer)
(require 'oil-buffer-test-helpers)

(ert-deftest oil-buffer-create-file-and-directory ()
  (oil-buffer-test--with-directory root
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (insert "nested/file.txt\nnew-directory/\n"))
      (oil-buffer-test--save buffer))
    (should (equal (oil-buffer-test--content (expand-file-name "nested/file.txt" root)) ""))
    (should (file-directory-p (expand-file-name "new-directory" root)))))

(ert-deftest oil-buffer-create-does-not-overwrite-copied-file ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "a/x" root) "payload")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (goto-char (point-min))
        (oil-buffer-test--copy-line)
        (goto-char (point-max))
        (yank)
        (oil-buffer-test--rename-line "b/" 1)
        (goto-char (point-max))
        (insert "b/x\n")
        (oil-buffer-test--with-confirmation
          (should-error (oil-buffer-save) :type 'oil-buffer-error))
        (should (oil-buffer--dirty-p))))
    (should (equal (oil-buffer-test--content (expand-file-name "b/x" root))
                   "payload"))))

(ert-deftest oil-buffer-create-does-not-overwrite-concurrent-file ()
  (oil-buffer-test--with-directory root
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer (insert "new\n"))
      (let ((target (expand-file-name "new" root))
            (plan (oil-buffer--plan (list buffer)))
            (create (symbol-function 'oil-buffer-fs--create)))
        (cl-letf (((symbol-function 'oil-buffer-fs--create)
                   (lambda (operation)
                     (oil-buffer-test--file target "external")
                     (funcall create operation))))
          (should-error (oil-buffer-fs-execute plan)
                        :type 'oil-buffer-apply-error))
        (should (equal (oil-buffer-test--content target) "external"))))))

(ert-deftest oil-buffer-newline-filenames-are-omitted-safely ()
  (oil-buffer-test--with-directory root
    (let ((newline-file (expand-file-name "one\ntwo" root))
          messages)
      (oil-buffer-test--file newline-file "keep")
      (let ((buffer
             (cl-letf (((symbol-function 'message)
                        (lambda (format-string &rest arguments)
                          (when format-string
                            (push (apply #'format format-string arguments)
                                  messages)))))
               (oil-buffer-test--open root))))
        (with-current-buffer buffer
          (should (= (length (oil-buffer--desired root)) 0))
          (goto-char (point-max))
          (insert "new\n")
          (should (equal (oil-buffer-test--changes root buffer)
                         '((create "new")))))
        (oil-buffer-test--save buffer))
      (should (string-match-p "omitted 1 entry" (car messages)))
      (should (equal (oil-buffer-test--content newline-file) "keep"))
      (should (file-exists-p (expand-file-name "new" root)))
      (should-not (file-exists-p (expand-file-name "one" root)))
      (should-not (file-exists-p (expand-file-name "two" root))))))

(ert-deftest oil-buffer-rename-preserves-content ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "old.txt" root) "payload")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer (oil-buffer-test--rename-line "new.txt"))
      (oil-buffer-test--save buffer))
    (should-not (file-exists-p (expand-file-name "old.txt" root)))
    (should (equal (oil-buffer-test--content (expand-file-name "new.txt" root))
                   "payload"))))

(ert-deftest oil-buffer-case-only-rename ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "README" root) "payload")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer (oil-buffer-test--rename-line "readme"))
      (oil-buffer-test--save buffer))
    (should (equal (oil-buffer-test--content
                    (expand-file-name "readme" root)) "payload"))
    (should (equal (directory-files root nil directory-files-no-dot-files-regexp t)
                   '("readme")))))

(ert-deftest oil-buffer-rename-updates-file-visiting-buffer ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "a" root) "hi")
    (let ((buffer (oil-buffer-test--open root))
          (visited (find-file-noselect (expand-file-name "a" root)))
          (target (expand-file-name "b" root)))
      (push visited oil-buffer-test--buffers)
      (with-current-buffer buffer
        (oil-buffer-test--rename-line "b")
        (oil-buffer-test--save buffer))
      (with-current-buffer visited
        (should (equal buffer-file-name target))
        (goto-char (point-max))
        (insert "!")
        (save-buffer))
      (should (equal (oil-buffer-test--content target) "hi!"))
      (should-not (file-exists-p (expand-file-name "a" root))))))

(ert-deftest oil-buffer-directory-rename-updates-nested-file-buffer ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "dir/x" root) "hi")
    (let ((buffer (oil-buffer-test--open root))
          (visited (find-file-noselect (expand-file-name "dir/x" root)))
          (target (expand-file-name "renamed/x" root)))
      (push visited oil-buffer-test--buffers)
      (with-current-buffer buffer
        (oil-buffer-test--rename-line "renamed/")
        (oil-buffer-test--save buffer))
      (with-current-buffer visited
        (should (equal buffer-file-name target))
        (goto-char (point-max))
        (insert "!")
        (save-buffer))
      (should (equal (oil-buffer-test--content target) "hi!"))
      (should-not (file-exists-p (expand-file-name "dir" root))))))

(ert-deftest oil-buffer-cyclic-rename-updates-original-file-buffers ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "a" root) "A")
    (oil-buffer-test--file (expand-file-name "b" root) "B")
    (let ((buffer (oil-buffer-test--open root))
          (visited-a (find-file-noselect (expand-file-name "a" root)))
          (visited-b (find-file-noselect (expand-file-name "b" root))))
      (push visited-a oil-buffer-test--buffers)
      (push visited-b oil-buffer-test--buffers)
      (with-current-buffer buffer
        (oil-buffer-test--rename-line "b" 0)
        (oil-buffer-test--rename-line "a" 1)
        (oil-buffer-test--save buffer))
      (with-current-buffer visited-a
        (should (equal buffer-file-name (expand-file-name "b" root)))
        (should (equal (buffer-string) "A")))
      (with-current-buffer visited-b
        (should (equal buffer-file-name (expand-file-name "a" root)))
        (should (equal (buffer-string) "B"))))))

(ert-deftest oil-buffer-delete-file-and-recursive-directory ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "dir/child.txt" root) "child")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (goto-char (point-min))
        (oil-buffer-test--delete-line))
      (oil-buffer-test--save buffer))
    (should-not (file-exists-p (expand-file-name "dir" root)))))

(ert-deftest oil-buffer-duplicate-line-copies ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "source.txt" root) "copy me")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (goto-char (point-min))
        (oil-buffer-test--copy-line)
        (goto-char (point-max))
        (yank)
        (oil-buffer-test--rename-line "copy.txt" 1))
      (oil-buffer-test--save buffer))
    (should (equal (oil-buffer-test--content (expand-file-name "source.txt" root)) "copy me"))
    (should (equal (oil-buffer-test--content (expand-file-name "copy.txt" root)) "copy me"))))

(ert-deftest oil-buffer-clean-source-copy-stays-copy ()
  (oil-buffer-test--with-directory root
    (let ((from (expand-file-name "from/" root))
          (to (expand-file-name "to/" root)))
      (make-directory to)
      (oil-buffer-test--file (expand-file-name "source.txt" from) "payload")
      (let ((source (oil-buffer-test--open from)))
        (with-current-buffer source (oil-buffer-test--copy-line))
        (let ((destination (oil-buffer-test--open to)))
          (with-current-buffer destination (yank))
          (oil-buffer-test--save destination)))
      (should (file-exists-p (expand-file-name "source.txt" from)))
      (should (equal (oil-buffer-test--content (expand-file-name "source.txt" to))
                     "payload")))))

(ert-deftest oil-buffer-dirty-cut-and-paste-is-move ()
  (oil-buffer-test--with-directory root
    (let ((from (expand-file-name "from/" root))
          (to (expand-file-name "to/" root)))
      (make-directory to)
      (oil-buffer-test--file (expand-file-name "move.txt" from) "payload")
      (let ((source (oil-buffer-test--open from)))
        (with-current-buffer source
          (goto-char (point-min))
          (oil-buffer-test--copy-line)
          (oil-buffer-test--delete-line))
        (let ((destination (oil-buffer-test--open to)))
          (with-current-buffer destination (yank))
          (oil-buffer-test--save destination)))
      (should-not (file-exists-p (expand-file-name "move.txt" from)))
      (should (equal (oil-buffer-test--content (expand-file-name "move.txt" to))
                     "payload")))))

(ert-deftest oil-buffer-cyclic-rename ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "a" root) "A")
    (oil-buffer-test--file (expand-file-name "b" root) "B")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (oil-buffer-test--rename-line "b" 0)
        (oil-buffer-test--rename-line "a" 1))
      (oil-buffer-test--save buffer))
    (should (equal (oil-buffer-test--content (expand-file-name "a" root)) "B"))
    (should (equal (oil-buffer-test--content (expand-file-name "b" root)) "A"))
    (should-not (directory-files root nil "\\`\\.oil-buffer-tmp-" t))))

(ert-deftest oil-buffer-rename-directory-and-create-inside-destination ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "a/x" root) "payload")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (oil-buffer-test--rename-line "b/")
        (goto-char (point-max))
        (insert "b/new\n"))
      (oil-buffer-test--save buffer))
    (should (equal (oil-buffer-test--content (expand-file-name "b/x" root))
                   "payload"))
    (should (file-exists-p (expand-file-name "b/new" root)))
    (should-not (file-exists-p (expand-file-name "a" root)))
    (should-not (directory-files root nil "\\`\\.oil-buffer-tmp-" t))))

(ert-deftest oil-buffer-move-then-copy-uses-current-source ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "a" root) "payload")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (goto-char (point-min))
        (oil-buffer-test--copy-line)
        (goto-char (point-max))
        (yank)
        (oil-buffer-test--rename-line "b" 0)
        (oil-buffer-test--rename-line "c" 1))
      (oil-buffer-test--save buffer))
    (should (equal (oil-buffer-test--content (expand-file-name "b" root))
                   "payload"))
    (should (equal (oil-buffer-test--content (expand-file-name "c" root))
                   "payload"))
    (should-not (file-exists-p (expand-file-name "a" root)))))

(ert-deftest oil-buffer-delete-and-recreate-name ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "same" root) "old")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (goto-char (point-min))
        (oil-buffer-test--delete-line)
        (insert "same\n"))
      (oil-buffer-test--save buffer))
    (should (equal (oil-buffer-test--content (expand-file-name "same" root)) ""))))

(ert-deftest oil-buffer-rejects-collision-before-mutation ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "a" root) "A")
    (oil-buffer-test--file (expand-file-name "b" root) "B")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (oil-buffer-test--rename-line "b")
        (oil-buffer-test--with-confirmation
          (should-error (oil-buffer-save) :type 'oil-buffer-error))
        (should (oil-buffer--dirty-p))))
    (should (equal (oil-buffer-test--content (expand-file-name "a" root)) "A"))
    (should (equal (oil-buffer-test--content (expand-file-name "b" root)) "B"))))

(ert-deftest oil-buffer-rejects-unsafe-paths ()
  (oil-buffer-test--with-directory root
    (dolist (name '("../escape" "/tmp/escape" "a//b" "a/./b" "./a"))
      (let ((buffer (oil-buffer-test--open root)))
        (with-current-buffer buffer
          (insert name "\n")
          (should-error (oil-buffer--desired root) :type 'oil-buffer-error))))))

(ert-deftest oil-buffer-rejects-damaged-or-embedded-identities ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "a" root))
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (oil-buffer-test--goto-first-entry)
        (delete-char 1)
        (should-error (oil-buffer--desired root) :type 'oil-buffer-error)))
    (let ((source (oil-buffer-test--open root)))
      (with-current-buffer source (oil-buffer-test--copy-line))
      (let ((destination (oil-buffer-test--open root)))
        (with-current-buffer destination
          (goto-char (point-max))
          (insert "prefix ")
          (yank)
          (should-error (oil-buffer--desired root) :type 'oil-buffer-error))))))

(ert-deftest oil-buffer-save-displays-full-plan-before-confirmation ()
  (oil-buffer-test--with-directory root
    (dotimes (index 30)
      (oil-buffer-test--file
       (expand-file-name (format "f%02d.txt" (1+ index)) root)))
    (let ((buffer (oil-buffer-test--open root))
          plan-buffer plan-text question read-only window-start)
      (with-current-buffer buffer
        (goto-char (point-min))
        (replace-string ".txt" ".md")
        (cl-letf (((symbol-function 'yes-or-no-p)
                   (lambda (prompt)
                     (setq question prompt)
                     (let ((window
                            (cl-find-if
                             (lambda (candidate)
                               (string-prefix-p
                                "*oil-buffer plan*"
                                (buffer-name (window-buffer candidate))))
                             (window-list))))
                       (when window
                         (setq plan-buffer (window-buffer window)
                               window-start (window-start window))
                         (with-current-buffer plan-buffer
                           (setq plan-text (buffer-string)
                                 read-only buffer-read-only))))
                     nil)))
          (should-error (oil-buffer-save) :type 'user-error))
        (should (oil-buffer--dirty-p)))
      (should (equal question "Apply 30 filesystem operation(s)? "))
      (should plan-buffer)
      (should read-only)
      (should (= window-start 1))
      (should (= (length (split-string plan-text "\n" t)) 60))
      (should (string-match-p "f01\\.txt" plan-text))
      (should (string-match-p "f30\\.md" plan-text))
      (should-not (buffer-live-p plan-buffer))
      (should (file-exists-p (expand-file-name "f01.txt" root)))
      (should-not (file-exists-p (expand-file-name "f01.md" root))))))

(ert-deftest oil-buffer-cancel-preserves-edits-and-disk ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "old" root) "old")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (oil-buffer-test--rename-line "new")
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
          (should-error (oil-buffer-save) :type 'user-error))
        (should (oil-buffer--dirty-p))))
    (should (file-exists-p (expand-file-name "old" root)))
    (should-not (file-exists-p (expand-file-name "new" root)))))

(ert-deftest oil-buffer-source-change-aborts-save ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "old" root) "old")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer (oil-buffer-test--rename-line "new"))
      (rename-file (expand-file-name "old" root) (expand-file-name "external" root))
      (with-current-buffer buffer
        (oil-buffer-test--with-confirmation
          (should-error (oil-buffer-save) :type 'oil-buffer-error))
        (should (oil-buffer--dirty-p))))
    (should (file-exists-p (expand-file-name "external" root)))
    (should-not (file-exists-p (expand-file-name "new" root)))))

(ert-deftest oil-buffer-unrelated-source-change-does-not-abort-save ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "a" root) "a")
    (oil-buffer-test--file (expand-file-name "b" root) "b")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer (oil-buffer-test--rename-line "c"))
      (delete-file (expand-file-name "b" root))
      (oil-buffer-test--save buffer))
    (should (equal (oil-buffer-test--content (expand-file-name "c" root)) "a"))
    (should-not (file-exists-p (expand-file-name "b" root)))))

(ert-deftest oil-buffer-move-target-identity-controls-collision ()
  (oil-buffer-test--with-directory root
    (let* ((source (expand-file-name "README" root))
           (target (expand-file-name "readme" root))
           (operation (list :op 'move :source source :target target :kind 'file))
           (vacated (list source))
           (identities (make-hash-table :test 'equal)))
      (puthash source '(1 2) identities)
      (puthash target '(1 2) identities)
      (cl-letf (((symbol-function 'oil-buffer-model-exists-p)
                 (lambda (path) (and (gethash path identities) t)))
                ((symbol-function 'oil-buffer-model-current-identity)
                 (lambda (path) (gethash path identities))))
        (oil-buffer-plan--validate-targets (list operation) vacated)
        (oil-buffer-fs--validate
         (list :operations (list operation) :preconditions nil :vacated vacated))
        (puthash target '(1 3) identities)
        (should-error (oil-buffer-plan--validate-targets (list operation) vacated)
                      :type 'oil-buffer-error)
        (should-error (oil-buffer-fs--validate
                       (list :operations (list operation)
                             :preconditions nil :vacated vacated))
                      :type 'oil-buffer-error)))))

(ert-deftest oil-buffer-destination-race-aborts-execution ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "old" root) "old")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer (oil-buffer-test--rename-line "new"))
      (let ((plan (oil-buffer--plan (list buffer))))
        (oil-buffer-test--file (expand-file-name "new" root) "external")
        (should-error (oil-buffer-fs-execute plan) :type 'oil-buffer-error)))
    (should (equal (oil-buffer-test--content (expand-file-name "old" root)) "old"))
    (should (equal (oil-buffer-test--content (expand-file-name "new" root)) "external"))))

(ert-deftest oil-buffer-evil-insert-return-adds-an-editable-line ()
  (skip-unless (locate-library "evil"))
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "existing" root) "payload")
    (let ((buffer (oil-buffer-test--open root)))
      (setq evil-mode-buffers nil)
      (require 'evil)
      (with-current-buffer buffer
        (evil-local-mode 1)
        (evil-normal-state)
        (oil-buffer-test--goto-first-entry)
        (end-of-line)
        (execute-kbd-macro (kbd "a"))
        (execute-kbd-macro (kbd "RET"))
        (execute-kbd-macro (kbd "created"))
        (execute-kbd-macro (kbd "<escape>"))
        (should (derived-mode-p 'oil-buffer-mode))
        (should (= (length (oil-buffer--desired root)) 2))
        (oil-buffer-test--with-confirmation
          (execute-kbd-macro (kbd ":w RET")))))
    (should (file-exists-p (expand-file-name "existing" root)))
    (should (file-exists-p (expand-file-name "created" root)))))

(ert-deftest oil-buffer-evil-yank-rename-keeps-token-concealed ()
  (skip-unless (locate-library "evil"))
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "source" root) "payload")
    (let ((buffer (oil-buffer-test--open root)))
      (setq evil-mode-buffers nil)
      (require 'evil)
      (with-current-buffer buffer
        (evil-local-mode 1)
        (evil-normal-state)
        (oil-buffer-test--goto-first-entry)
        (execute-kbd-macro (kbd "yyp"))
        (oil-buffer-test--goto-first-entry)
        (forward-line 1)
        (should (eq (get-text-property (point) 'invisible) 'oil-buffer-id))
        (execute-kbd-macro (kbd "ciwcopy"))
        (execute-kbd-macro (kbd "<escape>"))
        (oil-buffer-test--with-confirmation
          (execute-kbd-macro (kbd ":w RET")))))
    (should (file-exists-p (expand-file-name "source" root)))
    (should (file-exists-p (expand-file-name "copy" root)))))

(ert-deftest oil-buffer-evil-return-visits-file ()
  (skip-unless (locate-library "evil"))
  (oil-buffer-test--with-directory root
    (let ((path (expand-file-name "file.txt" root)))
      (oil-buffer-test--file path "payload")
      (let ((buffer (oil-buffer-test--open root)) visited)
        (setq evil-mode-buffers nil)
        (require 'evil)
        (with-current-buffer buffer
          (evil-local-mode 1)
          (evil-normal-state)
          (oil-buffer-test--goto-first-entry)
          (execute-kbd-macro (kbd "RET"))
          (setq visited (current-buffer))
          (should (equal buffer-file-name path))
          (should-not (derived-mode-p 'oil-buffer-mode)))
        (when (buffer-live-p visited)
          (let ((kill-buffer-query-functions nil))
            (kill-buffer visited)))))))

(ert-deftest oil-buffer-evil-return-enters-directory-and-parent ()
  (skip-unless (locate-library "evil"))
  (oil-buffer-test--with-directory root
    (make-directory (expand-file-name "child" root))
    (let ((buffer (oil-buffer-test--open root)))
      (setq evil-mode-buffers nil)
      (require 'evil)
      (with-current-buffer buffer
        (evil-local-mode 1)
        (evil-normal-state)
        (oil-buffer-test--goto-first-entry)
        (execute-kbd-macro (kbd "RET"))
        (should (derived-mode-p 'oil-buffer-mode))
        (should (equal (plist-get oil-buffer--state :root)
                       (oil-buffer-model-root (expand-file-name "child" root))))
        (push (current-buffer) oil-buffer-test--buffers)
        (goto-char (point-min))
        (should (get-text-property (point) 'oil-buffer-parent))
        (execute-kbd-macro (kbd "RET"))
        (should (derived-mode-p 'oil-buffer-mode))
        (should (equal (plist-get oil-buffer--state :root)
                       (oil-buffer-model-root root)))
        (push (current-buffer) oil-buffer-test--buffers)))))

(ert-deftest oil-buffer-evil-setup-is-oil-buffer-only ()
  (skip-unless (locate-library "evil"))
  (setq evil-mode-buffers nil)
  (require 'evil)
  ;; Simulates the after-load hook running before the mode map exists.
  (let ((oil-buffer-mode-map nil))
    (with-temp-buffer
      (oil-buffer--setup-evil)
      (should-not (derived-mode-p 'oil-buffer-mode)))))

(ert-deftest oil-buffer-evil-write-uses-oil-save ()
  (skip-unless (locate-library "evil"))
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "old" root) "payload")
    (let ((buffer (oil-buffer-test--open root)))
      ;; Exercise the after-load hook as well as Evil's actual Ex command.
      (setq evil-mode-buffers nil)
      (require 'evil)
      (with-current-buffer buffer
        (evil-local-mode 1)
        (evil-normal-state)
        (oil-buffer-test--goto-first-entry)
        (execute-kbd-macro (kbd "ciwnew"))
        (execute-kbd-macro (kbd "<escape>"))
        (oil-buffer-test--with-confirmation
          (execute-kbd-macro (kbd ":w RET")))))
    (should (file-exists-p (expand-file-name "new" root)))
    (should-not (file-exists-p (expand-file-name "old" root)))))

(ert-deftest oil-buffer-yanked-token-remains-concealed ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "source" root))
    (with-current-buffer (oil-buffer-test--open root)
      (oil-buffer-test--goto-first-entry)
      (oil-buffer-test--copy-line)
      (goto-char (point-max))
      (yank)
      (oil-buffer-test--goto-first-entry)
      (forward-line 1)
      (should (get-text-property (point) 'oil-buffer-id))
      (should (eq (get-text-property (point) 'invisible) 'oil-buffer-id)))))

(ert-deftest oil-buffer-execution-failure-keeps-dirty-buffer ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "source" root) "payload")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (goto-char (point-min))
        (oil-buffer-test--copy-line)
        (goto-char (point-max))
        (yank)
        (oil-buffer-test--rename-line "copy" 1)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                  ((symbol-function 'oil-buffer-fs--copy)
                   (lambda (&rest _) (error "injected copy failure"))))
          (should-error (oil-buffer-save) :type 'oil-buffer-error))
        (should (oil-buffer--dirty-p))))
    (should (file-exists-p (expand-file-name "source" root)))
    (should-not (file-exists-p (expand-file-name "copy" root)))))

(ert-deftest oil-buffer-failure-restores-unfinished-moves-and-reports-operations ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "a" root) "A")
    (oil-buffer-test--file (expand-file-name "c" root) "C")
    (let ((buffer (oil-buffer-test--open root))
          (a (expand-file-name "a" root))
          (b (expand-file-name "b" root))
          (c (expand-file-name "c" root))
          (z (expand-file-name "z" root))
          (new (expand-file-name "locked/new" root)))
      (with-current-buffer buffer
        (oil-buffer-test--rename-line "b" 0)
        (oil-buffer-test--rename-line "z" 1)
        (goto-char (point-max))
        (insert "locked/new\n")
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                  ((symbol-function 'oil-buffer-fs--create)
                   (lambda (&rest _) (error "injected create failure"))))
          (let ((err (should-error (oil-buffer-save) :type 'oil-buffer-error)))
            (should (string-match-p
                     (regexp-quote (format "Failed operation:\nCREATE  %s" new))
                     (error-message-string err)))
            (should (string-match-p
                     (regexp-quote (format "MOVE    %s\n   ->   %s" a b))
                     (error-message-string err)))
            (should-not (string-match-p
                         (regexp-quote (format "MOVE    %s" c))
                         (error-message-string err)))
            (should (string-match-p "Unrecovered temporary paths:\nNone"
                                    (error-message-string err)))))
        (should (oil-buffer--dirty-p)))
      (should-not (file-exists-p a))
      (should (equal (oil-buffer-test--content b) "A"))
      (should (equal (oil-buffer-test--content c) "C"))
      (should-not (file-exists-p z))
      (should-not (file-exists-p new))
      (should-not (directory-files root nil "\\`\\.oil-buffer-tmp-" t)))))

(ert-deftest oil-buffer-relocation-failure-restores-moved-sources ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "a" root) "A")
    (oil-buffer-test--file (expand-file-name "c" root) "C")
    (let ((buffer (oil-buffer-test--open root))
          (rename (symbol-function 'rename-file))
          (a (expand-file-name "a" root))
          (b (expand-file-name "b" root))
          (c (expand-file-name "c" root))
          (z (expand-file-name "z" root)))
      (with-current-buffer buffer
        (oil-buffer-test--rename-line "b" 0)
        (oil-buffer-test--rename-line "z" 1)
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t))
                  ((symbol-function 'rename-file)
                   (lambda (source target &optional ok-if-exists)
                     (if (equal source c)
                         (error "injected relocation failure")
                       (funcall rename source target ok-if-exists)))))
          (let ((err (should-error (oil-buffer-save) :type 'oil-buffer-error)))
            (should (string-match-p "Completed operations:\nNone"
                                    (error-message-string err)))))
        (should (oil-buffer--dirty-p)))
      (should (equal (oil-buffer-test--content a) "A"))
      (should-not (file-exists-p b))
      (should (equal (oil-buffer-test--content c) "C"))
      (should-not (file-exists-p z))
      (should-not (directory-files root nil "\\`\\.oil-buffer-tmp-" t)))))

(ert-deftest oil-buffer-symlink-rename-copy-delete-do-not-touch-target ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "target" root) "target")
    (make-symbolic-link "target" (expand-file-name "link" root))
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (oil-buffer-test--goto-first-entry)
        (while (not (equal (file-name-nondirectory
                            (plist-get (oil-buffer--line-entry root 1) :path)) "link"))
          (forward-line 1))
        (oil-buffer-test--copy-line)
        (oil-buffer-test--rename-line "renamed")
        (oil-buffer-test--save buffer))
      (should (equal (file-symlink-p (expand-file-name "renamed" root)) "target"))
      (let ((fresh (oil-buffer-test--open root)))
        (with-current-buffer fresh
          (oil-buffer-test--goto-first-entry)
          (while (not (equal (file-name-nondirectory
                              (plist-get (oil-buffer--line-entry root 1) :path)) "renamed"))
            (forward-line 1))
          (oil-buffer-test--delete-line)
          (oil-buffer-test--save fresh)))
      (should (file-exists-p (expand-file-name "target" root)))
      (should-not (file-symlink-p (expand-file-name "renamed" root))))))

(ert-deftest oil-buffer-hidden-toggle-is-clean-only ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "visible" root))
    (oil-buffer-test--file (expand-file-name ".hidden" root))
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (should (= (length (oil-buffer--desired root)) 1))
        (oil-buffer-toggle-hidden)
        (should (= (length (oil-buffer--desired root)) 2))
        (insert "dirty\n")
        (should-error (oil-buffer-toggle-hidden) :type 'user-error)))))

(ert-deftest oil-buffer-open-reuses-dirty-directory-buffer ()
  (oil-buffer-test--with-directory root
    (make-directory (expand-file-name "sub" root))
    (oil-buffer-test--file (expand-file-name "a" root))
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (oil-buffer-test--goto-first-entry)
        (forward-line 1)
        (oil-buffer-test--delete-line)
        (oil-buffer-test--goto-first-entry)
        (oil-buffer-visit)
        (push (current-buffer) oil-buffer-test--buffers)
        (goto-char (point-min))
        (oil-buffer-visit)
        (should (eq buffer (current-buffer)))
        (should (oil-buffer--dirty-p))
        (goto-char (point-max))
        (insert "b\n"))
      (oil-buffer-test--save buffer))
    (should-not (file-exists-p (expand-file-name "a" root)))
    (should (file-exists-p (expand-file-name "b" root)))))

(ert-deftest oil-buffer-open-reuses-symlinked-directory-buffer ()
  (oil-buffer-test--with-directory root
    (let ((real (expand-file-name "real" root))
          (alias (expand-file-name "alias" root)))
      (make-directory real)
      (make-symbolic-link "real" alias)
      (let ((buffer (oil-buffer-test--open real)))
        (should (eq buffer (oil-buffer-test--open alias)))))))

(ert-deftest oil-buffer-save-buffer-entry-point ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "old" root) "payload")
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (oil-buffer-test--rename-line "new")
        (oil-buffer-test--with-confirmation (save-buffer))
        (should-not (oil-buffer--dirty-p))))
    (should (file-exists-p (expand-file-name "new" root)))))

(ert-deftest oil-buffer-parent-row-is-synthetic ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "file" root))
    (with-current-buffer (oil-buffer-test--open root)
      (goto-char (point-min))
      (should (get-text-property (point) 'oil-buffer-parent))
      (should-not (oil-buffer--line-entry root 1))
      (should (= (length (oil-buffer--desired root)) 1))
      (insert "changed-")
      (should-error (oil-buffer--desired root) :type 'oil-buffer-error))))

(ert-deftest oil-buffer-printable-keys-remain-editable ()
  (oil-buffer-test--with-directory root
    (with-current-buffer (oil-buffer-test--open root)
      (should-not (lookup-key oil-buffer-mode-map "q"))
      (should-not (lookup-key oil-buffer-mode-map "-")))))

(ert-deftest oil-buffer-rejects-nested-edit-under-relocated-directory ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "dir/child" root) "payload")
    (oil-buffer-test--file (expand-file-name "other" root))
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (oil-buffer-test--rename-line "moved" 0)
        (goto-char (point-max))
        (insert "dir/new-file\n")
        (oil-buffer-test--with-confirmation
          (should-error (oil-buffer-save) :type 'oil-buffer-error))))
    (should (file-exists-p (expand-file-name "dir/child" root)))
    (should-not (file-exists-p (expand-file-name "dir/new-file" root)))))

(ert-deftest oil-buffer-rejects-nested-edit-under-copied-directory ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "dir/x" root) "payload")
    (let ((parent (oil-buffer-test--open root)))
      (with-current-buffer parent
        (goto-char (point-min))
        (oil-buffer-test--copy-line)
        (goto-char (point-max))
        (yank)
        (oil-buffer-test--rename-line "dir2/" 1))
      (let ((child (oil-buffer-test--open (expand-file-name "dir" root))))
        (with-current-buffer child
          (oil-buffer-test--rename-line "y")
          (oil-buffer-test--with-confirmation
            (should-error (oil-buffer-save) :type 'oil-buffer-error))
          (should (oil-buffer--dirty-p)))
        (should (oil-buffer--dirty-p parent))))
    (should (file-exists-p (expand-file-name "dir/x" root)))
    (should-not (file-exists-p (expand-file-name "dir/y" root)))
    (should-not (file-exists-p (expand-file-name "dir2" root)))
    (should-not (directory-files (expand-file-name "dir" root)
                                 nil "\\`\\.oil-buffer-tmp-" t))))

(ert-deftest oil-buffer-recursive-directory-copy-preserves-tree ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "dir/sub/child" root) "payload")
    (make-symbolic-link "sub/child" (expand-file-name "dir/link" root))
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (goto-char (point-min))
        (oil-buffer-test--copy-line)
        (goto-char (point-max))
        (yank)
        (oil-buffer-test--rename-line "copy" 1))
      (oil-buffer-test--save buffer))
    (should (equal (oil-buffer-test--content (expand-file-name "copy/sub/child" root))
                   "payload"))
    (should (equal (file-symlink-p (expand-file-name "copy/link" root)) "sub/child"))
    (should (file-exists-p (expand-file-name "dir/sub/child" root)))))

(ert-deftest oil-buffer-symlink-copy-and-broken-rename-preserve-link-text ()
  (oil-buffer-test--with-directory root
    (make-symbolic-link "missing" (expand-file-name "broken" root))
    (oil-buffer-test--file (expand-file-name "target" root))
    (make-symbolic-link "target" (expand-file-name "link" root))
    (let ((buffer (oil-buffer-test--open root)))
      (with-current-buffer buffer
        (goto-char (point-min))
        (oil-buffer-test--rename-line "renamed-broken" 0)
        (oil-buffer-test--goto-first-entry)
        (while (not (equal (file-name-nondirectory
                            (plist-get (oil-buffer--line-entry root 1) :path)) "link"))
          (forward-line 1))
        (oil-buffer-test--copy-line)
        (goto-char (point-max))
        (yank)
        (oil-buffer-test--rename-line "copied-link" 3))
      (oil-buffer-test--save buffer))
    (should (equal (file-symlink-p (expand-file-name "renamed-broken" root)) "missing"))
    (should (equal (file-symlink-p (expand-file-name "copied-link" root)) "target"))
    (should (file-symlink-p (expand-file-name "link" root)))))

(ert-deftest oil-buffer-destination-symlink-cannot-escape-root ()
  (oil-buffer-test--with-directory root
    (let ((inside (expand-file-name "inside/" root))
          (outside (expand-file-name "outside/" root)))
      (make-directory inside)
      (make-directory outside)
      (make-symbolic-link outside (expand-file-name "link" inside))
      (with-current-buffer (oil-buffer-test--open inside)
        (insert "link/escape\n")
        (should-error (oil-buffer--desired inside) :type 'oil-buffer-error)))))

(ert-deftest oil-buffer-destination-parent-cannot-be-file ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "parent" root))
    (with-current-buffer (oil-buffer-test--open root)
      (goto-char (point-max))
      (insert "parent/child\n")
      (should-error (oil-buffer--desired root) :type 'oil-buffer-error))))

(ert-deftest oil-buffer-target-validation-rejects-file-parent-in-either-order ()
  (oil-buffer-test--with-directory root
    (let ((parent (list :op 'create :target (expand-file-name "parent" root)
                        :kind 'file))
          (child (list :op 'create :target (expand-file-name "parent/child" root)
                       :kind 'file)))
      (dolist (operations (list (list parent child) (list child parent)))
        (should-error (oil-buffer-plan--validate-targets operations nil)
                      :type 'oil-buffer-error)))))

(ert-deftest oil-buffer-target-validation-is-not-pairwise ()
  (oil-buffer-test--with-directory root
    (let ((ancestor-p (symbol-function 'oil-buffer-plan--ancestor-p))
          (limit 4000)
          (calls 0)
          operations)
      (dotimes (index 2000)
        (push (list :op 'create
                    :target (expand-file-name (format "f%04d" index) root)
                    :kind 'file)
              operations))
      (cl-letf (((symbol-function 'oil-buffer-plan--ancestor-p)
                 (lambda (ancestor path)
                   (setq calls (1+ calls))
                   (when (> calls limit)
                     (error "Pairwise target validation"))
                   (funcall ancestor-p ancestor path))))
        (oil-buffer-plan--validate-targets operations nil))
      (should (<= calls limit)))))

(ert-deftest oil-buffer-success-closes-buffer-whose-root-was-renamed ()
  (oil-buffer-test--with-directory root
    (make-directory (expand-file-name "parent/child" root) t)
    (let* ((child (oil-buffer-test--open (expand-file-name "parent/child" root)))
           (parent (oil-buffer-test--open root)))
      (with-current-buffer parent (oil-buffer-test--rename-line "renamed"))
      (oil-buffer-test--save parent)
      (should-not (buffer-live-p child))
      (should (file-directory-p (expand-file-name "renamed/child" root))))))

(ert-deftest oil-buffer-quit-confirms-only-once ()
  (oil-buffer-test--with-directory root
    (let ((buffer (oil-buffer-test--open root))
          (prompts 0))
      (with-current-buffer buffer
        (insert "new\n")
        (cl-letf (((symbol-function 'yes-or-no-p)
                   (lambda (&rest _) (setq prompts (1+ prompts)) t)))
          (oil-buffer-quit)))
      (should (= prompts 1))
      (should-not (buffer-live-p buffer)))))

(ert-deftest oil-buffer-save-buffer-cancel-stays-dirty ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (expand-file-name "old" root))
    (with-current-buffer (oil-buffer-test--open root)
      (oil-buffer-test--rename-line "new")
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
        (should-error (save-buffer) :type 'user-error))
      (should (oil-buffer--dirty-p)))
    (should (file-exists-p (expand-file-name "old" root)))
    (should-not (file-exists-p (expand-file-name "new" root)))))

;; Entries literally named `~' must never resolve to a home directory.

(defmacro oil-buffer-test--with-tilde-entry (work home &rest body)
  "Run BODY with a directory WORK that contains a directory named `~'.
HOME is a temporary stand-in for $HOME, so a regression cannot reach the
real one."
  (declare (indent 2) (debug t))
  `(oil-buffer-test--with-directory root
     (let ((,work (concat root "work/"))
           (,home (concat root "home/")))
       (oil-buffer-test--file (concat ,work "~/inner") "inner")
       (oil-buffer-test--file (concat ,home "precious") "payload")
       (with-environment-variables (("HOME" ,home))
         ;; Stop before touching anything unless the stand-in is in effect.
         (should (file-equal-p "~" ,home))
         ,@body
         (should (equal (directory-files ,home nil
                                         directory-files-no-dot-files-regexp)
                        '("precious")))))))

(ert-deftest oil-buffer-tilde-names-are-literal ()
  (oil-buffer-test--with-directory root
    (make-directory (concat root "~"))
    (make-directory (concat root "~root"))
    (should (equal (mapcar (lambda (entry) (plist-get entry :path))
                           (oil-buffer-model-snapshot root))
                   (list (concat root "~") (concat root "~root"))))))

(ert-deftest oil-buffer-tilde-entry-is-untouched-by-other-edits ()
  (oil-buffer-test--with-tilde-entry work home
    (let ((buffer (oil-buffer-test--open work)))
      (with-current-buffer buffer
        (goto-char (point-max))
        (insert "new\n"))
      (oil-buffer-test--save buffer))
    (should (file-exists-p (concat work "new")))
    (should (file-exists-p (concat work "~/inner")))))

(ert-deftest oil-buffer-tilde-entry-delete-spares-home ()
  (oil-buffer-test--with-tilde-entry work home
    (let ((buffer (oil-buffer-test--open work)))
      (with-current-buffer buffer
        (oil-buffer-test--goto-first-entry)
        (oil-buffer-test--delete-line))
      (oil-buffer-test--save buffer))
    (should-not (file-exists-p (concat work "~")))))

(ert-deftest oil-buffer-tilde-entry-rename-spares-home ()
  (oil-buffer-test--with-tilde-entry work home
    (let ((buffer (oil-buffer-test--open work)))
      (with-current-buffer buffer (oil-buffer-test--rename-line "renamed"))
      (oil-buffer-test--save buffer))
    (should-not (file-exists-p (concat work "~")))
    (should (file-exists-p (concat work "renamed/inner")))))

(ert-deftest oil-buffer-tilde-entry-copies-between-directories ()
  (oil-buffer-test--with-tilde-entry work home
    (let ((other (file-name-as-directory (concat work "other"))))
      (make-directory other)
      (with-current-buffer (oil-buffer-test--open work)
        (oil-buffer-test--goto-first-entry)
        (forward-line 1)
        (oil-buffer-test--copy-line))
      (let ((destination (oil-buffer-test--open other)))
        (with-current-buffer destination (yank))
        (oil-buffer-test--save destination))
      (should (file-exists-p (concat work "~/inner")))
      (should (file-exists-p (concat other "~/inner"))))))

(ert-deftest oil-buffer-recursive-copy-keeps-tilde-child ()
  (oil-buffer-test--with-tilde-entry work home
    (oil-buffer-test--file (concat work "dir/~/child") "child")
    (let ((buffer (oil-buffer-test--open work)))
      (with-current-buffer buffer
        (oil-buffer-test--goto-first-entry)
        (oil-buffer-test--copy-line)
        (goto-char (point-max))
        (yank)
        (oil-buffer-test--rename-line "copy" 2))
      (oil-buffer-test--save buffer))
    (should (equal (oil-buffer-test--content (concat work "copy/~/child"))
                   "child"))))

(ert-deftest oil-buffer-visit-tilde-entry-opens-it ()
  (oil-buffer-test--with-tilde-entry work home
    (with-current-buffer (oil-buffer-test--open work)
      (oil-buffer-test--goto-first-entry)
      (oil-buffer-visit)
      (push (current-buffer) oil-buffer-test--buffers)
      (should (equal (plist-get oil-buffer--state :root)
                     (concat work "~/"))))))

(ert-deftest oil-buffer-rejects-typed-tilde-paths ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (concat root "file"))
    (dolist (name '("~" "~/notes.txt"))
      ;; Reused buffers retain staged edits, so isolate each validation case.
      (with-current-buffer (oil-buffer-test--open root)
        (oil-buffer--reload)
        (insert name "\n")
        (should-error (oil-buffer--desired root) :type 'oil-buffer-error))
      (with-current-buffer (oil-buffer-test--open root)
        (oil-buffer--reload)
        (oil-buffer-test--rename-line name)
        (should-error (oil-buffer--desired root) :type 'oil-buffer-error)))))

;; Line edits typed as real keys.  Point rests between a row's hidden ID and its
;; name, so these can separate the two in ways that raw text edits cannot.

(ert-deftest oil-buffer-line-keys-change-the-rows-they-show ()
  (pcase-dolist
      (`(,keys . ,changes)
       '(;; Delete.
         ("C-a C-SPC C-n C-w" (delete "a"))
         ("C-a C-SPC C-n DEL" (delete "a"))
         ("C-a C-SPC C-n C-n C-w" (delete "a") (delete "b"))
         ("C-a C-SPC M-> DEL" (delete "a") (delete "b") (delete "c"))
         ("C-a C-k C-k" (delete "a"))
         ("C-a C-k C-k C-k C-k" (delete "a") (delete "b"))
         ("C-n C-n C-a C-k C-k" (delete "c"))
         ;; Reorder.  Rows moved within a listing change nothing.
         ("C-a C-SPC C-n C-w C-n C-a C-y")
         ("C-a C-k C-k C-n C-a C-y")
         ("C-a C-k C-k C-k C-k C-n C-y")
         ("C-a C-k C-k C-k C-k C-y C-y")
         ;; Copy.
         ("C-a C-SPC C-n M-w M-> C-y C-p C-a C-k new" (copy "a" "new"))
         ("C-a C-SPC C-n M-w C-n C-a C-y C-p C-a C-k new" (copy "a" "new"))
         ("C-a C-k C-k C-y C-y C-p C-a C-k new" (copy "a" "new"))
         ;; Paste, then replace the pasted row with an older one.
         ("C-a C-k C-k C-a C-k C-k C-a C-y M-y" (delete "b"))
         ;; Add a row.
         ("C-n C-a C-o new" (create "new"))
         ("C-n C-a new C-j" (create "new"))
         ("C-e C-j new" (create "new"))
         ;; Rename.
         ("C-a C-k new" (move "a" "new"))
         ("C-a new-" (move "a" "new-a"))
         ("C-a C-k new C-a C-o x" (move "a" "new") (create "x"))
         ;; A killed name is plain text; it does not bring its ID along.
         ("C-a C-k new C-n C-e C-y" (move "b" "ba") (move "a" "new"))
         ;; A name cut in two keeps its ID on the first part.
         ("C-a C-k new C-b C-j" (move "a" "ne") (create "w"))
         ;; Editing backwards from the start of a name leaves its row alone.
         ("C-n C-a DEL DEL DEL DEL DEL DEL DEL DEL DEL DEL DEL DEL")
         ("C-n C-a M-DEL")
         ("C-a C-k new C-b M-0 C-k" (move "a" "w"))
         ;; Undo.
         ("C-a C-SPC C-n C-w C-/")
         ("C-n C-a C-o C-/")
         ;; Repairs must not get in the way of undoing further back.
         ("C-e C-j new C-p C-e C-d C-/ C-/ C-/")))
    (oil-buffer-test--with-directory root
      (dolist (name '("a" "b" "c"))
        (oil-buffer-test--file (concat root name) name))
      (let ((buffer (oil-buffer-test--open root))
            (kill-ring nil))
        (ert-info ((format "Keys: %s" keys))
          (oil-buffer-test--type buffer keys)
          (should (equal (oil-buffer-test--changes root buffer) changes)))))))

(ert-deftest oil-buffer-cut-line-deletes-that-file ()
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (concat root "a") "A")
    (oil-buffer-test--file (concat root "b") "B")
    (let ((buffer (oil-buffer-test--open root)))
      (oil-buffer-test--type buffer "C-a C-SPC C-n C-w")
      (oil-buffer-test--save buffer))
    (should-not (file-exists-p (concat root "a")))
    (should (equal (oil-buffer-test--content (concat root "b")) "B"))))

(ert-deftest oil-buffer-killed-lines-move-between-directories ()
  (dolist (keys '("C-a C-k C-k C-k C-k" "C-a C-SPC C-n C-n C-w"))
    (oil-buffer-test--with-directory root
      (oil-buffer-test--file (concat root "from/a"))
      (oil-buffer-test--file (concat root "from/b"))
      (oil-buffer-test--file (concat root "to/c"))
      (let ((from (oil-buffer-test--open (concat root "from/")))
            (to (oil-buffer-test--open (concat root "to/"))))
        (oil-buffer-test--type from keys)
        (oil-buffer-test--type to "C-a C-y")
        (should (equal (oil-buffer-test--changes root from to)
                       '((move "from/a" "to/a") (move "from/b" "to/b"))))))))

(ert-deftest oil-buffer-rejects-name-under-another-id ()
  "A row whose ID and name disagree is refused, however it came about."
  (oil-buffer-test--with-directory root
    (oil-buffer-test--file (concat root "a"))
    (oil-buffer-test--file (concat root "b"))
    (with-current-buffer (oil-buffer-test--open root)
      (oil-buffer-test--goto-first-entry)
      ;; What cutting a line used to leave behind: the ID of "a" before "b".
      (delete-region (oil-buffer--name-start (point))
                     (oil-buffer--name-start (line-beginning-position 2)))
      (should-error (oil-buffer--desired root) :type 'oil-buffer-error))))

(ert-deftest oil-buffer-evil-line-keys-change-the-rows-they-show ()
  (skip-unless (locate-library "evil"))
  (setq evil-mode-buffers nil)
  (require 'evil)
  (pcase-dolist
      (`(,keys . ,changes)
       '(("d d" (delete "a"))
         ("d d p")
         ("y y P c i w new <escape>" (copy "a" "new"))
         ("j O new <escape>" (create "new"))
         ("j I new RET <escape>" (create "new"))
         ("j I DEL DEL DEL DEL DEL DEL DEL DEL DEL DEL DEL <escape>")
         ("j 0 X")))
    (oil-buffer-test--with-directory root
      (dolist (name '("a" "b" "c"))
        (oil-buffer-test--file (concat root name) name))
      (let ((buffer (oil-buffer-test--open root)))
        (with-current-buffer buffer
          (evil-local-mode 1)
          (evil-normal-state))
        (ert-info ((format "Keys: %s" keys))
          (oil-buffer-test--type buffer keys)
          (should (equal (oil-buffer-test--changes root buffer) changes)))))))

(ert-deftest oil-buffer-loads-after-evil ()
  "Most configurations load Evil first, which this suite does not."
  (skip-unless (locate-library "evil"))
  (with-temp-buffer
    (let ((status (call-process
                   (expand-file-name invocation-name invocation-directory)
                   nil t nil "--batch" "--quick"
                   "-L" (file-name-directory (locate-library "oil-buffer"))
                   "-L" (file-name-directory (locate-library "evil"))
                   "--eval" "(progn (require 'evil) (require 'oil-buffer))"
                   "--eval" "(unless (featurep 'oil-buffer-evil) (error \"No Evil support\"))")))
      (ert-info ((buffer-string))
        (should (equal status 0))))))

(provide 'oil-buffer-test)
;;; oil-buffer-test.el ends here
