# justfile - worktool user interface entry (auto-discovered by `just`).
#
# `just` IS the interface, modelled on ycpss91255-docker/base
# (ADR-00000005/10/11): zero special cases - every action is a namespace
# declared with `mod?` below and nothing else lives at this level; the
# namespaces are action-named (test, box, dev;
# never ci/cd). Bare `just test` runs everything CI runs. Sub-recipes
# narrow the scope; every recipe is a thin forwarder that hands its arguments to the
# corresponding script verbatim - ALL validation, usage text and
# --help live in those scripts. Bare `just` lists the namespaces.
#
# The doc comment above each `mod?` is what `just --list` shows for it.

# Self-tests in Docker and acceptance checks; just --list test lists its recipes.
mod? test 'script/test/justfile.test'
# Dev box lifecycle; just --list box lists its recipes.
mod? box 'script/box/justfile.box'
# Developer tools; just --list dev lists its recipes.
mod? dev '.agents/script/justfile.dev'
# Remove unused Docker resources; just --list clean lists its recipes.
mod? clean 'script/clean/justfile.clean'

# Default: list the namespaces.
default:
    @just --list
