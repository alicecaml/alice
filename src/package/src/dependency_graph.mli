open! Alice_stdlib
open Alice_package_meta
module Builtin_module = Alice_builtin_module

type t

val to_dyn : t -> Dyn.t
val of_package_config_script_deps : Package.t -> t

module Package_with_deps : sig
  type dependency_graph := t
  type t

  val of_package : Package.t -> t
  val dependency_graph : t -> dependency_graph
  val package : t -> Package.t
  val package_id : t -> Package_id.t
  val name : t -> Package_name.t
  val id : t -> Package_id.t
  val builtin_modules : t -> Builtin_module.Set.t
  val immediate_deps_in_dependency_order : t -> t list
  val transitive_dependency_closure_excluding_package : t -> Package.t list
  val dot : t -> string
end

val transitive_dependency_closure_in_dependency_order : t -> Package_with_deps.t list
val roots : t -> Package_with_deps.t list
