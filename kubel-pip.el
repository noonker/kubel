;;; kubel-pip.el --- PyPI/pip porcelain for kubel -*- lexical-binding: t; -*-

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
;; Keywords: kubernetes k8s tools processes pip python pypi
;; URL: https://github.com/abrochard/kubel
;; License: GNU General Public License >= 3
;; Package-Requires: ((kubel "1.0") (transient "0.1.0") (dash "2.12.0") (emacs "25.3"))

;;; Commentary:

;; Browse Python packages from a kubel-style buffer, using `pip'.  In
;; kubel-pip buffers, the context is the Python executable used to invoke
;; pip (empty to use `kubel-pip-program' directly), allowing navigation
;; between virtualenvs.  The namespace is the PyPI index URL (empty for
;; the default index).

;;; Usage:

;; M-x kubel-pip
;;
;; Lists the installed packages of the current Python environment.  Use
;; `R' to switch to the outdated packages view.

;;; Shortcuts:

;; On the kubel-pip screen, place your cursor on a package
;;
;; enter => pip show (package details)
;; i => install a new package
;; k => uninstall popup
;; a => actions popup (upgrade)
;; C => set Python executable / virtualenv
;; n => set index URL
;; R => set resource (installed/outdated)
;; f, M-n, M-p, m, u, M, U, c, $, b, q => as in kubel

;;; Code:

(require 'kubel)

(defcustom kubel-pip-program "pip3"
  "Pip binary path, used when no Python executable is configured."
  :type '(file :must-match t)
  :group 'kubel)

(defconst kubel-pip--resources
  '("installed" "outdated")
  "Available pip resource views.")

(defun kubel-pip--program ()
  "Return the executable to invoke for pip commands.
When `kubel-context' is set it is treated as a Python executable and
pip is invoked via `python -m pip'; otherwise `kubel-pip-program' is used."
  (if (member kubel-context '(nil "")) kubel-pip-program kubel-context))

(defun kubel-pip--global-args ()
  "Return the leading arguments before the pip subcommand.
Returns `(-m pip)' when a Python executable is configured, nil otherwise."
  (unless (member kubel-context '(nil ""))
    (list "-m" "pip")))

(defun kubel-pip--index-args ()
  "Return the index-url argument when a custom index is configured."
  (unless (member kubel-namespace '(nil ""))
    (list "--index-url" kubel-namespace)))

(defun kubel-pip--command (&rest args)
  "Return the pip shell command for ARGS."
  (mapconcat #'shell-quote-argument
             (append (list (kubel-pip--program))
                     (kubel-pip--global-args)
                     args)
             " "))

(defun kubel-pip--exec (process-name args &optional readonly callback)
  "Run pip asynchronously with ARGS.
PROCESS-NAME, READONLY and CALLBACK are as in `kubel--exec-program-async'."
  (kubel--exec-program-async process-name
                             (kubel-pip--program)
                             (kubel-pip--global-args)
                             args readonly callback))

(defun kubel-pip--json (args)
  "Run pip synchronously with ARGS and --format=json, return parsed output."
  (ignore-errors
    (json-read-from-string
     (kubel--exec-sync
      (apply #'kubel-pip--command (append args '("--format=json")))))))

(defun kubel-pip--init-context ()
  "Initialize pip context."
  (unless kubel-context
    (setq kubel-context "")
    (setq kubel-namespace "")))

(defun kubel-pip--installed-entrylist ()
  "Build a NAME/VERSION entrylist from pip list --format=json."
  (let ((packages (or (kubel-pip--json '("list")) '())))
    (cons '("NAME" "VERSION")
          (mapcar (lambda (p)
                    (list (cdr (assoc 'name p))
                          (cdr (assoc 'version p))))
                  packages))))

(defun kubel-pip--outdated-entrylist ()
  "Build a NAME/VERSION/LATEST/TYPE entrylist from pip list --outdated."
  (let ((packages (or (kubel-pip--json '("list" "--outdated")) '())))
    (cons '("NAME" "VERSION" "LATEST" "TYPE")
          (mapcar (lambda (p)
                    (list (cdr (assoc 'name p))
                          (cdr (assoc 'version p))
                          (cdr (assoc 'latest_version p))
                          (cdr (assoc 'latest_filetype p))))
                  packages))))

(defun kubel-pip--populate-list ()
  "Return the tabulated list format and entries for the current pip resource."
  (let* ((entrylist (pcase kubel-resource
                      ("installed" (kubel-pip--installed-entrylist))
                      ("outdated"  (kubel-pip--outdated-entrylist)))))
    (list (kubel--get-list-format entrylist) (kubel--get-list-entries entrylist))))

(defun kubel-pip--refresh-callback ()
  "Return a callback that refreshes the current list buffer."
  (let ((list-buffer (current-buffer)))
    (lambda ()
      (when (buffer-live-p list-buffer)
        (with-current-buffer list-buffer (kubel-refresh))))))

(defun kubel-pip--clone-and-refresh (fn)
  "Clone the buffer, call FN in the clone, then refresh it."
  (let ((parent-buffer (current-buffer)))
    (with-current-buffer (clone-buffer)
      (setq kubel--parent-buffer parent-buffer)
      (setq kubel--selected-items '())
      (funcall fn)
      (switch-to-buffer (current-buffer))
      (kubel-refresh))))

(defun kubel-pip-get-package-details ()
  "Show the details of the package under cursor via pip show."
  (interactive)
  (let ((package (kubel--get-resource-under-cursor)))
    (kubel-pip--exec (format "kubel - pip show - %s" package)
                     (list "show" package)
                     t
                     (lambda () (goto-char (point-min))))))

(defun kubel-pip-install (&optional args)
  "Install a new pip package.
ARGS is the arguments list from transient."
  (interactive (list (transient-args 'kubel-pip-install-popup)))
  (let ((package (read-string "Install package: ")))
    (kubel-pip--exec (format "kubel - pip install - %s" package)
                     (append (list "install" package)
                             (kubel-pip--index-args)
                             args)
                     t
                     (kubel-pip--refresh-callback))))

(defun kubel-pip-uninstall ()
  "Uninstall the marked or current package(s)."
  (interactive)
  (let ((packages (kubel--marked-or-current-items)))
    (when (yes-or-no-p (format "Uninstall %s? " (string-join packages ", ")))
      (kubel-pip--exec (format "kubel - pip uninstall - %s" (string-join packages ","))
                       (append (list "uninstall" "--yes") packages)
                       t
                       (kubel-pip--refresh-callback)))))

(defun kubel-pip-upgrade ()
  "Upgrade the marked or current package(s)."
  (interactive)
  (let ((packages (kubel--marked-or-current-items)))
    (kubel-pip--exec (format "kubel - pip upgrade - %s" (string-join packages ","))
                     (append (list "install" "--upgrade")
                             packages
                             (kubel-pip--index-args))
                     t
                     (kubel-pip--refresh-callback))))

(defun kubel-pip-set-context ()
  "Set the Python executable to use for pip commands."
  (interactive)
  (let ((python (completing-read "Python executable (empty for pip3): "
                                 '("python3" "python" "python3.11" "python3.12" "python3.13")
                                 nil nil nil nil "")))
    (kubel-pip--clone-and-refresh
     (lambda () (setq kubel-context python)))))

(defun kubel-pip-set-index ()
  "Set the PyPI index URL."
  (interactive)
  (let ((index (read-string "Index URL (empty for default): "
                             (unless (member kubel-namespace '(nil "")) kubel-namespace))))
    (kubel-pip--clone-and-refresh
     (lambda () (setq kubel-namespace index)))))

(defun kubel-pip-set-resource ()
  "Set the pip resource view to display."
  (interactive)
  (let ((resource (completing-read "Select pip resource: " kubel-pip--resources)))
    (kubel-pip--clone-and-refresh
     (lambda () (setq kubel-resource resource)))))

;; popups

(transient-define-prefix kubel-pip-install-popup ()
  "Kubel Pip Install Menu"
  ["Arguments"
   ("-e" "Editable install" "--editable")
   ("-U" "Upgrade if installed" "--upgrade")
   ("-r" "Requirements file" "--requirement=" :reader transient-read-existing-file)]
  ["Actions"
   ("i" "Install package" kubel-pip-install)])

(transient-define-prefix kubel-pip-actions-popup ()
  "Kubel Pip Actions Menu"
  ["Actions"
   ("u" "Upgrade package(s)" kubel-pip-upgrade)])

(transient-define-prefix kubel-pip-help-popup ()
  "Kubel Pip Menu"
  [["Actions"
    ("RET" "Package details" kubel-pip-get-package-details)
    ("i" "Install..." kubel-pip-install-popup)
    ("k" "Uninstall package(s)" kubel-pip-uninstall)
    ("a" "Actions..." kubel-pip-actions-popup)
    ("g" "Refresh" kubel-refresh)
    ("b" "Buffers" kubel-switch-to-buffer)]
   ["Settings"
    ("C" "Set Python executable" kubel-pip-set-context)
    ("n" "Set index URL" kubel-pip-set-index)
    ("R" "Set resource" kubel-pip-set-resource)]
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

(defvar kubel-pip-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") 'kubel-pip-get-package-details)
    (define-key map (kbd "h") 'kubel-pip-help-popup)
    (define-key map (kbd "?") 'kubel-pip-help-popup)
    (define-key map (kbd "i") 'kubel-pip-install-popup)
    (define-key map (kbd "k") 'kubel-pip-uninstall)
    (define-key map (kbd "a") 'kubel-pip-actions-popup)
    (define-key map (kbd "C") 'kubel-pip-set-context)
    (define-key map (kbd "n") 'kubel-pip-set-index)
    (define-key map (kbd "R") 'kubel-pip-set-resource)
    (define-key map (kbd "c") 'kubel-copy-resource-name)
    ;; kubectl-only commands that don't apply to pip
    (dolist (key '("E" "F" "y" "s" "l" "r" "p" "e" "!" "j" "S" "I"))
      (define-key map (kbd key) 'undefined))
    map)
  "Keymap for `kubel-pip-mode'.")

(define-derived-mode kubel-pip-mode kubel-mode "Kubel-Pip"
  "Special mode for kubel pip buffers."
  (setq kubel--buffer-prefix "kubel-pip")
  (setq kubel--kubernetes-context-p nil)
  (setq kubel--populate-function #'kubel-pip--populate-list))

;;;###autoload
(defun kubel-pip ()
  "Invoke the kubel pip buffer, listing installed Python packages."
  (interactive)
  (kubel--open-in-mode #'kubel-pip-mode "installed" #'kubel-pip--init-context))

(provide 'kubel-pip)
;;; kubel-pip.el ends here
