;;; kubel-humio.el --- Humio/LogScale porcelain for kubel -*- lexical-binding: t; -*-

;; Copyright (C) 2026, noonker

;; This file is NOT part of Emacs.

;; This  program is  free  software; you  can  redistribute it  and/or
;; modify it  under the  terms of  the GNU  General Public  License as
;; published by the Free Software  Foundation; either version 2 of the
;; License, or (at your option) any later version.

;; This program is distributed in the hope that it will be useful, but
;; WITHOUT  ANY  WARRANTY;  without   even  the  implied  warranty  of
;; MERCHANTABILITY or FITNESS  FOR A PARTICULAR PURPOSE.   See the GNU
;; General Public License for more details.

;; You should have  received a copy of the GNU  General Public License
;; along  with  this program;  if  not,  write  to the  Free  Software
;; Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA 02111-1307
;; USA

;; Version: 1.0
;; Author: noonker
;; Keywords: kubernetes k8s tools processes humio logscale
;; URL: https://github.com/abrochard/kubel
;; License: GNU General Public License >= 3
;; Package-Requires: ((kubel "1.0") (transient "0.1.0") (dash "2.12.0") (emacs "25.3"))

;;; Commentary:

;; Manage Humio/CrowdStrike Falcon LogScale from a kubel-style buffer,
;; using the `humioctl' CLI.  In kubel-humio buffers, the context is the
;; humioctl profile and the namespace is the target repository.

;;; Usage:

;; M-x kubel-humio
;;
;; Lists Humio repositories of the current profile.  Use `R' to switch to
;; views, alerts, parsers, packages, ingest-tokens, or users.  Repo-scoped
;; resources (alerts, parsers, packages, ingest-tokens) require a repository
;; to be set with `n'.

;;; Shortcuts:

;; On the kubel-humio screen, place your cursor on a resource
;;
;; enter => resource details (on repos: navigate into the repository)
;; s => search popup (run a LogScale query in the current repository)
;; a => actions popup (cluster status)
;; k => delete popup
;; C => set profile
;; n => set repository
;; R => set resource type
;; f, M-n, M-p, m, u, M, U, c, $, b, q => as in kubel

;;; Code:

(require 'kubel)

(defcustom kubel-humio-program "humioctl"
  "Humioctl binary path."
  :type '(file :must-match t)
  :group 'kubel)

(defconst kubel-humio--global-resources
  '("repos" "views" "users")
  "Resources that do not need a --repo argument.")

(defconst kubel-humio--resources
  '("repos" "views" "alerts" "parsers" "packages" "ingest-tokens" "users")
  "All listable humio resource types.")

(defun kubel-humio--global-args ()
  "Return the profile argument for humioctl."
  (unless (member kubel-context '(nil ""))
    (list "--profile" kubel-context)))

(defun kubel-humio--repo-args ()
  "Return the repository argument when the current resource is repo-scoped."
  (unless (or (member kubel-namespace '(nil ""))
              (member kubel-resource kubel-humio--global-resources))
    (list "--repo" kubel-namespace)))

(defun kubel-humio--command (&rest args)
  "Return the humioctl shell command for ARGS in the current profile."
  (mapconcat #'identity
             (append (list kubel-humio-program)
                     (mapcar #'shell-quote-argument (kubel-humio--global-args))
                     args)
             " "))

(defun kubel-humio--exec (process-name args &optional readonly callback)
  "Run humioctl asynchronously with ARGS in the current profile.
PROCESS-NAME, READONLY and CALLBACK are as in `kubel--exec-program-async'."
  (kubel--exec-program-async process-name kubel-humio-program
                             (kubel-humio--global-args) args readonly callback))

(defun kubel-humio--init-context ()
  "Initialize the humioctl context using the active profile."
  (unless kubel-context
    (setq kubel-context "")
    (setq kubel-namespace "")))

