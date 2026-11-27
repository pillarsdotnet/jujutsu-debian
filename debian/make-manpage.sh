#!/bin/bash
# Build a manual page for jj from the binary itself.
#
# WHY NOT PLAIN help2man. jj is a dispatcher with 46 subcommands: "jj --help"
# lists their one-line summaries and documents none of their options, so a page
# from that alone would name the things a reader wanted to look up and stop
# there. The real documentation is in "jj help <command>".
#
# So this asks the binary for each subcommand's help as well. The result is
# about 7,000 lines, which is large for a manual page - bash(1) is roughly
# 6,000, so there is precedent, and "less" searches it in a way that a browser
# full of HTML does not.
#
# SCOPE, STATED HONESTLY: this covers the FIRST level only. Several jj
# subcommands have their own subcommands - "jj bookmark create", "jj git push",
# "jj util completion" - and recursing into all of them would multiply the page
# again for diminishing return. The SEE ALSO section points at
# "jj help <command> <subcommand>" and at the jujutsu-doc package for those.
#
# Usage: make-manpage.sh <path-to-jj> <version> <output.1>
set -euo pipefail

binary="${1:?usage: $0 <binary> <version> <output>}"
version="${2:?}"
output="${3:?}"
include="$(mktemp)"
trap 'rm -f "$include"' EXIT

# Roff reads a leading "." or "'" as a request and a backslash as an escape,
# and help output contains all three. "\&" is a zero-width character, so
# prefixing every line makes it safe whatever it starts with; the backslash
# doubling has to come first or it would eat the prefix.
roff_escape() {
    sed -e 's/\\/\\e/g' -e 's/^/\\\&/'
}

{
    printf '[COMMANDS]\n'
    printf 'Generated from\n.B jj help <command>\n'
    printf 'at package build time, so it matches the installed version.\n'
    printf 'Subcommands of these commands are not reproduced here; see\n'
    printf '.B jj help <command> <subcommand>\\fR.\n'
    # Read the names from the binary rather than listing them here, so a new
    # subcommand upstream appears without this script being touched.
    "$binary" --help 2>/dev/null \
        | sed -n '/^Commands:/,/^$/p' \
        | sed -n 's/^  \([a-z][a-z-]*\) .*/\1/p' \
        | while read -r command; do
            printf '.SS %s\n' "$command"
            printf '.nf\n'
            "$binary" help "$command" 2>/dev/null | roff_escape
            printf '.fi\n'
        done
    printf '[SEE ALSO]\n'
    printf 'The HTML documentation in the\n.B jujutsu-doc\n'
    printf 'package covers the tutorial, the comparison with Git, and the\n'
    printf 'revset and configuration references.\n'
} > "$include"

help2man --no-info --section=1 \
    --name="Git-compatible version control system" \
    --version-string="$version" \
    --include="$include" \
    "$binary" > "$output"
