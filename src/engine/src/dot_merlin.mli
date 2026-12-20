open! Alice_stdlib
open Alice_hierarchy
open Alice_package

val basename : Basename.t
val dot_merlin_text_initial : unit -> string

val dot_merlin_text
  :  package_with_deps:Package.With_deps.t
  -> package_with_config_script_deps:Package.With_deps.t
  -> Build_dir.t
  -> Build_config.t
  -> string
