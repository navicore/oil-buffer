;;; oil-buffer-rows.el --- Keep hidden IDs with their names while editing -*- lexical-binding: t; -*-

;; Copyright (C) 2026 navicore
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A row is a hidden ID and then a name, and point rests between the two.  Line
;; edits can therefore leave an ID behind, or take the next row's.  So a name
;; also carries its ID, as the text property `oil-buffer-name-id'.  After each
;; command, changed rows get back the ID that their name carries.  Changes to
;; that property stay out of the undo history, or they would interrupt undo.

;;; Code:

(require 'oil-buffer-view)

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

(defun oil-buffer--constrain-cursor ()
  "Keep point out of a hidden identity token after interactive commands."
  (when (and (not (eobp)) (> (line-end-position) (line-beginning-position)))
    (let ((start (oil-buffer--name-start (point))))
      (when (< (point) start) (goto-char start)))))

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

(provide 'oil-buffer-rows)
;;; oil-buffer-rows.el ends here
