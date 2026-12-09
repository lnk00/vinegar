set shell := ["bash", "-euo", "pipefail", "-c"]

# Imports between packages use the collection: import "vinegar:plan"
flags := "-collection:vinegar=src -vet"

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
    odin check src/term -no-entry-point {{flags}}
    odin check src/editor -no-entry-point {{flags}}
    odin check src/plan -no-entry-point {{flags}}
    odin check src/apply -no-entry-point {{flags}}

test:
    @mkdir -p bin
    odin test tests -out:bin/tests {{flags}}
