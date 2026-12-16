set shell := ["bash", "-euo", "pipefail", "-c"]

# Imports between packages use the collection: import "vinegar:plan"
flags := "-collection:vinegar=src -vet"

# Builds for tests/terminal.sh: vinegar crashes on purpose when VINEGAR_CRASH is set
hooks := "-define:VINEGAR_TEST_HOOKS=true"

default:
    @just --list

# Build bin/vinegar
build:
    @mkdir -p bin
    odin build src/app -out:bin/vinegar {{flags}}

run *args:
    @mkdir -p bin
    odin run src/app -out:bin/vinegar {{flags}} -- {{args}}

# Type-check every package, library packages included
check:
    odin check src/app {{flags}}
    odin check src/app {{flags}} {{hooks}}
    odin check src/term -no-entry-point {{flags}}
    odin check src/editor -no-entry-point {{flags}}
    odin check src/plan -no-entry-point {{flags}}
    odin check src/apply -no-entry-point {{flags}}

# Unit tests, then the terminal tests in a pseudo-terminal (needs script from util-linux)
test:
    @mkdir -p bin
    odin test tests -out:bin/tests {{flags}}
    odin test src/app -out:bin/app-tests {{flags}}
    odin build src/app -out:bin/vinegar-hooks {{flags}} {{hooks}}
    tests/terminal.sh bin/vinegar-hooks

# Write tests/vim/motions.txt and tests/vim/insert.txt again with vim from the pinned nixpkgs:
# what vim does with each motion, each insert-mode key, u and Ctrl-r. Run it after a change to
# tests/vim/lines.txt or to these keys.
vim-tables:
    nix shell --inputs-from . nixpkgs#vim -c vim -u NONE -i NONE -N -n -es -S tests/vim/motions.vim tests/vim/lines.txt
    nix shell --inputs-from . nixpkgs#vim -c vim -u NONE -i NONE -N -n -es -S tests/vim/insert.vim tests/vim/lines.txt
