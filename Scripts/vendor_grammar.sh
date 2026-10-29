#!/bin/sh
# Copies the generated C sources of one tree-sitter grammar repository into
# ThirdParty/tree-sitter/<repo>, with its upstream queries/highlights*.scm, its licence,
# and records the version in ThirdParty/tree-sitter/VERSIONS. Package.swift builds
# them as local targets.
#
#   Scripts/vendor_grammar.sh <repo-url> <tag-or-commit> <language>[:<folder>] ...
#
# <language> names the C function, tree_sitter_<language>; <folder> is where the
# grammar's src/ lives in the repository, "." by default:
#   Scripts/vendor_grammar.sh https://github.com/tree-sitter/tree-sitter-python v0.25.0 python
#   Scripts/vendor_grammar.sh https://github.com/tree-sitter/tree-sitter-typescript v0.23.2 \
#     typescript:typescript tsx:tsx
# The repository must commit its generated parser.c at that ref.
set -eu
cd "$(dirname "$0")/.."

if [ $# -lt 3 ]; then
  sed -n '2,14s/^# \{0,1\}//p' "$0" >&2
  exit 2
fi
URL=$1
REF=$2
shift 2
REPO=$(basename "$URL" .git)
DEST=ThirdParty/tree-sitter/$REPO
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

git init -q "$TMP/repo"
git -C "$TMP/repo" fetch -q --depth 1 "$URL" "$REF"
git -C "$TMP/repo" checkout -q FETCH_HEAD
SHA=$(git -C "$TMP/repo" rev-parse HEAD)

# Upstream's highlight queries, the reference the coverage test compares ours with.
copy_highlights() {
  for file in "$1"/queries/highlights*.scm; do
    if [ -f "$file" ]; then
      mkdir -p "$2/queries"
      cp "$file" "$2/queries/"
    fi
  done
}

rm -rf "$DEST"
mkdir -p "$DEST"
copy_highlights "$TMP/repo" "$DEST"
for spec in "$@"; do
  language=${spec%%:*}
  folder=.
  case $spec in *:*) folder=${spec#*:} ;; esac
  src=$TMP/repo/$folder/src
  if [ ! -f "$src/parser.c" ]; then
    echo "vendor_grammar: no $folder/src/parser.c at $REF; is the generated parser committed there?" >&2
    exit 1
  fi
  mkdir -p "$DEST/$folder/src/tree_sitter" "$DEST/$folder/include"
  cp "$src/parser.c" "$DEST/$folder/src/"
  # The scanner and what it includes from its folder, such as YAML's schema.*.c. Other parser*.c
  # files there are the parser generated for older runtimes, not needed.
  for file in "$src"/*.c "$src"/*.h; do
    case $(basename "$file") in parser*.c) continue ;; esac
    if [ -f "$file" ]; then cp "$file" "$DEST/$folder/src/"; fi
  done
  cp "$src"/tree_sitter/*.h "$DEST/$folder/src/tree_sitter/"
  # Folders the scanner includes from, such as tree-sitter-comment's tree_sitter_comment/.
  for dir in "$src"/*/; do
    case $(basename "$dir") in tree_sitter) continue ;; esac
    if [ -d "$dir" ]; then cp -R "${dir%/}" "$DEST/$folder/src/"; fi
  done
  if [ "$folder" != . ]; then copy_highlights "$TMP/repo/$folder" "$DEST/$folder"; fi
  guard=TREE_SITTER_$(echo "$language" | tr '[:lower:]' '[:upper:]')_H_
  cat > "$DEST/$folder/include/tree_sitter_$language.h" <<EOF
// Written by Scripts/vendor_grammar.sh.
#ifndef $guard
#define $guard

typedef struct TSLanguage TSLanguage;

const TSLanguage *tree_sitter_$language(void);

#endif
EOF
done
# Scanners of grammars that share one, such as TypeScript and TSX, include ../../common/*.h.
if [ -d "$TMP/repo/common" ]; then
  mkdir -p "$DEST/common"
  for file in "$TMP/repo/common"/*.h; do
    if [ -f "$file" ]; then cp "$file" "$DEST/common/"; fi
  done
fi

license=$(ls "$TMP/repo" | grep -i -m1 '^licen[cs]e' || true)
if [ -z "$license" ]; then
  echo "vendor_grammar: $REPO has no LICENSE file" >&2
  exit 1
fi
cp "$TMP/repo/$license" "$DEST/LICENSE"
if grep -q "Permission is hereby granted, free of charge" "$DEST/LICENSE"; then
  cp "$DEST/LICENSE" "Licenses/tree-sitter/$REPO-MIT.txt"
else
  echo "vendor_grammar: $REPO is not MIT-licensed; check it and put it in Licenses/tree-sitter by hand" >&2
fi

VERSIONS=ThirdParty/tree-sitter/VERSIONS
touch "$VERSIONS"
{ grep -v "^$REPO " "$VERSIONS" || true; echo "$REPO $REF $SHA $URL"; } | sort > "$TMP/versions"
mv "$TMP/versions" "$VERSIONS"
echo "Vendored $REPO $REF ($SHA) into $DEST"
