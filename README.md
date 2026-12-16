# vinegar

A terminal file manager where a directory is a text buffer, written in Odin. Inspired by [oil.nvim](https://github.com/stevearc/oil.nvim), without Neovim.

Rename a file by editing its line. Delete it with `dd`. Move it with `dd` in one directory and `p` in another. Copy it with `yy` and `p`. Create a file or a directory with `o`. `:w` lists every operation, and nothing changes on disk until you confirm. Deletes go to the trash.

> **Status: phase 2 (editor) in progress.** `vinegar [dir]` browses directories. The cursor moves as in vim: `h l w b e 0 ^ $ j k gg G`. `Enter` or `L` opens a directory or a file in `$VISUAL` or `$EDITOR`, `-` or `H` goes to the parent, `g.` shows hidden names, `q` or `:q` quits. `i a I A o O` edit the names in insert mode, `u` and `Ctrl-r` undo and redo, `:e!` drops the changes, `:q!` quits without them. Nothing is written to disk yet: `:w` is not implemented. The operators (`d c y p`) come next. See [`docs/roadmap.md`](docs/roadmap.md) for the plan.
>
> This is a personal tool. It has a small, fixed set of vim keys ([spec section 6](docs/spec.md#6-keys)). It is not a vim emulator.

Design, rules and decisions are in [`docs/spec.md`](docs/spec.md).

## Requirements

- Linux
- [Nix](https://nixos.org) with flakes enabled

The dev shell uses the nixpkgs Odin. `flake.lock` pins the same nixpkgs revision as `/etc/nixos`, so the compiler is already in the store.

The project uses no C library except libc, which Odin links by default.

## Development

```sh
nix develop          # shell with odin, ols, and just
just                 # list the recipes
just build           # bin/vinegar
just run [dir]       # build and run
just check           # type-check every package
just test            # odin test tests and src/app, then tests/terminal.sh
just vim-tables      # write the tables of tests/vim again with vim: what vim does with each key
```

Packages import each other through the `vinegar` collection, for example `import "vinegar:plan"`. The justfile passes `-collection:vinegar=src`, and `ols.json` declares the same collection for the editor.

The dev shell sets `ODIN_ROOT` to the same compiler, so `ols` resolves `core:` against the version of the build.

Format the Nix files with `nix fmt`.

## Layout

```
docs/
  spec.md       what to build and why
  roadmap.md    phases, exit tests, decision gates
src/
  app/          the vinegar binary: session, listing, screens, $EDITOR
  term/         terminal layer: raw mode, keys, drawing
  editor/       lines with entry ids, modes, keys, undo (no I/O)
  plan/         edits to file operations (no I/O)
  apply/        file operations on disk, trash
tests/          odin test
flake.nix       dev shell
justfile        task runner
ols.json        editor collection for vinegar:
```