(defun kubel-humio--populate-list ()
  "Return the tabulated list format and entries for the current humio resource."
  (let* ((body (kubel--exec-sync
                (apply #'kubel-humio--command
                       (append (list kubel-resource "list")
                               (kubel-humio--repo-args)))))
         (entrylist (kubel--parse-body body)))
    (list (kubel--get-list-format entrylist) (kubel--get-list-entries entrylist))))

(defun kubel-humio--refresh-callback ()
  "Return a callback that refreshes the current list buffer."
  (let ((list-buffer (current-buffer)))
    (lambda ()
      (when (buffer-live-p list-buffer)
        (with-current-buffer list-buffer (kubel-refresh))))))

(defun kubel-humio--clone-and-refresh (fn)
  "Clone the buffer, call FN in the clone, then refresh it."
  (let ((parent-buffer (current-buffer)))
    (with-current-buffer (clone-buffer)
      (setq kubel--parent-buffer parent-buffer)
      (setq kubel--selected-items '())
      (funcall fn)
      (switch-to-buffer (current-buffer))
      (kubel-refresh))))

(defun kubel-humio-get-resource-details ()
  "Show the details of the resource under cursor.
On repos, navigate into the repository and show its alerts."
  (interactive)
  (let ((name (kubel--get-resource-under-cursor)))
    (if (equal kubel-resource "repos")
        (kubel-humio--clone-and-refresh
         (lambda ()
           (setq kubel-namespace name)
           (setq kubel-resource "alerts")))
      (kubel-humio--exec
       (format "kubel - humio %s - %s" kubel-resource name)
       (append (list kubel-resource "show" name)
               (kubel-humio--repo-args))
       t
       (lambda () (goto-char (point-min)))))))

(defun kubel-humio-search (&optional args)
  "Run a LogScale search query in the current repository.
ARGS is the arguments list from transient."
  (interactive (list (transient-args 'kubel-humio-search-popup)))
  (when (member kubel-namespace '(nil ""))
    (user-error "Set a repository first with `n'"))
  (let ((query (read-string "Query: ")))
    (kubel-humio--exec
     (format "kubel - humio search - %s" kubel-namespace)
     (append (list "search" query "--repo" kubel-namespace) args)
     t
     (lambda () (goto-char (point-min))))))

(defun kubel-humio-delete ()
  "Delete the marked or current resource(s)."
  (interactive)
  (let ((items (kubel--marked-or-current-items)))
    (when (yes-or-no-p (format "Delete %s %s? " kubel-resource
                               (string-join items ", ")))
      (dolist (item items)
        (kubel-humio--exec
         (format "kubel - humio %s delete - %s" kubel-resource item)
         (append (list kubel-resource "delete" item)
                 (kubel-humio--repo-args))
         t
         (kubel-humio--refresh-callback))))))

(defun kubel-humio-status ()
  "Show the Humio cluster status."
  (interactive)
  (kubel-humio--exec "kubel - humio status" '("status") t
                     (lambda () (goto-char (point-min)))))

(defun kubel-humio-set-profile ()
  "Set the humioctl profile."
  (interactive)
  (let* ((body (kubel--exec-sync
                (format "%s profiles list" kubel-humio-program)))
         (profiles (mapcar #'car (cdr (kubel--parse-body body))))
         (profile (completing-read "Select humio profile: " profiles)))
    (kubel-humio--clone-and-refresh
     (lambda ()
       (setq kubel-context profile)
       (setq kubel-namespace "")))))

(defun kubel-humio-set-repo ()
  "Set the target repository."
  (interactive)
  (let* ((body (kubel--exec-sync
                (apply #'kubel-humio--command '("repos" "list"))))
         (repos (mapcar #'car (cdr (kubel--parse-body body))))
         (repo (completing-read "Repository: " repos)))
    (kubel-humio--clone-and-refresh
     (lambda () (setq kubel-namespace repo)))))

(defun kubel-humio-set-resource ()
  "Set the humio resource type to display."
  (interactive)
  (let ((resource (completing-read "Select humio resource: "
                                   kubel-humio--resources)))
    (kubel-humio--clone-and-refresh
     (lambda () (setq kubel-resource resource)))))

;; popups

(transient-define-prefix kubel-humio-search-popup ()
  "Kubel Humio Search Menu"
  ["Arguments"
   ("-s" "Start time" "--start=")
   ("-e" "End time" "--end=")
   ("-l" "Live (tail)" "--live")]
  ["Actions"
   ("s" "Search" kubel-humio-search)])

(transient-define-prefix kubel-humio-delete-popup ()
  "Kubel Humio Delete Menu"
  ["Actions"
   ("k" "Delete resource(s)" kubel-humio-delete)])

(transient-define-prefix kubel-humio-actions-popup ()
  "Kubel Humio Actions Menu"
  ["Actions"
   ("s" "Cluster status" kubel-humio-status)])

(transient-define-prefix kubel-humio-help-popup ()
  "Kubel Humio Menu"
  [["Actions"
    ("RET" "Resource details / enter repo" kubel-humio-get-resource-details)
    ("s" "Search..." kubel-humio-search-popup)
    ("a" "Actions..." kubel-humio-actions-popup)
    ("k" "Delete..." kubel-humio-delete-popup)
    ("g" "Refresh" kubel-refresh)
    ("b" "Buffers" kubel-switch-to-buffer)]
   ["Settings"
    ("C" "Set profile" kubel-humio-set-profile)
    ("n" "Set repository" kubel-humio-set-repo)
    ("R" "Set resource" kubel-humio-set-resource)]
   ["Filter"
    ("f" "Filter" kubel-set-filter)
    ("M-n" "Next highlight" kubel-jump-to-next-highlight)
    ("M-p" "Previous highlight" kubel-jump-to-previous-highlight)]
   ["Marking"
    ("m" "Mark item" kubel-mark-item)
    ("u" "Unmark item" kubel-unmark-item)
    ("M" "Mark all items" kubel-mark-all)
    ("U" "Unmark all items" kubel-unmark-all)]
   ["Utilities"
    ("c" "Copy resource name" kubel-copy-resource-name)
    ("$" "Show Process buffer" kubel-show-process-buffer)]])

;; mode map

(defvar kubel-humio-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") 'kubel-humio-get-resource-details)
    (define-key map (kbd "h") 'kubel-humio-help-popup)
    (define-key map (kbd "?") 'kubel-humio-help-popup)
    (define-key map (kbd "s") 'kubel-humio-search-popup)
    (define-key map (kbd "a") 'kubel-humio-actions-popup)
    (define-key map (kbd "k") 'kubel-humio-delete-popup)
    (define-key map (kbd "C") 'kubel-humio-set-profile)
    (define-key map (kbd "n") 'kubel-humio-set-repo)
    (define-key map (kbd "R") 'kubel-humio-set-resource)
    (define-key map (kbd "c") 'kubel-copy-resource-name)
    ;; kubectl-only commands that don't apply to humio
    (dolist (key '("E" "F" "y" "p" "e" "!" "j" "S" "l" "I" "r"))
      (define-key map (kbd key) 'undefined))
    map)
  "Keymap for `kubel-humio-mode'.")

(define-derived-mode kubel-humio-mode kubel-mode "Kubel-Humio"
  "Special mode for kubel Humio buffers."
  (setq kubel--buffer-prefix "kubel-humio")
  (setq kubel--kubernetes-context-p nil)
  (setq kubel--populate-function #'kubel-humio--populate-list))

;;;###autoload
(defun kubel-humio ()
  "Invoke the kubel Humio buffer, listing repositories."
  (interactive)
  (kubel--open-in-mode #'kubel-humio-mode "repos" #'kubel-humio--init-context))

(provide 'kubel-humio)
;;; kubel-humio.el ends here
