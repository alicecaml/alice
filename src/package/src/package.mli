open! Alice_stdlib
open Alice_hierarchy
open Alice_package_meta
module Builtin_module = Alice_builtin_module

(** A package within the local filesystem *)
type t

val to_dyn : t -> Dyn.t
val equal : t -> t -> bool

(** Validate a package with root directory [root] (the directory containnig
    Alice.kdl and the src directory), returning the package. *)
val create : root:Absolute_path.non_root_t -> meta:Package_meta.t -> t

include Package_meta.S with type t := t

val read_root : Absolute_path.non_root_t -> t
val root : t -> Absolute_path.non_root_t
val meta : t -> Package_meta.t
val dependency_names : t -> Package_name.t list
val config_script_path : t -> Absolute_path.non_root_t option
val contains_exe : t -> bool
val contains_lib : t -> bool

(** The file inside the source directory containing the entry point for the
    executable. *)
val exe_root_ml : Basename.t

(** The file inside the source directory containing the entry point for the
    library. *)
val lib_root_ml : Basename.t

val src : Basename.t

(** The path of the directory inside a package where the source code is located *)
val src_dir_path : t -> Absolute_path.non_root_t

val src_dir_exn : t -> File_non_root.dir

module With_deps : sig
  type package := t
  type t

  include Package_meta.S with type t := t

  val package : t -> package
  val meta : t -> Package_meta.t
  val immediate_dependencies : t -> t list
  val exclusive_transitive_dependency_closure : t -> package list
  val dot : t -> string
end

val with_deps : t -> With_deps.t
val with_config_script_deps : t -> With_deps.t
