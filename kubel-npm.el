;;; kubel-npm.el --- npm porcelain for kubel -*- lexical-binding: t; -*-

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
;; Keywords: kubernetes k8s tools processes npm javascript
;; URL: https://github.com/abrochard/kubel
;; License: GNU General Public License >= 3
;; Package-Requires: ((kubel "1.0") (transient "0.1.0") (dash "2.12.0") (emacs "25.3"))

;;; Commentary:

;; Browse npm packages from a kubel-style buffer, using the `npm' CLI.
;; In kubel-npm buffers, the context is the npm registry URL (empty for
;; the default registry) and the namespace is unused.

;;; Usage:

;; M-x kubel-npm
;;
;; Lists the locally installed packages of the current directory.  Use
;; `R' to switch to global packages or outdated packages.

;;; Shortcuts:

;; On the kubel-npm screen, place your cursor on a package
;;
;; enter => npm view (package details)
;; i => install a new package
;; k => uninstall popup
;; a => actions popup (upgrade, search)
;; C => set registry
;; R => set resource (installed/global/outdated)
;; f, M-n, M-p, m, u, M, U, c, $, b, q => as in kubel

;;; Code:

(require 'kubel)

(defcustom kubel-npm-program "npm"
  "Npm binary path."
  :type '(file :must-match t)
  :group 'kubel)

(defconst kubel-npm--resources
  '("installed" "global" "outdated")
  "Available npm resource views.")

(defun kubel-npm--global-args ()
  "Return the registry argument when a custom registry is configured."
  (unless (member kubel-context '(nil ""))
    (list "--registry" kubel-context)))

(defun kubel-npm--command (&rest args)
  "Return the npm shell command for ARGS."
  (mapconcat #'identity
             (append (list kubel-npm-program)
                     (mapcar #'shell-quote-argument (kubel-npm--global-args))
                     args)
             " "))

(defun kubel-npm--exec (process-name args &optional readonly callback)
  "Run npm asynchronously with ARGS.
PROCESS-NAME, READONLY and CALLBACK are as in `kubel--exec-program-async'."
  (kubel--exec-program-async process-name kubel-npm-program
                             (kubel-npm--global-args) args readonly callback))

(defun kubel-npm--json (args)
  "Run npm synchronously with ARGS and --json, return parsed output."
  (ignore-errors
    (json-read-from-string
     (kubel--exec-sync
      (apply #'kubel-npm--command (append args '("--json")))))))

(defun kubel-npm--init-context ()
  "Initialize npm context."
  (unless kubel-context
    (setq kubel-context "")
    (setq kubel-namespace "")))

(defun kubel-npm--deps-entrylist (data)
  "Build a NAME/VERSION entrylist from npm list --json DATA."
  (let ((deps (and data (cdr (assoc 'dependencies data)))))
    (cons '("NAME" "VERSION")
          (mapcar (lambda (dep)
                    (list (symbol-name (car dep))
                          (or (cdr (assoc 'version (cdr dep))) "-")))
                  (or deps '())))))

(defun kubel-npm--outdated-entrylist (data)
  "Build a NAME/CURRENT/WANTED/LATEST entrylist from npm outdated --json DATA."
  (cons '("NAME" "CURRENT" "WANTED" "LATEST")
        (mapcar (lambda (pkg)
                  (let ((info (cdr pkg)))
                    (list (symbol-name (car pkg))
                          (or (cdr (assoc 'current info)) "-")
                          (or (cdr (assoc 'wanted info)) "-")
                          (or (cdr (assoc 'latest info)) "-"))))
                (or data '()))))

(defun kubel-npm--populate-list ()
  "Return the tabulated list format and entries for the current npm resource."
  (let* ((entrylist
          (pcase kubel-resource
            ("installed"
             (kubel-npm--deps-entrylist (kubel-npm--json '("list" "--depth=0"))))
            ("global"
             (kubel-npm--deps-entrylist (kubel-npm--json '("list" "--depth=0" "--global"))))
            ("outdated"
             (kubel-npm--outdated-entrylist (kubel-npm--json '("outdated")))))))
    (list (kubel--get-list-format entrylist) (kubel--get-list-entries entrylist))))

(defun kubel-npm--refresh-callback ()
  "Return a callback that refreshes the current list buffer."
  (let ((list-buffer (current-buffer)))
    (lambda ()
      (when (buffer-live-p list-buffer)
        (with-current-buffer list-buffer (kubel-refresh))))))

(defun kubel-npm--clone-and-refresh (fn)
  "Clone the buffer, call FN in the clone, then refresh it."
  (let ((parent-buffer (current-buffer)))
    (with-current-buffer (clone-buffer)
      (setq kubel--parent-buffer parent-buffer)
      (setq kubel--selected-items '())
      (funcall fn)
      (switch-to-buffer (current-buffer))
      (kubel-refresh))))

(defun kubel-npm-get-package-details ()
  "Show the details of the package under cursor via npm view."
  (interactive)
  (let ((package (kubel--get-resource-under-cursor)))
    (kubel-npm--exec (format "kubel - npm view - %s" package)
                     (list "view" package)
                     t
                     (lambda () (goto-char (point-min))))))

(defun kubel-npm-install ()
  "Install a new npm package."
  (interactive)
  (let* ((global-p (equal kubel-resource "global"))
         (package (read-string (if global-p
                                   "Install package globally: "
                                 "Install package: "))))
    (kubel-npm--exec (format "kubel - npm install - %s" package)
                     (append (list "install" package)
                             (when global-p '("--global")))
                     t
                     (kubel-npm--refresh-callback))))

(defun kubel-npm-uninstall (&optional args)
  "Uninstall the marked or current package(s).
ARGS is the arguments list from transient."
  (interactive (list (transient-args 'kubel-npm-uninstall-popup)))
  (let* ((global-p (or (member "--global" args)
                       (equal kubel-resource "global")))
         (packages (kubel--marked-or-current-items)))
    (when (yes-or-no-p (format "Uninstall %s? " (string-join packages ", ")))
      (kubel-npm--exec (format "kubel - npm uninstall - %s" (string-join packages ","))
                       (append (list "uninstall") packages
                               (when global-p '("--global")))
                       t
                       (kubel-npm--refresh-callback)))))

(defun kubel-npm-upgrade ()
  "Upgrade the marked or current package(s)."
  (interactive)
  (let* ((global-p (equal kubel-resource "global"))
         (packages (kubel--marked-or-current-items)))
    (kubel-npm--exec (format "kubel - npm update - %s" (string-join packages ","))
                     (append (list "update") packages
                             (when global-p '("--global")))
                     t
                     (kubel-npm--refresh-callback))))

(defun kubel-npm-search ()
  "Search the npm registry for packages."
  (interactive)
  (let ((query (read-string "Search npm: ")))
    (kubel-npm--exec (format "kubel - npm search - %s" query)
                     (list "search" query)
                     t
                     (lambda () (goto-char (point-min))))))

(defun kubel-npm-set-registry ()
  "Set the npm registry URL."
  (interactive)
  (let ((registry (read-string "Registry URL (empty for default): "
                               (unless (member kubel-context '(nil "")) kubel-context))))
    (kubel-npm--clone-and-refresh
     (lambda () (setq kubel-context registry)))))

(defun kubel-npm-set-resource ()
  "Set the npm resource view to display."
  (interactive)
  (let ((resource (completing-read "Select npm resource: " kubel-npm--resources)))
    (kubel-npm--clone-and-refresh
     (lambda () (setq kubel-resource resource)))))

;; popups

(transient-define-prefix kubel-npm-uninstall-popup ()
  "Kubel Npm Uninstall Menu"
  ["Arguments"
   ("-g" "Global" "--global")]
  ["Actions"
   ("k" "Uninstall package(s)" kubel-npm-uninstall)])

(transient-define-prefix kubel-npm-actions-popup ()
  "Kubel Npm Actions Menu"
  ["Actions"
   ("u" "Upgrade package(s)" kubel-npm-upgrade)
   ("s" "Search registry" kubel-npm-search)])

(transient-define-prefix kubel-npm-help-popup ()
  "Kubel Npm Menu"
  [["Actions"
    ("RET" "Package details" kubel-npm-get-package-details)
    ("i" "Install package" kubel-npm-install)
    ("k" "Uninstall..." kubel-npm-uninstall-popup)
    ("a" "Actions..." kubel-npm-actions-popup)
    ("g" "Refresh" kubel-refresh)
    ("b" "Buffers" kubel-switch-to-buffer)]
   ["Settings"
    ("C" "Set registry" kubel-npm-set-registry)
    ("R" "Set resource" kubel-npm-set-resource)]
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
    ("c" "Copy package name" kubel-copy-resource-name)
    ("$" "Show Process buffer" kubel-show-process-buffer)]])

;; mode map

(defvar kubel-npm-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") 'kubel-npm-get-package-details)
    (define-key map (kbd "h") 'kubel-npm-help-popup)
    (define-key map (kbd "?") 'kubel-npm-help-popup)
    (define-key map (kbd "i") 'kubel-npm-install)
    (define-key map (kbd "k") 'kubel-npm-uninstall-popup)
    (define-key map (kbd "a") 'kubel-npm-actions-popup)
    (define-key map (kbd "C") 'kubel-npm-set-registry)
    (define-key map (kbd "R") 'kubel-npm-set-resource)
    (define-key map (kbd "c") 'kubel-copy-resource-name)
    ;; kubectl-only commands that don't apply to npm
    (dolist (key '("E" "F" "y" "s" "l" "r" "p" "e" "!" "j" "S" "I" "n"))
      (define-key map (kbd key) 'undefined))
    map)
  "Keymap for `kubel-npm-mode'.")

(define-derived-mode kubel-npm-mode kubel-mode "Kubel-Npm"
  "Special mode for kubel npm buffers."
  (setq kubel--buffer-prefix "kubel-npm")
  (setq kubel--kubernetes-context-p nil)
  (setq kubel--populate-function #'kubel-npm--populate-list))

;;;###autoload
(defun kubel-npm ()
  "Invoke the kubel npm buffer, listing locally installed packages."
  (interactive)
  (kubel--open-in-mode #'kubel-npm-mode "installed" #'kubel-npm--init-context))

(provide 'kubel-npm)
;;; kubel-npm.el ends here
