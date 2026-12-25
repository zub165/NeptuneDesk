#!/bin/bash
cd "$(dirname "$0")" || exit 1
export PATH="/usr/local/bin:/opt/homebrew/bin:$PATH"
if ! python3 -c 'import tkinter'; then
  echo "Install Python 3 for macOS from https://www.python.org/downloads/macos/ and reopen Start.command."
  read -r -p "Press Return to close."
  exit 1
fi
python3 desk.py
