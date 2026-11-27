#!/usr/bin/env bash
# Prints the CHANGELOG.md section of one version, without its heading: the notes of the GitHub
# release the github-release workflow creates for the version's tag.
#
#   ./scripts/changelog-section.sh 3.1.1                 # reads CHANGELOG.md
#   ./scripts/changelog-section.sh 3.1.1 path/to/CHANGELOG.md
#
# semantic-release writes a version's heading as "# X.Y.Z (date)", or "## X.Y.Z (date)" for a
# patch; both count. The section ends at the next version heading. Leading and trailing blank lines
# are dropped. Exits 1 when the file has no section for the version, or an empty one, and 2 on a
# wrong argument.
set -euo pipefail

version="${1:-}"
file="${2:-CHANGELOG.md}"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "usage: $0 X.Y.Z [CHANGELOG.md]" >&2
  exit 2
fi
if [ ! -f "$file" ]; then
  echo "$file not found" >&2
  exit 2
fi

section=$(awk -v version="$version" '
  function is_version_heading(line) { return line ~ /^##? [0-9]+\.[0-9]+\.[0-9]+([ \t]|$)/ }
  # A changelog saved with CRLF line ends reads the same.
  { sub(/\r$/, "") }
  is_version_heading($0) {
    if (inside) exit
    split($0, words, /[ \t]+/)
    if (words[2] == version) inside = 1
    next
  }
  inside {
    if ($0 ~ /^[ \t]*$/) { blanks = blanks "\n"; next }
    if (printed) printf "%s", blanks
    blanks = ""
    print
    printed = 1
  }
' "$file")

if [ -z "$section" ]; then
  echo "No section for $version in $file" >&2
  exit 1
fi
printf '%s\n' "$section"
